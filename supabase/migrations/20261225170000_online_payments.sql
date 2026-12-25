-- =============================================================================
-- Migration: online payment on the guest's phone (Phase 5, step 6)
-- =============================================================================
--   online_payment_settings  per company: off, practice, test or live, and its
--                            account at the payment company (PayTabs)
--   online_payments          one try of one guest to pay online
--   online_refunds           money that goes back to a card
--
-- The server function online-payments talks to PayTabs. The card number is
-- typed on PayTabs' own page and never reaches us. Rules enforced by the
-- database itself:
--   1. Only an answer from PayTabs to our server makes a payment. The amount
--      and the currency must be exactly the ones that were asked for.
--   2. While a guest is on the payment page, their share is held: nobody else
--      can pay it. Staff and the guest can let it go; otherwise it is free
--      again after twelve minutes.
--   3. Money that arrives after its share was paid by someone else is never
--      kept. It goes back to the card by itself.
--   4. The same answer twice makes one payment. A lost answer is asked again.
--   5. Practice and test payments are refused on the live server, and live
--      payments everywhere else. Nobody can pay a real bill with a test card.
--   6. The key of a company is kept encrypted (Supabase Vault). It can be
--      replaced, never read back; only the server function receives it.
--   7. An online payment always goes back the way it came. A manager can undo
--      it before the bill is closed, and refund dishes afterwards.
--   8. A bill cannot be cancelled or written off while a guest is paying it.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. Tables
-- -----------------------------------------------------------------------------
create table public.online_payment_settings (
  legal_entity_id  uuid primary key,
  customer_id      uuid not null references public.customers (id) on delete restrict,
  mode             text not null check (mode in ('off', 'practice', 'test', 'live')),
  test_profile_id  text check (test_profile_id ~ '^[0-9]{1,12}$'),
  test_key_id      uuid,          -- in the Vault
  live_profile_id  text check (live_profile_id ~ '^[0-9]{1,12}$'),
  live_key_id      uuid,
  updated_at       timestamptz not null default now(),
  updated_by       uuid references auth.users (id) on delete set null,

  constraint online_payment_settings_entity_fkey
    foreign key (legal_entity_id, customer_id)
    references public.legal_entities (id, customer_id) on delete restrict,
  constraint online_payment_settings_test_complete check (mode <> 'test' or num_nulls(test_profile_id, test_key_id) = 0),
  constraint online_payment_settings_live_complete check (mode <> 'live' or num_nulls(live_profile_id, live_key_id) = 0)
);
create index online_payment_settings_customer_id_idx on public.online_payment_settings (customer_id);
comment on table public.online_payment_settings is 'A company''s account at the payment company. Its key is in the Vault.';

create table public.online_payments (
  id                uuid primary key default gen_random_uuid(),   -- also the "cart" at PayTabs
  customer_id       uuid not null references public.customers (id) on delete restrict,
  brand_id          uuid not null,
  branch_id         uuid not null,
  bill_id           uuid not null,
  legal_entity_id   uuid not null references public.online_payment_settings (legal_entity_id) on delete restrict,
  mode              text not null check (mode in ('practice', 'test', 'live')),
  profile_id        text,
  guest_session_id  uuid references public.guest_sessions (id) on delete set null,
  amount            numeric not null check (amount > 0),          -- towards the bill
  tip               numeric not null default 0 check (tip >= 0),
  currency          char(3) not null,
  items             jsonb,                                         -- [{order_item_id, quantity}], if paid by dish
  submission_id     uuid not null unique,
  return_to         text not null,                                 -- the app's address
  -- starting, open = no answer yet; extra = paid, but too late (rule 3);
  -- problem = PayTabs reported another amount than we asked for
  status            text not null default 'starting' check (status in ('starting', 'open', 'paid', 'failed', 'extra', 'problem')),
  expires_at        timestamptz not null default now() + interval '12 minutes',
  released_at       timestamptz,                                   -- let go before that
  tran_ref          text,
  page_url          text,
  message           text,                                          -- what PayTabs said
  payment_id        uuid unique references public.payments (id) on delete restrict,
  checks            int not null default 0,
  next_check_at     timestamptz not null default now(),
  created_at        timestamptz not null default now(),
  finished_at       timestamptz,

  constraint online_payments_bill_fkey
    foreign key (bill_id, branch_id, brand_id, customer_id)
    references public.bills (id, branch_id, brand_id, customer_id) on delete restrict,
  constraint online_payments_paid_has_payment check ((status = 'paid') = (payment_id is not null))
);
create index online_payments_bill_idx on public.online_payments (bill_id);
create index online_payments_guest_idx on public.online_payments (guest_session_id, created_at);
create index online_payments_customer_id_idx on public.online_payments (customer_id);
create index online_payments_waiting_idx on public.online_payments (branch_id, next_check_at) where status in ('starting', 'open');
comment on table public.online_payments is 'One try of a guest to pay online. Never holds card numbers.';

create table public.online_refunds (
  id                 uuid primary key default gen_random_uuid(),   -- also the "cart" at PayTabs
  customer_id        uuid not null references public.customers (id) on delete restrict,
  brand_id           uuid not null,
  branch_id          uuid not null,
  online_payment_id  uuid not null references public.online_payments (id) on delete restrict,
  refund_id          uuid references public.refunds (id) on delete restrict,   -- empty: not a refund of dishes
  amount             numeric not null check (amount > 0),
  reason             text not null check (reason in ('refund', 'undone', 'extra')),
  -- settled = a manager gave the money back outside the app
  status             text not null default 'waiting' check (status in ('waiting', 'sending', 'done', 'failed', 'settled')),
  attempts           int not null default 0,
  next_try_at        timestamptz not null default now(),
  sent_at            timestamptz,
  tran_ref           text,
  message            text,
  settled_by         uuid references auth.users (id) on delete set null,
  settled_note       text check (length(btrim(settled_note)) between 1 and 200),
  created_at         timestamptz not null default now(),
  finished_at        timestamptz,

  constraint online_refunds_branch_fkey
    foreign key (branch_id, brand_id, customer_id)
    references public.branches (id, brand_id, customer_id) on delete restrict,
  constraint online_refunds_settled_with_note check ((status = 'settled') = (settled_note is not null))
);
create index online_refunds_payment_idx on public.online_refunds (online_payment_id);
create index online_refunds_refund_idx on public.online_refunds (refund_id);
create index online_refunds_customer_id_idx on public.online_refunds (customer_id);
create index online_refunds_open_idx on public.online_refunds (branch_id, created_at) where status in ('waiting', 'sending', 'failed');
comment on table public.online_refunds is 'Money going back to a card, and whether PayTabs confirmed it.';

-- -----------------------------------------------------------------------------
-- 2. The share of a guest who is paying now (rule 2)
-- -----------------------------------------------------------------------------
create function authz.is_held(a public.online_payments)
returns boolean
language sql
stable
set search_path = ''
as $$
  select a.status in ('starting', 'open') and a.released_at is null and a.expires_at > now();
$$;

create function authz.online_held(p_bill_id uuid, p_except uuid default null)
returns numeric
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(sum(a.amount), 0) from public.online_payments a
  where a.bill_id = p_bill_id and a.id is distinct from p_except and authz.is_held(a);
