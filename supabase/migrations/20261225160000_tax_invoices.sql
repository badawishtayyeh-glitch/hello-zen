-- =============================================================================
-- Migration: tax invoices and credit notes for JoFotara (Phase 5, step 5)
-- =============================================================================
--   tax_settings    per company: off, practice or live, and its JoFotara details
--   tax_documents   one invoice per paid bill, one credit note per refund
--
-- The server function send-tax-invoices sends the documents. Rules enforced by
-- the database itself:
--   1. A paid bill of a company that uses JoFotara gets its invoice in the same
--      moment. It is stored first and sent afterwards, so a lost connection
--      never loses an invoice and never stops a payment.
--   2. A document keeps its id and number for ever. Sending it twice is
--      recognised by JoFotara, so an answer that got lost is simply asked again.
--   3. An accepted document never changes. A refund makes a credit note.
--   4. A credit note is sent only after its invoice was accepted.
--   5. JoFotara wants prices before tax and has no line for a service charge.
--      Each dish is sent with its share of the service charge in its price, its
--      discounts as a discount, and amounts with six decimals. The invoice adds
--      up to exactly what the guests paid; tips are not part of it.
--   6. The keys of a company are kept encrypted (Supabase Vault). They can be
--      replaced, never read back; only the server function receives them.
--   7. Practice documents have their own numbers and never leave our server.
-- =============================================================================

-- Supabase has the Vault already in most projects.
do $$
begin
  if to_regclass('vault.decrypted_secrets') is null then
    create extension if not exists supabase_vault cascade;
  end if;
end;
$$;

-- -----------------------------------------------------------------------------
-- 1. Tables
-- -----------------------------------------------------------------------------
create table public.tax_settings (
  legal_entity_id   uuid primary key,
  customer_id       uuid not null references public.customers (id) on delete restrict,
  mode              text not null check (mode in ('off', 'practice', 'live')),
  -- 'sales' = registered for the general sales tax, 'income' = not registered
  taxpayer          text not null check (taxpayer in ('sales', 'income')),
  income_source     text check (income_source ~ '^[0-9]{1,20}$'),   -- "income source sequence"
  keys_id           uuid,          -- in the Vault
  keys_saved_at     timestamptz,
  practice_counter  int not null default 0,
  live_counter      int not null default 0,
  updated_at        timestamptz not null default now(),
  updated_by        uuid references auth.users (id) on delete set null,

  constraint tax_settings_entity_fkey
    foreign key (legal_entity_id, customer_id)
    references public.legal_entities (id, customer_id) on delete restrict,
  constraint tax_settings_complete check (mode = 'off' or income_source is not null),
  constraint tax_settings_live_has_keys check (mode <> 'live' or keys_id is not null)
);
create index tax_settings_customer_id_idx on public.tax_settings (customer_id);
comment on table public.tax_settings is 'How a company sends its sales to JoFotara. Its keys are in the Vault.';

create table public.tax_documents (
  id               uuid primary key default gen_random_uuid(),   -- also its UUID at JoFotara
  customer_id      uuid not null references public.customers (id) on delete restrict,
  brand_id         uuid not null,
  branch_id        uuid not null,
  legal_entity_id  uuid not null references public.tax_settings (legal_entity_id) on delete restrict,
  kind             text not null check (kind in ('invoice', 'credit_note')),
  bill_id          uuid not null,
  refund_id        uuid unique,
  original_id      uuid references public.tax_documents (id) on delete restrict,
  mode             text not null check (mode in ('practice', 'live')),
  counter          int not null check (counter >= 1),
  number           text not null,
  issue_date       date not null,
  -- { seller: {name, tax_number, income_source, taxpayer}, reason, lines: [
  --   {id, order_item_id, name, quantity, price, discount, amount, category, rate, tax}] }
  document         jsonb not null default '{}',
  total            numeric not null default 0 check (total >= 0),
  tax              numeric not null default 0 check (tax >= 0),
  status           text not null default 'waiting' check (status in ('waiting', 'sending', 'accepted', 'rejected')),
  attempts         int not null default 0,
  next_try_at      timestamptz not null default now(),
  sent_at          timestamptz,
  answered_at      timestamptz,
  qr               text,
  errors           jsonb not null default '[]',   -- [{code, message}]
  xml              text,                          -- exactly what was sent
  answer           text,                          -- exactly what came back
  created_at       timestamptz not null default now(),

  constraint tax_documents_bill_fkey
    foreign key (bill_id, branch_id, brand_id, customer_id)
    references public.bills (id, branch_id, brand_id, customer_id) on delete restrict,
  constraint tax_documents_refund_fkey
    foreign key (refund_id, bill_id) references public.refunds (id, bill_id) on delete restrict,
  constraint tax_documents_kind_fits check ((kind = 'credit_note') = (refund_id is not null)
                                            and (kind = 'credit_note') = (original_id is not null)),
  constraint tax_documents_accepted_has_qr check (status <> 'accepted' or qr is not null),
  constraint tax_documents_counter_once unique (legal_entity_id, mode, counter)
);
create unique index tax_documents_one_invoice on public.tax_documents (bill_id) where kind = 'invoice';
create index tax_documents_bill_idx on public.tax_documents (bill_id);
create index tax_documents_original_idx on public.tax_documents (original_id);
create index tax_documents_customer_id_idx on public.tax_documents (customer_id);
create index tax_documents_open_idx on public.tax_documents (branch_id, counter) where status <> 'accepted';
comment on table public.tax_documents is 'Tax invoices and credit notes, and what JoFotara answered. Kept for ever.';

