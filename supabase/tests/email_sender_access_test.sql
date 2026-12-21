-- Tests for migration 20261221140000_email_sender_access.sql
-- The secret-key role may do only the two small jobs of the email sender.
\set ON_ERROR_STOP on
set client_min_messages = warning;
\o /dev/null

create function public.t_eq(actual bigint, expected bigint, label text) returns void
language plpgsql as $$
begin
  if actual is distinct from expected then
    raise exception 'FAIL: % (expected %, got %)', label, expected, actual;
  end if;
  raise notice 'PASS: %', label;
end $$;
create function public.t_fails(stmt text, code text, label text) returns void
language plpgsql as $$
begin
  begin
    execute stmt;
  exception when others then
    if sqlstate <> code then
      raise exception 'FAIL: % (expected error %, got %: %)', label, code, sqlstate, sqlerrm;
    end if;
    raise notice 'PASS: %', label;
    return;
  end;
  raise exception 'FAIL: % (statement succeeded but should have failed)', label;
end $$;
create function public.t_rows(stmt text) returns bigint
language plpgsql as $$
declare n bigint;
begin
  execute stmt;
  get diagnostics n = row_count;
  return n;
end $$;
grant execute on function public.t_eq(bigint, bigint, text), public.t_fails(text, text, text),
  public.t_rows(text) to service_role;

insert into auth.users (id, email) values ('00000000-0000-0000-0000-000000000001', 'Owner.A@test');
insert into customers (id, name_en) values ('a0000000-0000-0000-0000-000000000000', 'Customer A');
insert into invitations (id, email, role_id, scope_level, customer_id) values
  ('c0000000-0000-0000-0000-000000000001', 'new@test', 'customer_admin', 'customer', 'a0000000-0000-0000-0000-000000000000');

set client_min_messages = notice;
set role service_role;
select t_eq((select count(*) from user_profiles where email ilike 'owner.a@test'), 1, 'secret-key role can check whether an email has a login');
select t_eq(t_rows($$update invitations set email_sent_at = now() where id = 'c0000000-0000-0000-0000-000000000001'$$), 1, 'secret-key role can record that the invite email was sent');
select t_fails($$update invitations set role_id = 'customer_owner'$$, '42501', 'secret-key role cannot change the role of an invite');
select t_fails($$select phone from user_profiles$$, '42501', 'secret-key role cannot read other profile details');
select t_fails($$insert into assignments (user_id, role_id, scope_level, customer_id) values
  ('00000000-0000-0000-0000-000000000001', 'customer_owner', 'customer', 'a0000000-0000-0000-0000-000000000000')$$,
  '42501', 'secret-key role cannot grant roles through the API');
reset role;
select t_eq((select count(*) from audit_log where action = 'invitation.updated' and new_values ? 'email_sent_at'), 1, 'recording the email is in the audit log');

\o
\echo 'ALL TESTS PASSED'
