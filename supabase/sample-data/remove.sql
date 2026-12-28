-- =============================================================================
-- Removes the sample data of load.sql: its three groups, everything inside
-- them, and the sample people (their emails end in @zen.test).
-- Other groups and your own login are not touched. DEVELOPMENT ONLY.
-- =============================================================================
begin;
do $$
declare
  v_customers  uuid[] := (select array_agg(md5('hello-zen-sample:customer:' || k)::uuid) from unnest('{qamar,sahel,zaman}'::text[]) k);
  v_people     uuid[] := (select array_agg(id) from auth.users u where u.id = md5('hello-zen-sample:user:' || replace(u.email, '@zen.test', ''))::uuid);
  v_secrets    uuid[];
  t            text;
begin
  if exists (select 1 from public.tax_settings where mode = 'live')
     or exists (select 1 from public.online_payment_settings where mode = 'live') then
    raise exception 'STOPPED, nothing was changed: a company here uses live tax invoices or live payments, so this is not a test database';
  end if;
  select array_agg(id) into v_secrets from (
    select keys_id as id from public.tax_settings where customer_id = any (v_customers) and keys_id is not null
    union all select test_key_id from public.online_payment_settings where customer_id = any (v_customers) and test_key_id is not null) x;
  -- Sent orders, bills and history may never be deleted. Only here, and only
  -- for the sample groups, those locks are off until the end of this block.
  execute 'set local session_replication_role = replica';
  delete from public.bill_counters where branch_id in (select id from public.branches where customer_id = any (v_customers));
  delete from public.order_counters where branch_id in (select id from public.branches where customer_id = any (v_customers));
  for t in select c.table_name from information_schema.columns c join information_schema.tables x using (table_schema, table_name)
           where c.table_schema = 'public' and c.column_name = 'customer_id' and x.table_type = 'BASE TABLE' loop
    execute format('delete from public.%I where customer_id = any ($1)', t) using v_customers;
  end loop;
  delete from public.customers where id = any (v_customers);
  delete from public.audit_log where table_name = 'user_profiles' and row_id = any (v_people::text[]);
  execute 'set local session_replication_role = origin';
  if v_secrets is not null then
    delete from vault.secrets where id = any (v_secrets);
  end if;
  delete from auth.users where id = any (v_people);
end $$;
commit;
select 'The sample data is gone' as result;