-- Rule 3.
create function authz.tax_document_is_final()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'An accepted tax document can never change' using errcode = 'check_violation';
end;
$$;
create trigger tax_documents_final before update or delete on public.tax_documents
  for each row when (old.status = 'accepted') execute function authz.tax_document_is_final();

-- -----------------------------------------------------------------------------
-- 2. What is on a document
-- -----------------------------------------------------------------------------
-- Rule 5. The amount before tax is worked out from what was paid for the dish,
-- so that amount + tax is exactly that.
create function authz.tax_invoice_lines(p_bill_id uuid, p_taxpayer text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', w.line_no, 'order_item_id', w.order_item_id, 'name', w.name, 'quantity', w.quantity,
           'price', w.price, 'discount', w.off, 'amount', w.quantity * w.price - w.off,
           'category', case when p_taxpayer = 'income' then null when w.rate > 0 then 'S' else 'Z' end,
           'rate', case when p_taxpayer = 'sales' then w.rate end,
           'tax', w.total - (w.quantity * w.price - w.off)) order by w.line_no), '[]')
  from (
    select v.*, case when v.total = 0 then v.quantity * v.price else v.discounts end as off
    from (
      select u.*, round((u.before_tax + u.discounts) / u.quantity, 6) as price
      from (
        select l.line_no, l.order_item_id, l.quantity, l.total, l.tax_percent as rate, coalesce(i.name_ar, i.name_en) as name,
               round((l.item_discount + l.bill_discount) * (1 + l.service_percent / 100), 6) as discounts,
               case when p_taxpayer = 'income' then l.total else round(l.total * 100 / (100 + l.tax_percent), 6) end as before_tax
        from public.bill_items l join public.order_items i on i.id = l.order_item_id
        where l.bill_id = p_bill_id) u) v) w;
$$;

-- The refunded pieces, each with its share of the original line. The last
-- pieces of a dish take exactly what is left, so all credit notes together
-- are the invoice. A share has more decimals than the money given back, so
-- the two can differ by less than 0.001 per dish.
create function authz.tax_credit_lines(d public.tax_documents, p_original jsonb)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(o.l || jsonb_build_object(
           'quantity', r.quantity, 'discount', n.off, 'amount', n.amount,
           'tax', case when r.quantity = left_now.quantity then left_now.tax
                       else round(n.amount * coalesce((o.l ->> 'rate')::numeric, 0) / 100, 6) end)
         order by (o.l ->> 'id')::int), '[]')
  from jsonb_array_elements(p_original) as o (l)
  join public.refund_items r on r.refund_id = d.refund_id and r.order_item_id = (o.l ->> 'order_item_id')::uuid
  cross join lateral (
    select (o.l ->> 'quantity')::int - coalesce(sum((p.l ->> 'quantity')::int), 0) as quantity,
           (o.l ->> 'discount')::numeric - coalesce(sum((p.l ->> 'discount')::numeric), 0) as off,
           (o.l ->> 'amount')::numeric - coalesce(sum((p.l ->> 'amount')::numeric), 0) as amount,
           (o.l ->> 'tax')::numeric - coalesce(sum((p.l ->> 'tax')::numeric), 0) as tax
    from public.tax_documents e cross join lateral jsonb_array_elements(e.document -> 'lines') as p (l)
    where e.original_id = d.original_id and e.counter < d.counter and p.l ->> 'order_item_id' = o.l ->> 'order_item_id') left_now
  cross join lateral (
    select case when r.quantity = left_now.quantity then left_now.off
                else round((o.l ->> 'discount')::numeric * r.quantity / (o.l ->> 'quantity')::int, 6) end as off) f
  cross join lateral (
    select f.off, case when r.quantity = left_now.quantity then left_now.amount
                       else r.quantity * (o.l ->> 'price')::numeric - f.off end as amount) n;