$$;

create function authz.held_pieces(p_bill_id uuid, p_except uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_object_agg(z.id, z.n), '{}') from (
    select i ->> 'order_item_id' as id, sum((i ->> 'quantity')::int) as n
    from public.online_payments a cross join lateral jsonb_array_elements(a.items) as i
    where a.bill_id = p_bill_id and a.id is distinct from p_except and authz.is_held(a)
    group by 1) z;
$$;

-- Dishes that are paid or held.
create function authz.taken_pieces(bl public.bills, p_except uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_object_agg(p.key, p.value::int + coalesce((h.x ->> p.key)::int, 0)), '{}')
  from (select authz.held_pieces(bl.id, p_except) as x) h, jsonb_each_text(authz.paid_pieces(bl)) p;
$$;

-- Rule 8.
create function authz.check_nobody_is_paying()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if authz.online_held(new.id) > 0 then
    raise exception 'A guest is paying online right now' using errcode = 'check_violation', detail = 'online_in_progress';
  end if;
  return new;
end;
$$;
create trigger bills_nobody_is_paying before update of status on public.bills
  for each row when (new.status in ('cancelled', 'uncollected')) execute function authz.check_nobody_is_paying();

-- "waiting", "done" or "failed", for the refund of dishes.
create function authz.online_refund_state(p_refund_id uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select case when bool_or(status = 'failed') then 'failed' when bool_and(status in ('done', 'settled')) then 'done' else 'waiting' end
  from public.online_refunds where refund_id = p_refund_id;
$$;

-- -----------------------------------------------------------------------------
-- 3. Earlier functions that now know about held shares and online refunds
-- -----------------------------------------------------------------------------
create or replace function authz.split_bill(bl public.bills, p_split jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  d          int := public.currency_decimals(bl.currency);
  v_total    numeric := authz.bill_total(bl) - authz.bill_paid(bl.id) - authz.online_held(bl.id);
  v_shares   numeric[] := '{}';
  v_upto     numeric := 0;
  v_percent  numeric;
  v_people   int;
  v_share    jsonb;
  v_pieces   record;
  v_taken    jsonb;
begin
  if p_split ->> 'way' = 'equal' then
    v_people := (p_split ->> 'people')::int;
    if v_people is null or v_people not between 1 and 50 then
      raise exception 'Choose 1 to 50 people' using errcode = 'invalid_parameter_value';
    end if;
    -- Everyone pays the same, and the last one takes the tiny difference.
    v_shares := array_fill(trunc(v_total / v_people, d), array[v_people - 1]);
    v_shares := v_shares || (v_total - (v_people - 1) * trunc(v_total / v_people, d));

  elsif p_split ->> 'way' = 'percent' and jsonb_typeof(p_split -> 'percents') = 'array'
        and jsonb_array_length(p_split -> 'percents') between 1 and 50 then
    for v_percent in select x::numeric from jsonb_array_elements_text(p_split -> 'percents') with ordinality as e (x, n) order by n loop
      if v_percent is null or v_percent <= 0 or v_upto + v_percent > 100 then
        raise exception 'The percentages must be above 0 and at most 100 together' using errcode = 'invalid_parameter_value';
      end if;
      v_shares := v_shares || authz.part_of_amount(v_total, v_upto, v_upto + v_percent, 100, d);
      v_upto := v_upto + v_percent;
    end loop;

  elsif p_split ->> 'way' = 'items' and jsonb_typeof(p_split -> 'shares') = 'array'
        and jsonb_array_length(p_split -> 'shares') between 1 and 50 then
    v_taken := authz.taken_pieces(bl, null);
    for v_share in select x from jsonb_array_elements(p_split -> 'shares') with ordinality as e (x, n) order by n loop
      select * into v_pieces from authz.price_of_pieces(bl, v_share, v_taken);
      v_taken := v_pieces.taken;
      v_shares := v_shares || authz.payment_for_pieces(bl, v_pieces.amount, v_taken, v_total - v_upto);
      v_upto := v_upto + v_shares[cardinality(v_shares)];
    end loop;

  else
    raise exception 'Choose how to split the bill' using errcode = 'invalid_parameter_value';
  end if;

  return jsonb_build_object('total', v_total, 'shares', to_jsonb(v_shares),
                            'rest', v_total - (select sum(x) from unnest(v_shares) as x));
end;
$$;

create or replace function authz.take_payment(b public.branches, p_bill_id uuid, p_payment jsonb, p_expected_total numeric, p_submission_id uuid)
returns public.bills
language plpgsql
security definer
set search_path = ''
as $$
declare
  bl          public.bills%rowtype;
  p           record;
  v_old       public.payments%rowtype;
  v_left      numeric;
  v_pieces    record;
  v_session   uuid;
  v_rounding  numeric := 0;
  v_id        uuid;
begin
  if p_submission_id is null or p_payment is null or jsonb_typeof(p_payment) <> 'object' then
    raise exception 'A payment and a submission id are needed' using errcode = 'invalid_parameter_value';
  end if;
  select * into bl from public.bills where id = p_bill_id;
  -- Rule 3: the same press again gets the same answer.
  select * into v_old from public.payments where submission_id = p_submission_id;
  if found then
    if v_old.bill_id <> bl.id or v_old.created_by is distinct from auth.uid() then
      raise exception 'This submission id was already used' using errcode = 'invalid_parameter_value';
    end if;
    return bl;
  end if;

  select * into p from jsonb_to_record(p_payment)
    as x (method text, amount numeric, items jsonb, tip numeric, cash_given numeric, reference text);
  p.tip := coalesce(p.tip, 0);
  p.reference := nullif(btrim(p.reference), '');
  if p.method is null or p.method not in ('cash', 'card', 'cliq') then
    raise exception 'Choose how the guest pays' using errcode = 'invalid_parameter_value';
  end if;
  if length(p.reference) > 60 then
    raise exception 'The number of the slip can be at most 60 characters' using errcode = 'invalid_parameter_value';
  end if;
  perform authz.check_amount(p.amount, bl.currency);
  perform authz.check_amount(p.tip, bl.currency);

  if bl.status not in ('open', 'paying') then
    raise exception 'This bill is already closed' using errcode = 'check_violation';
  end if;
  if p_expected_total is distinct from authz.bill_total(bl) then
    raise exception 'The bill has changed. Check the new total' using errcode = 'check_violation';
  end if;
  bl := authz.fix_bill(b, bl.id);

  v_left := bl.total - authz.bill_paid(bl.id) - authz.online_held(bl.id);
  if p.items is not null and jsonb_typeof(p.items) <> 'null' then
    select * into v_pieces from authz.price_of_pieces(bl, p.items, authz.taken_pieces(bl, null));
    if p.amount is distinct from authz.payment_for_pieces(bl, v_pieces.amount, v_pieces.taken, v_left) then
      raise exception 'The bill has changed. Check the new total' using errcode = 'check_violation';
    end if;
  end if;
  if p.amount > v_left and authz.online_held(bl.id) > 0 then
    raise exception 'A guest is paying online right now' using errcode = 'check_violation', detail = 'online_in_progress';
  end if;
  if p.amount > v_left then
    raise exception 'Less than this is left to pay' using errcode = 'check_violation', detail = v_left::text;
  end if;
  if p.amount = 0 then
    raise exception 'This is not a valid amount' using errcode = 'invalid_parameter_value';
  end if;

  if p.method = 'cash' then
    select s.id into v_session from public.cash_sessions s
    where s.branch_id = b.id and s.cashier_id = auth.uid() and s.closed_at is null;
    if v_session is null then
      raise exception 'Open your cash session first' using errcode = 'check_violation', detail = 'no_cash_session';
    end if;
    v_rounding := authz.round_cash(p.amount + p.tip, b.brand_id) - (p.amount + p.tip);
    if p.cash_given is not null then
      perform authz.check_amount(p.cash_given, bl.currency);
      if p.cash_given < p.amount + p.tip + v_rounding then
        raise exception 'The guest gave less than the amount' using errcode = 'invalid_parameter_value';
      end if;
    end if;
  elsif p.cash_given is not null then
    raise exception 'Choose how the guest pays' using errcode = 'invalid_parameter_value';
  end if;

  insert into public.payments
    (customer_id, brand_id, branch_id, bill_id, method, amount, tip, rounding, cash_given, reference, cash_session_id, submission_id)
  values (b.customer_id, b.brand_id, b.id, bl.id, p.method, p.amount, p.tip, v_rounding, p.cash_given, p.reference, v_session, p_submission_id)
  returning id into v_id;
  if p.items is not null and jsonb_typeof(p.items) <> 'null' then
    insert into public.payment_items (payment_id, bill_id, order_item_id, customer_id, brand_id, branch_id, quantity)
    select v_id, bl.id, r.order_item_id, b.customer_id, b.brand_id, b.id, sum(r.quantity)
    from jsonb_array_elements(p.items) as e (x) cross join lateral jsonb_to_record(e.x) as r (order_item_id uuid, quantity int)
    group by r.order_item_id;
  end if;

  perform authz.log_bill_event(b, bl, 'payment_taken', null);
  perform authz.log_branch_change(b, 'payment.taken', 'payments', v_id, null, jsonb_build_object(
    'bill_no', bl.bill_no, 'method', p.method, 'amount', p.amount, 'tip', p.tip, 'currency', bl.currency));
  return authz.close_bill_if_paid(b, bl.id);
end;
$$;

create or replace function authz.bill_as_json(bl public.bills)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select c.x || jsonb_build_object(
    'paid', m.paid, 'left', case when bl.status in ('open', 'paying') then (c.x ->> 'total')::numeric - m.paid - m.held else 0 end,
    'held', m.held, 'held_items', authz.held_pieces(bl.id, null),
    'online_now', (select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'amount', a.amount, 'tip', a.tip, 'created_at', a.created_at)
                                             order by a.created_at), '[]')
                   from public.online_payments a where a.bill_id = bl.id and authz.is_held(a)),
    'paid_items', authz.paid_pieces(bl),
    'refunded', (select coalesce(sum(r.amount), 0) from public.refunds r where r.bill_id = bl.id),
    'refunded_items', (select coalesce(jsonb_object_agg(z.order_item_id, z.q), '{}')
                       from (select i.order_item_id, sum(i.quantity) as q from public.refund_items i
                             where i.bill_id = bl.id group by i.order_item_id) z),
    'payments', (select coalesce(jsonb_agg(jsonb_build_object(
                          'id', p.id, 'method', p.method, 'amount', p.amount, 'tip', p.tip, 'rounding', p.rounding,
                          'cash_given', p.cash_given, 'change', p.cash_given - p.amount - p.tip - p.rounding,
                          'reference', p.reference, 'status', p.status, 'created_at', p.created_at,
                          'mine', p.created_by = auth.uid()) order by p.created_at, p.id), '[]')
                 from public.payments p where p.bill_id = bl.id),
    'refunds', (select coalesce(jsonb_agg(jsonb_build_object(
                         'id', r.id, 'method', r.method, 'amount', r.amount, 'tip', r.tip, 'rounding', r.rounding,
                         'reference', r.reference, 'reason', r.reason, 'created_at', r.created_at,
                         'online', case when r.method = 'online' then authz.online_refund_state(r.id) end) order by r.created_at), '[]')
                from public.refunds r where r.bill_id = bl.id))
  from (select authz.bill_content_as_json(bl) as x) c, (select authz.bill_paid(bl.id) as paid, authz.online_held(bl.id) as held) m;