$$;

-- Writes the content of a document that was not accepted yet, and finds what
-- JoFotara would certainly refuse.
create function authz.fill_tax_document(p_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  d         public.tax_documents%rowtype;
  bl        public.bills%rowtype;
  o         public.tax_documents%rowtype;
  v_seller  jsonb;
  v_lines   jsonb;
  v_reason  text;
  v_errors  jsonb := '[]';
begin
  select * into d from public.tax_documents where id = p_id;
  select * into bl from public.bills where id = d.bill_id;
  if d.kind = 'invoice' then
    select jsonb_build_object('name', coalesce(nullif(btrim(e.name_ar), ''), btrim(e.name_en)), 'tax_number', btrim(e.tax_number),
                              'income_source', s.income_source, 'taxpayer', s.taxpayer)
    into v_seller
    from public.legal_entities e join public.tax_settings s on s.legal_entity_id = e.id where e.id = d.legal_entity_id;
    v_lines := authz.tax_invoice_lines(d.bill_id, v_seller ->> 'taxpayer');
  else
    select * into o from public.tax_documents where id = d.original_id;
    v_seller := o.document -> 'seller';
    v_lines := authz.tax_credit_lines(d, o.document -> 'lines');
    select r.reason into v_reason from public.refunds r where r.id = d.refund_id;
  end if;

  if coalesce(v_seller ->> 'tax_number', '') !~ '^[0-9]{1,20}$' or v_seller ->> 'income_source' is null then
    v_errors := v_errors || '{"code": "company_details"}';
  end if;
  if bl.currency <> 'JOD' then
    v_errors := v_errors || '{"code": "currency"}';
  end if;
  if exists (select 1 from jsonb_array_elements(v_lines) l
             where v_seller ->> 'taxpayer' = 'sales' and (l ->> 'rate')::numeric not in (0, 1, 2, 3, 4, 5, 7, 8, 10, 16)) then
    v_errors := v_errors || '{"code": "tax_rate"}';
  end if;
  if v_seller ->> 'taxpayer' = 'income' and bl.tax > 0 then
    v_errors := v_errors || '{"code": "tax_without_registration"}';
  end if;

  update public.tax_documents
  set document = jsonb_strip_nulls(jsonb_build_object('seller', v_seller, 'reason', v_reason, 'lines', v_lines)),
      total = (select coalesce(sum((l ->> 'amount')::numeric + (l ->> 'tax')::numeric), 0) from jsonb_array_elements(v_lines) l),
      tax = (select coalesce(sum((l ->> 'tax')::numeric), 0) from jsonb_array_elements(v_lines) l),
      status = case when v_errors = '[]' then 'waiting' else 'rejected' end,
      errors = v_errors, xml = null, attempts = 0, next_try_at = now()
  where id = p_id;
end;
$$;

-- -----------------------------------------------------------------------------
-- 3. Made by themselves (rule 1)
-- -----------------------------------------------------------------------------
create function authz.make_tax_document(bl public.bills, p_refund_id uuid, o public.tax_documents, p_entity uuid, p_mode text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_counter  int;
  v_id       uuid;
begin
  -- Also makes everyone who needs a number of this company take turns.
  update public.tax_settings
  set practice_counter = practice_counter + (p_mode = 'practice')::int, live_counter = live_counter + (p_mode = 'live')::int
  where legal_entity_id = p_entity
  returning case when p_mode = 'practice' then practice_counter else live_counter end into v_counter;

  insert into public.tax_documents
    (customer_id, brand_id, branch_id, legal_entity_id, kind, bill_id, refund_id, original_id, mode, counter, number, issue_date)
  values (bl.customer_id, bl.brand_id, bl.branch_id, p_entity, case when p_refund_id is null then 'invoice' else 'credit_note' end,
          bl.id, p_refund_id, o.id, p_mode, v_counter,
          case when p_mode = 'practice' then 'TEST-' else 'HZ-' end || lpad(v_counter::text, greatest(6, length(v_counter::text)), '0'),
          (now() at time zone (select b.time_zone from public.branches b where b.id = bl.branch_id))::date)
  returning id into v_id;
  perform authz.fill_tax_document(v_id);
end;
$$;

create function authz.tax_invoice_for_bill()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  s  public.tax_settings%rowtype;
begin
  select t.* into s from public.brands x join public.tax_settings t on t.legal_entity_id = x.legal_entity_id
  where x.id = new.brand_id and t.mode <> 'off';
  if found then
    perform authz.make_tax_document(new, null, null, s.legal_entity_id, s.mode);
  end if;
  return null;
end;
$$;
create trigger bills_tax_invoice after update of status on public.bills
  for each row when (new.status = 'paid' and old.status <> 'paid' and new.total > 0)
  execute function authz.tax_invoice_for_bill();

-- Waits until the refund and its dishes are all written. Giving back only a
-- tip needs no credit note, nor does a bill that had no invoice.
create function authz.tax_credit_for_refund()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  bl  public.bills%rowtype;
  o   public.tax_documents%rowtype;
begin
  select * into o from public.tax_documents where bill_id = new.bill_id and kind = 'invoice';
  if found and exists (select 1 from public.refund_items where refund_id = new.id) then
    select * into bl from public.bills where id = new.bill_id;
    perform authz.make_tax_document(bl, new.id, o, o.legal_entity_id, o.mode);
  end if;
  return null;
end;
$$;
create constraint trigger refunds_tax_credit after insert on public.refunds
  deferrable initially deferred for each row when (new.amount > 0)
  execute function authz.tax_credit_for_refund();

-- -----------------------------------------------------------------------------
-- 4. Settings of a company
-- -----------------------------------------------------------------------------
-- The keys: both, or none to keep the saved ones.
create function public.set_tax_settings(
  p_legal_entity_id  uuid,
  p_mode             text,
  p_taxpayer         text,
  p_income_source    text,
  p_client_id        text default null,
  p_secret_key       text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  e         public.legal_entities%rowtype;
  s         public.tax_settings%rowtype;
  v_client  text := nullif(btrim(p_client_id), '');
  v_secret  text := nullif(btrim(p_secret_key), '');
  v_keys    uuid;
begin
  perform authz.require_login();
  select * into e from public.legal_entities where id = p_legal_entity_id for update;
  if not found or not authz.has_permission('org.view', e.customer_id, null, null) then
    raise exception 'Company not found' using errcode = 'no_data_found';
  end if;
  if not authz.has_permission('legal_entity.manage', e.customer_id, null, null) then
    raise exception 'You are not allowed to change this' using errcode = 'insufficient_privilege';
  end if;
  if e.archived_at is not null then
    raise exception 'This company is archived' using errcode = 'invalid_parameter_value';
  end if;
  if p_mode <> 'off' and (e.country <> 'JO' or coalesce(btrim(e.tax_number), '') !~ '^[0-9]{1,20}$') then
    raise exception 'JoFotara needs a company in Jordan with its tax number, digits only' using errcode = 'check_violation';
  end if;
  if (v_client is null) <> (v_secret is null) or length(v_client) > 500 or length(v_secret) > 5000 then
    raise exception 'Both JoFotara keys are needed' using errcode = 'invalid_parameter_value';
  end if;

  select * into s from public.tax_settings where legal_entity_id = e.id;
  v_keys := s.keys_id;
  if v_client is not null then
    if v_keys is null then
      v_keys := vault.create_secret(jsonb_build_object('client_id', v_client, 'secret_key', v_secret)::text, 'jofotara ' || e.id, 'JoFotara keys of a company');
    else
      perform vault.update_secret(v_keys, jsonb_build_object('client_id', v_client, 'secret_key', v_secret)::text);
    end if;
  end if;
  if p_mode = 'live' and v_keys is null then
    raise exception 'Both JoFotara keys are needed' using errcode = 'invalid_parameter_value';
  end if;

  insert into public.tax_settings as t (legal_entity_id, customer_id, mode, taxpayer, income_source, keys_id, keys_saved_at, updated_by)
  values (e.id, e.customer_id, p_mode, p_taxpayer, nullif(btrim(p_income_source), ''), v_keys, case when v_client is not null then now() end, auth.uid())
  on conflict (legal_entity_id) do update
  set mode = excluded.mode, taxpayer = excluded.taxpayer, income_source = excluded.income_source, keys_id = excluded.keys_id,
      keys_saved_at = coalesce(excluded.keys_saved_at, t.keys_saved_at), updated_at = now(), updated_by = excluded.updated_by;
  -- Never the keys, only that they were replaced.
  insert into public.audit_log (actor_user_id, action, customer_id, table_name, row_id, old_values, new_values)
  values (auth.uid(), 'tax_settings.updated', e.customer_id, 'legal_entities', e.id::text,
          case when s.legal_entity_id is not null then jsonb_build_object('mode', s.mode, 'taxpayer', s.taxpayer, 'income_source', s.income_source) end,
          jsonb_build_object('mode', p_mode, 'taxpayer', p_taxpayer, 'income_source', nullif(btrim(p_income_source), ''), 'new_keys', v_client is not null));
end;
$$;

-- -----------------------------------------------------------------------------
-- 5. For staff
-- -----------------------------------------------------------------------------
create function authz.tax_documents_as_json(p_bill_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', d.id, 'kind', d.kind, 'number', d.number, 'mode', d.mode, 'status', d.status, 'issue_date', d.issue_date,
           'total', round(d.total, 3), 'qr', d.qr, 'errors', d.errors, 'refund_id', d.refund_id,
           'seller_name', d.document -> 'seller' ->> 'name', 'tax_number', d.document -> 'seller' ->> 'tax_number') order by d.counter), '[]')
  from public.tax_documents d where d.bill_id = p_bill_id;
$$;

create or replace function public.bill_details(p_bill_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  bl  public.bills%rowtype;
  b   public.branches%rowtype;
begin
  perform authz.require_login();
  select * into bl from public.bills where id = p_bill_id;
  select * into b from public.branches where id = bl.branch_id;
  if bl.id is null or not authz.has_permission('bills.view', b.customer_id, b.brand_id, b.id) then
    raise exception 'Bill not found' using errcode = 'no_data_found';
  end if;
  return authz.bill_as_json(bl) || jsonb_build_object(
    'discount_limit', authz.my_discount_limit(b),
    'cash_rounding', (select s.cash_rounding from authz.billing_settings_of(b.brand_id) s),
    'tax_documents', authz.tax_documents_as_json(bl.id));
end;
$$;

-- What JoFotara has not accepted yet. due: something can be sent now.
create function public.open_tax_documents(p_branch_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  b  public.branches := authz.open_branch_for_orders(p_branch_id, 'bills.view');
begin
  return jsonb_build_object(
    'due', exists (select 1 from authz.due_tax_documents(b.id)),
    'count', (select count(*) from public.tax_documents d where d.branch_id = b.id and d.status <> 'accepted'),
    'documents', (
      select coalesce(jsonb_agg(jsonb_build_object('id', z.id, 'bill_id', z.bill_id, 'number', z.number, 'kind', z.kind, 'mode', z.mode,
               'status', z.status, 'errors', z.errors, 'total', round(z.total, 3), 'created_at', z.created_at) order by z.counter), '[]')
      from (select * from public.tax_documents d where d.branch_id = b.id and d.status <> 'accepted' order by d.counter limit 50) z));
end;
$$;

-- After correcting the company's details, or to try at once. The content is
-- written again; the credit notes of an invoice follow it.
create function public.retry_tax_document(p_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  d  public.tax_documents%rowtype;
  c  uuid;
begin
  select * into d from public.tax_documents where id = p_id;
  begin
    perform authz.open_branch_for_orders(d.branch_id, 'payments.refund');
  exception when no_data_found then
    raise exception 'Document not found' using errcode = 'no_data_found';
  end;
  select * into d from public.tax_documents where id = p_id for update;
  if d.status = 'waiting' then
    update public.tax_documents set next_try_at = now() where id = d.id;
  elsif d.status = 'rejected' then
    perform authz.fill_tax_document(d.id);
    for c in select x.id from public.tax_documents x where x.original_id = d.id and x.status in ('waiting', 'rejected') order by x.counter loop
      perform authz.fill_tax_document(c);
    end loop;
  end if;
end;
$$;

-- -----------------------------------------------------------------------------
-- 6. Only for the server function send-tax-invoices
-- -----------------------------------------------------------------------------
-- A document whose answer never came is free again after two minutes.
create function authz.due_tax_documents(p_branch_id uuid)
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select d.id from public.tax_documents d
  where d.branch_id = p_branch_id
    and ((d.status = 'waiting' and d.next_try_at <= now()) or (d.status = 'sending' and d.sent_at < now() - interval '2 minutes'))
    and (d.original_id is null or exists (select 1 from public.tax_documents o where o.id = d.original_id and o.status = 'accepted'));
$$;

-- p_live: this server may talk to the real JoFotara.
create function public.claim_tax_documents(p_branch_id uuid, p_live boolean, p_limit int default 10)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ids  uuid[];
begin
  select array_agg(z.id) into v_ids from (
    select d.id from public.tax_documents d
    where d.id in (select authz.due_tax_documents(p_branch_id)) and d.status <> 'accepted' and (d.mode = 'practice' or p_live)
    order by d.counter limit least(p_limit, 20) for update skip locked) z;
  update public.tax_documents set status = 'sending', sent_at = now(), attempts = attempts + 1 where id = any (v_ids);
  return (
    select coalesce(jsonb_agg(jsonb_build_object(
             'id', d.id, 'kind', d.kind, 'mode', d.mode, 'number', d.number, 'counter', d.counter, 'issue_date', d.issue_date,
             'seller', d.document -> 'seller', 'lines', d.document -> 'lines', 'reason', d.document -> 'reason', 'xml', d.xml,
             'original', case when o.id is not null then jsonb_build_object('id', o.id, 'number', o.number, 'total', o.total) end,
             'keys', case when d.mode = 'live' then (select v.decrypted_secret::jsonb from vault.decrypted_secrets v where v.id = s.keys_id) end)
           order by d.counter), '[]')
    from public.tax_documents d
    join public.tax_settings s on s.legal_entity_id = d.legal_entity_id
    left join public.tax_documents o on o.id = d.original_id
    where d.id = any (v_ids));
end;
$$;

-- p_status: accepted, rejected, or unknown = no clear answer, asked again
-- later with exactly the same document (rule 2).
create function public.save_tax_answer(p_id uuid, p_status text, p_xml text, p_qr text, p_errors jsonb, p_answer text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_status is null or p_status not in ('accepted', 'rejected', 'unknown') then
    raise exception 'Unknown status' using errcode = 'invalid_parameter_value';
  end if;
  -- A late "no" never replaces a "yes".
  update public.tax_documents
  set status = case when p_status = 'unknown' then 'waiting' else p_status end,
      next_try_at = now() + least(power(2, least(attempts, 10)), 360) * interval '1 minute',
      answered_at = now(), xml = p_xml, qr = nullif(p_qr, ''), errors = coalesce(p_errors, '[]'), answer = left(p_answer, 200000)
  where id = p_id and status <> 'accepted';
end;
$$;

-- -----------------------------------------------------------------------------
-- 7. Who may call and see what
-- -----------------------------------------------------------------------------
revoke all on function
  authz.tax_document_is_final(),
  authz.tax_invoice_lines(uuid, text),
  authz.tax_credit_lines(public.tax_documents, jsonb),
  authz.fill_tax_document(uuid),
  authz.make_tax_document(public.bills, uuid, public.tax_documents, uuid, text),
  authz.tax_invoice_for_bill(),
  authz.tax_credit_for_refund(),
  authz.tax_documents_as_json(uuid),
  authz.due_tax_documents(uuid)
  from public, anon, authenticated;
revoke all on function
  public.set_tax_settings(uuid, text, text, text, text, text),
  public.open_tax_documents(uuid),
  public.retry_tax_document(uuid),
  public.claim_tax_documents(uuid, boolean, int),
  public.save_tax_answer(uuid, text, text, text, jsonb, text)
  from public, anon, authenticated;
grant execute on function
  public.set_tax_settings(uuid, text, text, text, text, text),
  public.open_tax_documents(uuid),
  public.retry_tax_document(uuid)
  to authenticated;
grant execute on function
  public.claim_tax_documents(uuid, boolean, int),
  public.save_tax_answer(uuid, text, text, text, jsonb, text)
  to service_role;

alter table public.tax_settings enable row level security;
alter table public.tax_documents enable row level security;   -- no direct access: see section 5
revoke all on table public.tax_settings, public.tax_documents from anon, authenticated;
grant select (legal_entity_id, customer_id, mode, taxpayer, income_source, keys_saved_at, updated_at) on public.tax_settings to authenticated;
create policy tax_settings_select on public.tax_settings
  for select to authenticated using (authz.has_permission('legal_entity.manage', customer_id, null, null));