$$;

create or replace function authz.guest_bill_as_json(bl public.bills, p_guest_session_id uuid, p_saved boolean)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', case when p_saved then bl.id end, 'status', x -> 'status', 'bill_no', x -> 'bill_no', 'currency', x -> 'currency',
    'gross', x -> 'gross', 'discount', x -> 'discount', 'subtotal', x -> 'subtotal', 'service_charge', x -> 'service_charge',
    'tax', x -> 'tax', 'total', x -> 'total', 'paid', x -> 'paid', 'left', x -> 'left', 'paid_items', x -> 'paid_items',
    'held', x -> 'held', 'held_items', x -> 'held_items',
    'refunded', x -> 'refunded',
    'lines', (
      select coalesce(jsonb_agg(jsonb_build_object(
               'order_item_id', l -> 'order_item_id', 'order_no', l -> 'order_no', 'guest_name', l -> 'guest_name',
               'name_en', l -> 'name_en', 'name_ar', l -> 'name_ar', 'quantity', l -> 'quantity', 'gross', l -> 'gross',
               'options', l -> 'options',
               'mine', ob.guest_session_id is not distinct from p_guest_session_id) order by n), '[]')
      from jsonb_array_elements(x -> 'lines') with ordinality as e (l, n)
      join public.order_items i on i.id = (l ->> 'order_item_id')::uuid
      join public.order_batches ob on ob.id = i.batch_id))
  from (select authz.bill_as_json(bl) as x) j;
$$;

create or replace function public.undo_payment(p_payment_id uuid, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  x         record;
  p         public.payments%rowtype;
  v_reason  text := nullif(btrim(p_reason), '');
begin
  select * into p from public.payments where id = p_payment_id;
  begin
    select * into x from authz.open_bill(p.bill_id, 'payments.take');
  exception when no_data_found then
    raise exception 'Payment not found' using errcode = 'no_data_found';
  end;
  select * into p from public.payments where id = p_payment_id;   -- again, now that it is our turn
  if p.status = 'undone' then
    return authz.bill_as_json(x.bl);
  end if;
  if p.created_by is distinct from auth.uid()
     and not authz.has_permission('payments.refund', p.customer_id, p.brand_id, p.branch_id) then
    raise exception 'Only a manager can undo the payment of someone else' using errcode = 'insufficient_privilege';
  end if;
  if v_reason is null or length(v_reason) > 200 then
    raise exception 'A reason of at most 200 characters is needed' using errcode = 'invalid_parameter_value';
  end if;
  if (x.bl).status <> 'paying' then
    raise exception 'This bill is closed. Make a refund instead' using errcode = 'check_violation';
  end if;
  if exists (select 1 from public.cash_sessions where id = p.cash_session_id and closed_at is not null) then
    raise exception 'The cash session of this payment is closed' using errcode = 'check_violation';
  end if;
  update public.payments set status = 'undone', undone_at = now(), undone_by = auth.uid(), undone_reason = v_reason where id = p.id;
  if p.method = 'online' then   -- rule 7: all of it goes back to the card
    insert into public.online_refunds (customer_id, brand_id, branch_id, online_payment_id, amount, reason)
    select a.customer_id, a.brand_id, a.branch_id, a.id, a.amount + a.tip, 'undone' from public.online_payments a where a.payment_id = p.id;
  end if;
  perform authz.log_bill_event(x.b, x.bl, 'payment_undone', null);
  perform authz.log_branch_change(x.b, 'payment.undone', 'payments', p.id, null, jsonb_build_object(
    'bill_no', (x.bl).bill_no, 'method', p.method, 'amount', p.amount, 'tip', p.tip, 'currency', (x.bl).currency, 'reason', v_reason));
  return authz.bill_as_json(x.bl);
end;
$$;

create or replace function public.refund_bill(
  p_bill_id          uuid,
  p_items            jsonb,
  p_method           text,
  p_reason           text,
  p_submission_id    uuid,
  p_expected_amount  numeric,
  p_tip              numeric default 0,
  p_reference        text default null,
  p_cash_session_id  uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  x            record;
  v_old        public.refunds%rowtype;
  v_reason     text := nullif(btrim(p_reason), '');
  v_reference  text := nullif(btrim(p_reference), '');
  v_tip        numeric := coalesce(p_tip, 0);
  v_has_items  boolean := p_items is not null and jsonb_typeof(p_items) = 'array' and jsonb_array_length(p_items) > 0;
  v_before     jsonb;
  v_pieces     record;
  v_amount     numeric := 0;
  v_session    uuid;
  v_rounding   numeric := 0;
  v_id         uuid;
  m            record;
  i            record;
begin
  select * into x from authz.open_bill(p_bill_id, 'payments.refund');
  if p_submission_id is null then
    raise exception 'A submission id is needed' using errcode = 'invalid_parameter_value';
  end if;
  select * into v_old from public.refunds where submission_id = p_submission_id;
  if found then
    if v_old.bill_id <> p_bill_id or v_old.created_by is distinct from auth.uid() then
      raise exception 'This submission id was already used' using errcode = 'invalid_parameter_value';
    end if;
    return authz.bill_as_json(x.bl);
  end if;
  if (x.bl).status <> 'paid' then
    raise exception 'Only a paid bill can be refunded' using errcode = 'check_violation';
  end if;
  if v_reason is null or length(v_reason) > 200 then
    raise exception 'A reason of at most 200 characters is needed' using errcode = 'invalid_parameter_value';
  end if;
  if p_method is null or p_method not in ('cash', 'card', 'cliq', 'online') then
    raise exception 'Choose how the money goes back' using errcode = 'invalid_parameter_value';
  end if;
  if length(v_reference) > 60 then
    raise exception 'The number of the slip can be at most 60 characters' using errcode = 'invalid_parameter_value';
  end if;
  perform authz.check_amount(v_tip, (x.bl).currency);

  if v_has_items then
    select coalesce(jsonb_object_agg(l.order_item_id, authz.refunded_quantity(l.order_item_id)), '{}')
    into v_before from public.bill_items l where l.bill_id = p_bill_id;
    select * into v_pieces from authz.price_of_pieces(x.bl, p_items, v_before);
    v_amount := v_pieces.amount;
  end if;
  if v_amount + v_tip = 0 then
    raise exception 'There is nothing to give back' using errcode = 'invalid_parameter_value';
  end if;
  if p_expected_amount is distinct from v_amount then
    raise exception 'The amount has changed. Check the new amount' using errcode = 'check_violation';
  end if;

  -- Rule 8, per way of paying.
  select
    coalesce(sum(t.amount + t.tip) filter (where t.method = p_method), 0) as this_way,
    coalesce(sum(t.amount + t.tip) filter (where t.method <> 'online'), 0) as not_online,
    coalesce(sum(t.tip), 0) as tips
  into m
  from (select p.method, p.amount, p.tip from public.payments p where p.bill_id = p_bill_id and p.status = 'succeeded'
        union all
        select r.method, -r.amount, -r.tip from public.refunds r where r.bill_id = p_bill_id) t;
  if v_tip > m.tips then
    raise exception 'That is more than the tip' using errcode = 'check_violation', detail = m.tips::text;
  end if;
  if v_amount + v_tip > (case p_method when 'online' then m.this_way when 'cash' then m.not_online
                                      else least(m.not_online, m.this_way) end) then
    raise exception 'That is more than was paid this way' using errcode = 'check_violation';
  end if;

  if p_method = 'cash' then
    select s.id into v_session from public.cash_sessions s
    where s.branch_id = (x.b).id and s.closed_at is null
      and case when p_cash_session_id is null then s.cashier_id = auth.uid() else s.id = p_cash_session_id end;
    if v_session is null then
      raise exception 'Open your cash session first' using errcode = 'check_violation', detail = 'no_cash_session';
    end if;
    v_rounding := authz.round_cash(v_amount + v_tip, (x.b).brand_id) - (v_amount + v_tip);
  end if;

  insert into public.refunds
    (customer_id, brand_id, branch_id, bill_id, method, amount, tip, rounding, reference, cash_session_id, reason, submission_id)
  values ((x.b).customer_id, (x.b).brand_id, (x.b).id, p_bill_id, p_method, v_amount, v_tip, v_rounding, v_reference, v_session,
          v_reason, p_submission_id)
  returning id into v_id;
  if v_has_items then
    insert into public.refund_items (refund_id, bill_id, order_item_id, customer_id, brand_id, branch_id, quantity, amount)
    select v_id, p_bill_id, l.order_item_id, l.customer_id, l.brand_id, l.branch_id, r.q,
           authz.part_of_amount(l.total, (v_before ->> l.order_item_id::text)::int, (v_before ->> l.order_item_id::text)::int + r.q,
                                l.quantity, public.currency_decimals((x.bl).currency))
    from (select y.order_item_id, sum(y.quantity)::int as q from jsonb_array_elements(p_items) as e (x)
          cross join lateral jsonb_to_record(e.x) as y (order_item_id uuid, quantity int) group by y.order_item_id) r
    join public.bill_items l on l.order_item_id = r.order_item_id;

    -- Rule 9.
    for i in
      select oi.id from public.refund_items r join public.order_items oi on oi.id = r.order_item_id
      where r.refund_id = v_id and oi.status in ('sent', 'preparing', 'ready')
        and authz.refunded_quantity(oi.id) = oi.quantity
    loop
      perform authz.cancel_one_item(x.b, i.id, v_reason, null);
    end loop;
  end if;

  perform authz.log_bill_event(x.b, x.bl, 'refund_made', null);
  perform authz.log_branch_change(x.b, 'refund.made', 'refunds', v_id, null, jsonb_build_object(
    'bill_no', (x.bl).bill_no, 'method', p_method, 'amount', v_amount, 'tip', v_tip, 'currency', (x.bl).currency, 'reason', v_reason));
  return authz.bill_as_json(x.bl);
end;
$$;

-- Rule 7: a refund is shared out over the online payments of the bill, the
-- largest first. refund_bill() has already checked that there is enough.
create function authz.return_online()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_left  numeric := new.amount + new.tip;
  v_part  numeric;
  a       record;
begin
  for a in
    select o.id, o.amount + o.tip - (select coalesce(sum(r.amount), 0) from public.online_refunds r where r.online_payment_id = o.id) as room
    from public.online_payments o join public.payments p on p.id = o.payment_id
    where o.bill_id = new.bill_id and p.status = 'succeeded'
    order by room desc, o.created_at
  loop
    v_part := least(v_left, a.room);
    exit when v_part <= 0;
    insert into public.online_refunds (customer_id, brand_id, branch_id, online_payment_id, refund_id, amount, reason)
    values (new.customer_id, new.brand_id, new.branch_id, a.id, new.id, v_part, 'refund');
    v_left := v_left - v_part;
  end loop;
  if v_left > 0 then
    raise exception 'That is more than was paid this way' using errcode = 'check_violation';
  end if;
  return null;
end;
$$;
create trigger refunds_return_online after insert on public.refunds
  for each row when (new.method = 'online') execute function authz.return_online();

-- -----------------------------------------------------------------------------
-- 4. Settings of a company
-- -----------------------------------------------------------------------------
-- p_profile_id and p_server_key belong to the chosen mode. The key can stay
-- empty to keep the saved one, but not when the profile changes.
create function public.set_online_payment_settings(p_legal_entity_id uuid, p_mode text, p_profile_id text default null, p_server_key text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  e          public.legal_entities%rowtype;
  s          public.online_payment_settings%rowtype;
  v_profile  text := nullif(btrim(p_profile_id), '');
  v_key      text := nullif(btrim(p_server_key), '');
  v_old      text;
  v_key_id   uuid;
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
  if p_mode is null or p_mode not in ('off', 'practice', 'test', 'live') then
    raise exception 'Unknown mode' using errcode = 'invalid_parameter_value';
  end if;
  if p_mode <> 'off' and e.country <> 'JO' then
    raise exception 'Online payment works only for companies in Jordan' using errcode = 'check_violation';
  end if;

  select * into s from public.online_payment_settings where legal_entity_id = e.id;
  if p_mode in ('test', 'live') then
    v_old := case p_mode when 'test' then s.test_profile_id else s.live_profile_id end;
    v_key_id := case p_mode when 'test' then s.test_key_id else s.live_key_id end;
    if v_profile is null or v_profile !~ '^[0-9]{1,12}$' or length(v_key) > 500
       or (v_key is null and (v_key_id is null or v_profile <> v_old)) then
      raise exception 'The profile ID and the server key are needed' using errcode = 'invalid_parameter_value', detail = 'online_account';
    end if;
    if v_key is not null and v_key_id is null then
      v_key_id := vault.create_secret(v_key, 'paytabs ' || p_mode || ' ' || e.id, 'PayTabs server key of a company');
    elsif v_key is not null then
      perform vault.update_secret(v_key_id, v_key);
    end if;
  end if;

  insert into public.online_payment_settings as t
    (legal_entity_id, customer_id, mode, test_profile_id, test_key_id, live_profile_id, live_key_id, updated_by)
  values (e.id, e.customer_id, p_mode,
          case when p_mode = 'test' then v_profile else s.test_profile_id end, case when p_mode = 'test' then v_key_id else s.test_key_id end,
          case when p_mode = 'live' then v_profile else s.live_profile_id end, case when p_mode = 'live' then v_key_id else s.live_key_id end,
          auth.uid())
  on conflict (legal_entity_id) do update
  set mode = excluded.mode, test_profile_id = excluded.test_profile_id, test_key_id = excluded.test_key_id,
      live_profile_id = excluded.live_profile_id, live_key_id = excluded.live_key_id, updated_at = now(), updated_by = excluded.updated_by;
  -- Never the key, only that it was replaced.
  insert into public.audit_log (actor_user_id, action, customer_id, table_name, row_id, old_values, new_values)
  values (auth.uid(), 'online_payment_settings.updated', e.customer_id, 'legal_entities', e.id::text,
          case when s.legal_entity_id is not null then jsonb_build_object('mode', s.mode) end,
          jsonb_strip_nulls(jsonb_build_object('mode', p_mode, 'profile_id', case when p_mode in ('test', 'live') then v_profile end,
                                               'new_keys', v_key is not null)));
end;
$$;

-- -----------------------------------------------------------------------------
-- 5. For guests
-- -----------------------------------------------------------------------------
create function authz.online_settings_of(b public.branches)
returns public.online_payment_settings
language sql
stable
security definer
set search_path = ''
as $$
  select t.* from public.brands x join public.online_payment_settings t on t.legal_entity_id = x.legal_entity_id
  where x.id = b.brand_id and t.mode <> 'off' and b.currency = 'JOD';
$$;

-- Whether this phone can pay online here, and how its last try went.
create function public.guest_online(p_key text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  x  record;
  s  public.online_payment_settings%rowtype;
begin
  select * into x from authz.open_guest(p_key, false);
  s := authz.online_settings_of(x.b);
  return jsonb_build_object(
    'offered', s.mode is not null, 'practice', coalesce(s.mode in ('practice', 'test'), false),
    'last', (
      select jsonb_build_object('id', a.id, 'amount', a.amount, 'tip', a.tip, 'currency', a.currency, 'url', case when authz.is_held(a) then a.page_url end,
               'mode', a.mode, 'bill_id', a.bill_id,
               'state', case when a.status = 'paid' then 'paid' when a.status = 'extra' then 'returned' when a.status = 'failed' then 'failed'
                             when authz.is_held(a) then 'waiting' else 'checking' end)
      from (select * from public.online_payments o where o.guest_session_id = (x.g).id order by o.created_at desc limit 1) a
      join public.bills bl on bl.id = a.bill_id
      where bl.table_session_id is not distinct from (x.g).table_session_id
        and case a.status when 'paid' then a.finished_at > now() - interval '30 minutes'
                          when 'extra' then a.finished_at > now() - interval '12 hours'
                          when 'failed' then a.released_at is null and a.finished_at > now() - interval '10 minutes'
                          when 'problem' then false
                          else a.released_at is null and a.expires_at > now() - interval '30 minutes' end));
end;
$$;

-- The guest changed their mind. If the money arrives after all, it is used
-- when the share is still free, and otherwise goes back (rule 3).
create function public.guest_stop_online(p_key text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  x  record;
begin
  select * into x from authz.open_guest(p_key, true);
  update public.online_payments set released_at = now()
  where guest_session_id = (x.g).id and status in ('starting', 'open', 'failed') and released_at is null;
end;
$$;

-- -----------------------------------------------------------------------------
-- 6. Only for the server function online-payments
-- -----------------------------------------------------------------------------
create function authz.online_key(p_entity uuid, p_mode text)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select v.decrypted_secret from public.online_payment_settings s
  join vault.decrypted_secrets v on v.id = case p_mode when 'test' then s.test_key_id when 'live' then s.live_key_id end
  where s.legal_entity_id = p_entity;
$$;

create function authz.online_payment_as_json(a public.online_payments)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', a.id, 'mode', a.mode, 'status', a.status, 'held', authz.is_held(a), 'over', a.expires_at < now(), 'profile_id', a.profile_id,
    'server_key', authz.online_key(a.legal_entity_id, a.mode), 'total', a.amount + a.tip, 'currency', a.currency,
    'tran_ref', a.tran_ref, 'page_url', a.page_url, 'return_to', a.return_to, 'branch_id', a.branch_id,
    'title', (select coalesce(x.name_en, x.name_ar) from public.brands x where x.id = a.brand_id)
             || ' - bill ' || (select bl.bill_no from public.bills bl where bl.id = a.bill_id));
$$;

-- Starts a try and holds its share. p_bill_id empty: everything at the table
-- that is on no bill yet; p_order_no: an order at a counter, always paid whole.
-- p_amount is what the guest saw as their share.
create function public.start_online_payment(
  p_key text, p_bill_id uuid, p_order_no int, p_split jsonb, p_amount numeric, p_tip numeric,
  p_expected_total numeric, p_submission_id uuid, p_live boolean, p_return_to text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  x       record;
  s       public.online_payment_settings%rowtype;
  o       public.orders%rowtype;
  bl      public.bills%rowtype;
  a       public.online_payments%rowtype;
  v_left  numeric;
begin
  select * into x from authz.open_guest(p_key, true);
  select * into a from public.online_payments where submission_id = p_submission_id;
  if found then
    if a.guest_session_id is distinct from (x.g).id then
      raise exception 'This submission id was already used' using errcode = 'invalid_parameter_value';
    end if;
    return authz.online_payment_as_json(a) || '{"again": true}';
  end if;
  if p_submission_id is null or p_return_to is null or length(p_return_to) > 300 then
    raise exception 'A submission id is needed' using errcode = 'invalid_parameter_value';
  end if;
  s := authz.online_settings_of(x.b);
  if s.mode is null or (s.mode = 'live') <> p_live then   -- rule 5
    raise exception 'Online payment is not available here' using errcode = 'check_violation', detail = 'online_off';
  end if;
  if (select count(*) from public.online_payments where guest_session_id = (x.g).id and created_at > now() - interval '10 minutes') >= 10 then
    raise exception 'Too many tries. Please wait a few minutes' using errcode = 'check_violation', detail = 'too_many';
  end if;
  -- One try per phone at a time.
  update public.online_payments set released_at = now()
  where guest_session_id = (x.g).id and status in ('starting', 'open') and released_at is null;

  if (x.g).counter_id is not null then
    select * into o from public.orders where guest_session_id = (x.g).id and order_no = p_order_no and created_at > now() - interval '12 hours'
    order by created_at desc limit 1;
    if not found then
      raise exception 'Order not found' using errcode = 'no_data_found';
    end if;
    if o.paid_at is not null then
      raise exception 'This order is already paid' using errcode = 'check_violation';
    end if;
    select z.* into bl from public.bills z join public.bill_orders y on y.bill_id = z.id where y.order_id = o.id and z.status <> 'cancelled';
    if not found then
      if not exists (select 1 from public.order_items where order_id = o.id and status = 'waiting_payment') then
        raise exception 'This order was cancelled' using errcode = 'check_violation';
      end if;
      insert into public.bills (customer_id, brand_id, branch_id, whole_table, currency)
      values (o.customer_id, o.brand_id, o.branch_id, false, o.currency) returning * into bl;
      insert into public.bill_orders (bill_id, order_id, customer_id, brand_id, branch_id)
      values (bl.id, o.id, o.customer_id, o.brand_id, o.branch_id);
    end if;
  else
    bl := authz.guest_bill_row(x.g, x.b, p_bill_id);
    if p_bill_id is null then
      insert into public.bills (customer_id, brand_id, branch_id, table_session_id, whole_table, currency)
      values (bl.customer_id, bl.brand_id, bl.branch_id, bl.table_session_id, true, bl.currency) returning * into bl;
      perform authz.log_order_event(x.b, 'bill_opened', bl.table_session_id, null, null, jsonb_build_object('bill_id', bl.id), null, (x.g).id);
    end if;
  end if;
  if bl.status not in ('open', 'paying') then
    raise exception 'This bill is already closed' using errcode = 'check_violation';
  end if;
  if p_expected_total is distinct from authz.bill_total(bl) then
    raise exception 'The bill has changed. Check the new total' using errcode = 'check_violation';
  end if;
  bl := authz.fix_bill(x.b, bl.id);

  perform authz.check_amount(p_amount, bl.currency);
  perform authz.check_amount(coalesce(p_tip, 0), bl.currency);
  v_left := bl.total - authz.bill_paid(bl.id) - authz.online_held(bl.id);
  if p_split is not null and p_amount is distinct from (authz.split_bill(bl, p_split) -> 'shares' ->> 0)::numeric
     or (x.g).counter_id is not null and p_amount is distinct from v_left then
    raise exception 'The bill has changed. Check the new total' using errcode = 'check_violation';
  end if;
  if p_amount > v_left then
    raise exception 'Less than this is left to pay' using errcode = 'check_violation', detail = v_left::text;
  end if;
  if p_amount = 0 or p_amount + coalesce(p_tip, 0) < 0.010 then   -- PayTabs' smallest amount
    raise exception 'This is not a valid amount' using errcode = 'invalid_parameter_value';
  end if;

  insert into public.online_payments
    (customer_id, brand_id, branch_id, bill_id, legal_entity_id, mode, profile_id, guest_session_id, amount, tip, currency, items, submission_id, return_to)
  values (bl.customer_id, bl.brand_id, bl.branch_id, bl.id, s.legal_entity_id, s.mode,
          case s.mode when 'test' then s.test_profile_id when 'live' then s.live_profile_id end, (x.g).id, p_amount, coalesce(p_tip, 0), bl.currency,
          case when p_split ->> 'way' = 'items' then (
            select jsonb_agg(jsonb_build_object('order_item_id', z.id, 'quantity', z.n))
            from (select (i ->> 'order_item_id')::uuid as id, sum((i ->> 'quantity')::int) as n
                  from jsonb_array_elements(p_split -> 'shares' -> 0) i group by 1) z) end,
          p_submission_id, p_return_to)
  returning * into a;
  update public.bill_requests set closed_at = now() where guest_session_id = (x.g).id and closed_at is null;
  perform authz.log_order_event(x.b, 'online_started', bl.table_session_id, o.id, null, jsonb_build_object('bill_id', bl.id), null, (x.g).id);
  return authz.online_payment_as_json(a);
end;
$$;

create function public.save_online_page(p_id uuid, p_tran_ref text, p_page_url text)
returns void
language sql
security definer
set search_path = ''
as $$
  update public.online_payments
  set status = 'open', tran_ref = left(p_tran_ref, 60), page_url = p_page_url, next_check_at = now()
  where id = p_id and status = 'starting';
$$;

-- For PayTabs' message (p_key empty), or for the phone that is paying.
create function public.online_payment_for_server(p_id uuid, p_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  a  public.online_payments%rowtype;
begin
  select * into a from public.online_payments where id = p_id;
  if not found or p_key is not null and a.guest_session_id is distinct from ((authz.open_guest(p_key, false)).g).id then
    raise exception 'Payment not found' using errcode = 'no_data_found';
  end if;
  return authz.online_payment_as_json(a);
end;
$$;

-- p_result: paid, failed, or unknown = no clear answer yet, asked again later.
-- p_total and p_currency are what PayTabs says was paid (rule 1).
create function public.save_online_result(p_id uuid, p_result text, p_tran_ref text, p_total numeric, p_currency text, p_message text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  a       public.online_payments%rowtype;
  b       public.branches%rowtype;
  bl      public.bills%rowtype;
  v_ref   text := coalesce(nullif(btrim(p_tran_ref), ''), 'online');
  v_id    uuid;
  v_fits  boolean;
begin
  if p_result is null or p_result not in ('paid', 'failed', 'unknown') then
    raise exception 'Unknown result' using errcode = 'invalid_parameter_value';
  end if;
  select z.* into b from public.branches z where z.id = (select y.branch_id from public.online_payments y where y.id = p_id);
  if not found then
    raise exception 'Payment not found' using errcode = 'no_data_found';
  end if;
  perform authz.lock_branch_orders(b.id);
  select * into a from public.online_payments where id = p_id for update;
  if a.status in ('paid', 'extra', 'problem') then   -- rule 4
    return a.status;
  end if;

  if p_result <> 'paid' then
    update public.online_payments
    set status = case when p_result = 'failed' or created_at < now() - interval '1 day' then 'failed' else status end,
        finished_at = case when p_result = 'failed' or created_at < now() - interval '1 day' then coalesce(finished_at, now()) end,
        message = left(p_message, 300), checks = checks + 1,
        next_check_at = now() + least(power(2, least(checks, 10)), 120) * interval '1 minute'
    where id = a.id and status in ('starting', 'open') returning * into a;
    return coalesce(a.status, 'failed');
  end if;

  if p_total is distinct from a.amount + a.tip or p_currency is distinct from a.currency::text then
    update public.online_payments
    set status = 'problem', tran_ref = left(v_ref, 60), finished_at = now(),
        message = left(format('Paid: %s %s. %s', p_total, p_currency, p_message), 300) where id = a.id;
    return 'problem';
  end if;

  select * into bl from public.bills where id = a.bill_id;
  v_fits := bl.status = 'paying' and a.amount <= bl.total - authz.bill_paid(bl.id) - authz.online_held(bl.id, a.id)
    and not exists (
      select 1 from jsonb_array_elements(coalesce(a.items, '[]')) i
      join public.bill_items l on l.order_item_id = (i ->> 'order_item_id')::uuid
      where (i ->> 'quantity')::int + coalesce((authz.taken_pieces(bl, a.id) ->> l.order_item_id::text)::int, 0) > l.quantity);
  if not v_fits then   -- rule 3
    update public.online_payments
    set status = 'extra', tran_ref = left(v_ref, 60), message = left(p_message, 300), finished_at = now() where id = a.id;
    insert into public.online_refunds (customer_id, brand_id, branch_id, online_payment_id, amount, reason)
    values (a.customer_id, a.brand_id, a.branch_id, a.id, a.amount + a.tip, 'extra');
    perform authz.log_branch_change(b, 'online_payment.returned', 'online_payments', a.id, null, jsonb_build_object(
      'bill_no', bl.bill_no, 'amount', a.amount, 'tip', a.tip, 'currency', a.currency));
    return 'extra';
  end if;

  insert into public.payments (customer_id, brand_id, branch_id, bill_id, method, amount, tip, reference, submission_id)
  values (a.customer_id, a.brand_id, a.branch_id, a.bill_id, 'online', a.amount, a.tip, left(v_ref, 60), a.id) returning id into v_id;
  insert into public.payment_items (payment_id, bill_id, order_item_id, customer_id, brand_id, branch_id, quantity)
  select v_id, a.bill_id, (i ->> 'order_item_id')::uuid, a.customer_id, a.brand_id, a.branch_id, (i ->> 'quantity')::int
  from jsonb_array_elements(coalesce(a.items, '[]')) i;
  update public.online_payments
  set status = 'paid', payment_id = v_id, tran_ref = left(v_ref, 60), message = left(p_message, 300), finished_at = now() where id = a.id;
  perform authz.log_bill_event(b, bl, 'payment_taken', null);
  perform authz.log_branch_change(b, 'payment.taken', 'payments', v_id, null, jsonb_build_object(
    'bill_no', bl.bill_no, 'method', 'online', 'amount', a.amount, 'tip', a.tip, 'currency', a.currency));
  perform authz.close_bill_if_paid(b, bl.id);
  return 'paid';
end;
$$;

-- Tries nobody answered about, and refunds to send. Each is handed to one
-- caller at a time; it is free again after two minutes.
create function public.claim_online_work(p_branch_id uuid, p_live boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_payments  uuid[];
  v_refunds   uuid[];
begin
  select array_agg(z.id) into v_payments from (
    select a.id from public.online_payments a
    where a.branch_id = p_branch_id and a.status in ('starting', 'open') and (a.expires_at < now() or a.released_at is not null)
      and a.next_check_at <= now() and (a.mode = 'live') = p_live
    order by a.next_check_at limit 10 for update skip locked) z;
  update public.online_payments set next_check_at = now() + interval '2 minutes' where id = any (v_payments);
  select array_agg(z.id) into v_refunds from (
    select r.id from public.online_refunds r join public.online_payments a on a.id = r.online_payment_id
    where r.branch_id = p_branch_id and (a.mode = 'live') = p_live
      and (r.status = 'waiting' and r.next_try_at <= now() or r.status = 'sending' and r.sent_at < now() - interval '2 minutes')
    order by r.created_at limit 10 for update of r skip locked) z;
  update public.online_refunds set status = 'sending', sent_at = now(), attempts = attempts + 1 where id = any (v_refunds);
  return jsonb_build_object(
    'payments', (select coalesce(jsonb_agg(authz.online_payment_as_json(a)), '[]') from public.online_payments a where a.id = any (v_payments)),
    'refunds', (
      -- again: it was tried before, so ask first whether it was already done
      select coalesce(jsonb_agg(jsonb_build_object(
               'id', r.id, 'amount', r.amount, 'again', r.attempts > 1, 'mode', a.mode, 'currency', a.currency, 'tran_ref', a.tran_ref,
               'profile_id', a.profile_id, 'server_key', authz.online_key(a.legal_entity_id, a.mode))), '[]')
      from public.online_refunds r join public.online_payments a on a.id = r.online_payment_id where r.id = any (v_refunds)));
end;
$$;

-- p_result: done, failed, or unknown = asked again later.
create function public.save_online_refund(p_id uuid, p_result text, p_tran_ref text, p_message text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_result is null or p_result not in ('done', 'failed', 'unknown') then
    raise exception 'Unknown result' using errcode = 'invalid_parameter_value';
  end if;
  update public.online_refunds
  set status = case p_result when 'unknown' then 'waiting' else p_result end, tran_ref = coalesce(left(p_tran_ref, 60), tran_ref),
      message = left(p_message, 300), finished_at = case when p_result = 'done' then now() end,
      next_try_at = now() + least(power(2, least(attempts, 10)), 360) * interval '1 minute'
  where id = p_id and status in ('sending', 'waiting', 'failed');
end;
$$;

-- -----------------------------------------------------------------------------
-- 7. For staff
-- -----------------------------------------------------------------------------
-- The guest left, or wants to pay another way: their share is free again.
create function public.release_online_payment(p_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  a  public.online_payments%rowtype;
  b  public.branches;
begin
  select * into a from public.online_payments where id = p_id;
  begin
    b := authz.open_branch_for_orders(a.branch_id, 'payments.take');
  exception when no_data_found then
    raise exception 'Payment not found' using errcode = 'no_data_found';
  end;
  perform authz.lock_branch_orders(b.id);
  update public.online_payments set released_at = now() where id = p_id and status in ('starting', 'open') and released_at is null;
end;
$$;

-- What is not finished. due: the server function has something to do.
create function public.open_online_payments(p_branch_id uuid)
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
    'due', exists (select 1 from public.online_payments a where a.branch_id = b.id and a.status in ('starting', 'open')
                     and (a.expires_at < now() or a.released_at is not null) and a.next_check_at <= now())
        or exists (select 1 from public.online_refunds r where r.branch_id = b.id
                     and (r.status = 'waiting' and r.next_try_at <= now() or r.status = 'sending' and r.sent_at < now() - interval '2 minutes')),
    'refunds', (
      select coalesce(jsonb_agg(jsonb_build_object('id', z.id, 'bill_id', z.bill_id, 'bill_no', z.bill_no, 'amount', z.amount, 'currency', z.currency,
               'reason', z.reason, 'status', z.status, 'message', z.message, 'tran_ref', z.tran_ref, 'mode', z.mode, 'created_at', z.created_at)
             order by z.created_at), '[]')
      from (select r.id, a.bill_id, bl.bill_no, r.amount, a.currency, r.reason, r.status, r.message, a.tran_ref, a.mode, r.created_at
            from public.online_refunds r join public.online_payments a on a.id = r.online_payment_id join public.bills bl on bl.id = a.bill_id
            where r.branch_id = b.id and r.status in ('waiting', 'sending', 'failed') order by r.created_at limit 50) z),
    'problems', (
      select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'bill_id', a.bill_id, 'bill_no', bl.bill_no, 'amount', a.amount + a.tip,
               'currency', a.currency, 'message', a.message, 'tran_ref', a.tran_ref, 'created_at', a.created_at) order by a.created_at), '[]')
      from public.online_payments a join public.bills bl on bl.id = a.bill_id
      where a.branch_id = b.id and a.status = 'problem' and a.created_at > now() - interval '30 days'));
end;
$$;

create function authz.failed_online_refund(p_id uuid)
returns public.online_refunds
language plpgsql
security definer
set search_path = ''
as $$
declare
  r  public.online_refunds%rowtype;
begin
  select * into r from public.online_refunds where id = p_id;
  begin
    perform authz.open_branch_for_orders(r.branch_id, 'payments.refund');
  exception when no_data_found then
    raise exception 'Refund not found' using errcode = 'no_data_found';
  end;
  select * into r from public.online_refunds where id = p_id for update;
  return r;
end;
$$;

create function public.retry_online_refund(p_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  r  public.online_refunds := authz.failed_online_refund(p_id);
begin
  update public.online_refunds set status = 'waiting', next_try_at = now() where id = r.id and status in ('failed', 'waiting');
end;
$$;

-- For a refund that PayTabs refuses: the manager gave the money back another
-- way, for example in the PayTabs dashboard, and says how.
create function public.settle_online_refund(p_id uuid, p_note text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  r       public.online_refunds := authz.failed_online_refund(p_id);
  v_note  text := nullif(btrim(p_note), '');
begin
  if v_note is null or length(v_note) > 200 then
    raise exception 'A reason of at most 200 characters is needed' using errcode = 'invalid_parameter_value';
  end if;
  if r.status = 'settled' then
    return;
  end if;
  if r.status <> 'failed' then
    raise exception 'This refund is still on its way' using errcode = 'check_violation';
  end if;
  update public.online_refunds set status = 'settled', settled_by = auth.uid(), settled_note = v_note, finished_at = now() where id = r.id;
  perform authz.log_branch_change((select b from public.branches b where b.id = r.branch_id), 'online_refund.settled', 'online_refunds', r.id, null,
    jsonb_build_object('amount', r.amount, 'reason', v_note));
end;
$$;

-- -----------------------------------------------------------------------------
-- 8. Who may call and see what
-- -----------------------------------------------------------------------------
revoke all on function
  authz.is_held(public.online_payments),
  authz.online_held(uuid, uuid),
  authz.held_pieces(uuid, uuid),
  authz.taken_pieces(public.bills, uuid),
  authz.check_nobody_is_paying(),
  authz.online_refund_state(uuid),
  authz.return_online(),
  authz.online_settings_of(public.branches),
  authz.online_key(uuid, text),
  authz.online_payment_as_json(public.online_payments),
  authz.failed_online_refund(uuid)
  from public, anon, authenticated;
revoke all on function
  public.set_online_payment_settings(uuid, text, text, text),
  public.guest_online(text),
  public.guest_stop_online(text),
  public.start_online_payment(text, uuid, int, jsonb, numeric, numeric, numeric, uuid, boolean, text),
  public.save_online_page(uuid, text, text),
  public.online_payment_for_server(uuid, text),
  public.save_online_result(uuid, text, text, numeric, text, text),
  public.claim_online_work(uuid, boolean),
  public.save_online_refund(uuid, text, text, text),
  public.release_online_payment(uuid),
  public.open_online_payments(uuid),
  public.retry_online_refund(uuid),
  public.settle_online_refund(uuid, text)
  from public, anon, authenticated;
grant execute on function public.guest_online(text), public.guest_stop_online(text) to anon, authenticated;
grant execute on function
  public.set_online_payment_settings(uuid, text, text, text),
  public.release_online_payment(uuid),
  public.open_online_payments(uuid),
  public.retry_online_refund(uuid),
  public.settle_online_refund(uuid, text)
  to authenticated;
grant execute on function
  public.start_online_payment(text, uuid, int, jsonb, numeric, numeric, numeric, uuid, boolean, text),
  public.save_online_page(uuid, text, text),
  public.online_payment_for_server(uuid, text),
  public.save_online_result(uuid, text, text, numeric, text, text),
  public.claim_online_work(uuid, boolean),
  public.save_online_refund(uuid, text, text, text)
  to service_role;

alter table public.online_payment_settings enable row level security;
alter table public.online_payments enable row level security;   -- no direct access: see sections 5 and 7
alter table public.online_refunds enable row level security;    -- the same
revoke all on table public.online_payment_settings, public.online_payments, public.online_refunds from anon, authenticated;
grant select (legal_entity_id, customer_id, mode, test_profile_id, live_profile_id, updated_at) on public.online_payment_settings to authenticated;
create policy online_payment_settings_select on public.online_payment_settings
  for select to authenticated using (authz.has_permission('legal_entity.manage', customer_id, null, null));
