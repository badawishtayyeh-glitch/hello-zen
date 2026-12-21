-- =============================================================================
-- Migration: invitations, audit log and staff tools (Phase 1, step 3)
-- =============================================================================
-- Adds:
--   invitations   one pending staff invite (email + role + place)
--   audit_log     one recorded action; nobody can change or delete it
--
-- Staff tools (functions the app calls; each re-checks the caller's rights):
--   invite_staff(email, role, place)       invite someone by email
--   cancel_invitation(invitation)          withdraw a pending invite
--   accept_my_invitations()                the app calls this after every
--                                          login: turns the person's pending
--                                          invites into real assignments
--   grant_role(person, role, place)        give a role to someone already on
--                                          your staff
--   end_assignment(assignment)             end one role (kept as history)
--   remove_person_from_customer(person, customer)
--                                          end every role of that person in
--                                          that customer that you may manage
--   set_user_blocked(person, true/false)   Platform only: block a login
--                                          everywhere
--
-- And one owner decision (Dec 21, 2026):
--   A SUSPENDED customer is READ-ONLY. Its staff can still log in and see
--   their data, but every change (editing, creating, inviting, granting) is
--   refused until Platform staff reactivate the account. Platform staff are
--   not limited by this.
--
-- Spec: docs/phase-1/platform-foundation-spec.md
--
-- NOT in this step (later PRs):
--   * Actually SENDING the invite email. That needs Supabase's secret key, so
--     it will be a small server function (Supabase Edge Function) that reads
--     new invitations and calls Supabase's "invite user by email". The
--     email_sent_at column is ready for it.
--   * Stopping a blocked person from logging in at all. Today a blocked
--     person can still log in but sees nothing and can change nothing; the
--     same Edge Function step will also "ban" the login in Supabase Auth.
--   * Recording Support Admin *views* (reads) in the audit log.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. Suspended customers are read-only (owner decision, Dec 21, 2026)
-- -----------------------------------------------------------------------------
-- has_permission() is the single place every access rule and staff tool asks
-- "may this person do X here?". We add one condition: for a suspended
-- customer, only "*.view" permissions still count for customer, brand and
-- branch staff. Everything else is the same as step 2.
create or replace function authz.has_permission(
  p_permission  text,
  p_customer_id uuid,
  p_brand_id    uuid,
  p_branch_id   uuid
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from authz.my_active_assignments() a
    join public.role_permissions rp
      on rp.role_id = a.role_id and rp.permission_id = p_permission
    where
      (a.scope_level = 'platform' and authz.platform_reaches(a.role_id, p_customer_id))
      or (
        -- An assignment covers its own place and everything below it.
        a.customer_id = p_customer_id
        and (a.brand_id  is null or a.brand_id  = p_brand_id)
        and (a.branch_id is null or a.branch_id = p_branch_id)
        -- Suspended customer: read-only for its own staff.
        and (p_permission like '%.view'
             or not exists (select 1 from public.customers c
                            where c.id = p_customer_id and c.status = 'suspended'))
      )
  );
$$;

-- -----------------------------------------------------------------------------
-- 2. Small fixes to the assignments table
-- -----------------------------------------------------------------------------
-- Allow ending an assignment in the same moment it starts (an assignment that
-- is ended before it ever started simply never counted).
alter table public.assignments drop constraint assignments_ends_after_start;
alter table public.assignments
  add constraint assignments_ends_after_start check (ends_at is null or ends_at >= starts_at);

-- One person cannot hold the same role at the same place twice at once.
create unique index assignments_one_open_per_role_place
  on public.assignments (user_id, role_id, customer_id, brand_id, branch_id)
  nulls not distinct
  where ends_at is null;

-- New permission: block or unblock a login everywhere (Platform Super Admin).
insert into public.permissions (id, description_en) values
  ('user.block', 'Platform: block or unblock a person''s login everywhere');
insert into public.role_permissions (role_id, permission_id) values
  ('platform_super_admin', 'user.block');

-- -----------------------------------------------------------------------------
-- 3. invitations: one pending staff invite
-- -----------------------------------------------------------------------------
create table public.invitations (
  id             uuid primary key default gen_random_uuid(),
  email          text not null check (email = lower(btrim(email))
                                      and email ~ '^[^@\s]+@[^@\s]+$'),
  role_id        text not null,
  scope_level    text not null,   -- copied from the role, checked below
  customer_id    uuid references public.customers (id) on delete restrict,
  brand_id       uuid,
  branch_id      uuid,
  invited_by     uuid references auth.users (id) on delete set null,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  expires_at     timestamptz not null default now() + interval '7 days',
  email_sent_at  timestamptz,     -- set by the email sender (later step)
  accepted_at    timestamptz,
  accepted_by    uuid references auth.users (id) on delete set null,
  assignment_id  uuid references public.assignments (id) on delete restrict,
  cancelled_at   timestamptz,
  cancelled_by   uuid references auth.users (id) on delete set null,

  -- Same place rules as assignments: the place matches the role's level,
  -- the brand is in the customer, the branch is in the brand.
  constraint invitations_role_scope_fkey
    foreign key (role_id, scope_level) references public.roles (id, scope_level),
  constraint invitations_place_matches_level check (
    case scope_level
      when 'platform' then customer_id is null     and brand_id is null     and branch_id is null
      when 'customer' then customer_id is not null and brand_id is null     and branch_id is null
      when 'brand'    then customer_id is not null and brand_id is not null and branch_id is null
      when 'branch'   then customer_id is not null and brand_id is not null and branch_id is not null
    end
  ),
  constraint invitations_brand_in_customer_fkey
    foreign key (brand_id, customer_id) references public.brands (id, customer_id),
  constraint invitations_branch_in_brand_fkey
    foreign key (branch_id, brand_id, customer_id)
    references public.branches (id, brand_id, customer_id),
  constraint invitations_not_both_accepted_and_cancelled check (
    accepted_at is null or cancelled_at is null
  )
);

create index invitations_email_idx       on public.invitations (email);
create index invitations_customer_id_idx on public.invitations (customer_id);

comment on table public.invitations is
  'A staff invite: this email should get this role at this place. Created only through invite_staff().';

create trigger invitations_set_updated_at
  before update on public.invitations
  for each row execute function public.set_updated_at();

alter table public.invitations enable row level security;
revoke all on table public.invitations from anon, authenticated;
grant select on table public.invitations to authenticated;

-- Managers see invites for places they can see staff of; a person sees the
-- invites sent to their own email. No writes from the app: staff tools only.
create policy invitations_select on public.invitations
  for select to authenticated
  using (
    authz.has_permission('staff.view', customer_id, brand_id, branch_id)
    or email = (select lower(u.email) from public.user_profiles u where u.id = (select auth.uid()))
  );

-- -----------------------------------------------------------------------------
-- 4. audit_log: insert-only history of important actions
-- -----------------------------------------------------------------------------
create table public.audit_log (
  id             bigint generated always as identity primary key,
  occurred_at    timestamptz not null default now(),
  -- Who: the logged-in person (NULL = server-side code). Plain columns, not
  -- links, so deleting a login or a customer can never rewrite history.
  actor_user_id  uuid,
  action         text not null,     -- e.g. 'branch.updated', 'assignment.granted'
  -- Where
  customer_id    uuid,
  brand_id       uuid,
  branch_id      uuid,
  -- What changed
  table_name     text not null,
  row_id         text not null,
  old_values     jsonb,             -- only the fields that changed
  new_values     jsonb
);

create index audit_log_customer_time_idx on public.audit_log (customer_id, occurred_at desc);
create index audit_log_actor_idx         on public.audit_log (actor_user_id);

comment on table public.audit_log is
  'Permanent record of important actions. Insert-only: nobody (Owner, Platform staff or server code) can change or delete an entry. Kept at least 7 years.';

-- Insert-only, for EVERYONE: any UPDATE, DELETE or TRUNCATE is refused.
create function authz.audit_log_is_insert_only()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'The audit log cannot be changed or deleted'
    using errcode = 'insufficient_privilege';
end;
$$;

create trigger audit_log_no_update_or_delete
  before update or delete on public.audit_log
  for each row execute function authz.audit_log_is_insert_only();
create trigger audit_log_no_truncate
  before truncate on public.audit_log
  for each statement execute function authz.audit_log_is_insert_only();

alter table public.audit_log enable row level security;
revoke all on table public.audit_log from anon, authenticated;
grant select on table public.audit_log to authenticated;

-- Owners and Administrators read their own customer's log; Platform Super
-- Admins read everything (including entries with no customer).
create policy audit_log_select on public.audit_log
  for select to authenticated
  using (authz.has_permission('audit.view', customer_id, null, null));

-- One trigger function records every change on the watched tables.
create function authz.audit_row_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  o       jsonb := case when tg_op = 'UPDATE' then to_jsonb(old) end;
  n       jsonb := to_jsonb(new);
  entity  text;
  verb    text;
  k       text;
  o_diff  jsonb := '{}';
  n_diff  jsonb := '{}';
begin
  entity := case tg_table_name
              when 'customers'      then 'customer'
              when 'legal_entities' then 'legal_entity'
              when 'brands'         then 'brand'
              when 'branches'       then 'branch'
              when 'assignments'    then 'assignment'
              when 'invitations'    then 'invitation'
              when 'user_profiles'  then 'user'
              else tg_table_name
            end;

  if tg_op = 'INSERT' then
    verb := case entity when 'assignment' then 'granted' else 'created' end;
    n_diff := n - 'updated_at';
    o_diff := null;
  else
    -- Keep only the fields that actually changed.
    for k in select jsonb_object_keys(n) loop
      if k <> 'updated_at' and (o -> k) is distinct from (n -> k) then
        o_diff := o_diff || jsonb_build_object(k, o -> k);
        n_diff := n_diff || jsonb_build_object(k, n -> k);
      end if;
    end loop;
    if n_diff = '{}' then
      return null;   -- nothing worth recording
    end if;

    verb := case
      when n_diff ? 'archived_at'  and n ->> 'archived_at'  is not null then 'archived'
      when n_diff ? 'archived_at'                                       then 'unarchived'
      when n_diff ? 'ends_at'      and n ->> 'ends_at'      is not null then 'ended'
      when n_diff ? 'is_blocked'   and (n ->> 'is_blocked')::boolean    then 'blocked'
      when n_diff ? 'is_blocked'                                        then 'unblocked'
      when n_diff ? 'accepted_at'  and n ->> 'accepted_at'  is not null then 'accepted'
      when n_diff ? 'cancelled_at' and n ->> 'cancelled_at' is not null then 'cancelled'
      when n_diff ? 'status'                                            then 'status_changed'
      when n_diff ? 'support_access_until'                              then 'support_window_changed'
      else 'updated'
    end;
  end if;

  insert into public.audit_log
    (actor_user_id, action, customer_id, brand_id, branch_id, table_name, row_id, old_values, new_values)
  values (
    auth.uid(),
    entity || '.' || verb,
    case when tg_table_name = 'customers' then (n ->> 'id')::uuid else (n ->> 'customer_id')::uuid end,
    case when tg_table_name = 'brands'    then (n ->> 'id')::uuid else (n ->> 'brand_id')::uuid end,
    case when tg_table_name = 'branches'  then (n ->> 'id')::uuid else (n ->> 'branch_id')::uuid end,
    tg_table_name,
    n ->> 'id',
    o_diff,
    n_diff
  );
  return null;
end;
$$;

revoke all on function authz.audit_row_change(), authz.audit_log_is_insert_only() from public, anon;

create trigger customers_audit      after insert or update on public.customers      for each row execute function authz.audit_row_change();
create trigger legal_entities_audit after insert or update on public.legal_entities for each row execute function authz.audit_row_change();
create trigger brands_audit         after insert or update on public.brands         for each row execute function authz.audit_row_change();
create trigger branches_audit       after insert or update on public.branches       for each row execute function authz.audit_row_change();
create trigger assignments_audit    after insert or update on public.assignments    for each row execute function authz.audit_row_change();
create trigger invitations_audit    after insert or update on public.invitations    for each row execute function authz.audit_row_change();
create trigger user_profiles_audit  after insert or update on public.user_profiles  for each row execute function authz.audit_row_change();

-- -----------------------------------------------------------------------------
-- 5. Helpers for the staff tools (private, not callable from the browser)
-- -----------------------------------------------------------------------------

-- No-escalation rule: may the CURRENT user give this role at this place?
-- True only if one of their active assignments has 'assign.<role>' and covers
-- the place. role_permissions decides which roles each role may hand out
-- (e.g. a Branch Manager only Cashier, Waiter, Kitchen Staff), and coverage
-- keeps it inside their own branch/brand/customer.
create function authz.can_assign(p_role_id text, p_customer_id uuid, p_brand_id uuid, p_branch_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select authz.has_permission('assign.' || p_role_id, p_customer_id, p_brand_id, p_branch_id);
$$;

-- Same question about ANOTHER person (the one who sent an invite), asked when
-- the invite is accepted: if the inviter has since lost that right, the
-- invite no longer works. (Two-step login is a property of a live session, so
-- it is not re-checked here.)
create function authz.user_could_assign(p_user_id uuid, p_role_id text,
                                        p_customer_id uuid, p_brand_id uuid, p_branch_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.assignments a
    join public.user_profiles u on u.id = a.user_id
    join public.role_permissions rp
      on rp.role_id = a.role_id and rp.permission_id = 'assign.' || p_role_id
    where a.user_id = p_user_id
      and not u.is_blocked
      and a.starts_at <= now()
      and (a.ends_at is null or a.ends_at > now())
      and (
        (a.scope_level = 'platform' and authz.platform_reaches(a.role_id, p_customer_id))
        or (
          a.customer_id = p_customer_id
          and (a.brand_id  is null or a.brand_id  = p_brand_id)
          and (a.branch_id is null or a.branch_id = p_branch_id)
          and not exists (select 1 from public.customers c
                          where c.id = p_customer_id and c.status = 'suspended')
        )
      )
  );
$$;

-- Is any level of this place archived (closed)?
create function authz.place_is_archived(p_customer_id uuid, p_brand_id uuid, p_branch_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.customers where id = p_customer_id and archived_at is not null)
      or exists (select 1 from public.brands    where id = p_brand_id    and archived_at is not null)
      or exists (select 1 from public.branches  where id = p_branch_id   and archived_at is not null);
$$;

-- The logged-in user's id, or an error if nobody is logged in.
create function authz.require_login()
returns uuid
language plpgsql
stable
set search_path = ''
as $$
declare
  me uuid := auth.uid();
begin
  if me is null then
    raise exception 'You must be logged in' using errcode = 'insufficient_privilege';
  end if;
  return me;
end;
$$;

revoke all on function
  authz.can_assign(text, uuid, uuid, uuid),
  authz.user_could_assign(uuid, text, uuid, uuid, uuid),
  authz.place_is_archived(uuid, uuid, uuid),
  authz.require_login()
  from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 6. Staff tools (called from the app; each one re-checks the caller)
-- -----------------------------------------------------------------------------
-- These run with elevated rights (SECURITY DEFINER) because the app has no
-- direct write access to assignments or invitations. That makes the checks
-- inside them the only gate, so each one starts by checking the caller.
-- Every change they make is written to the audit log by the triggers above.
--
-- Error codes the app can show:
--   42501 not allowed      22023 invalid input      23505 already exists
--   P0002 not found        23514 broken rule (e.g. last Owner)

-- Invite someone by email to a role at a place.
create function public.invite_staff(
  p_email       text,
  p_role_id     text,
  p_customer_id uuid default null,
  p_brand_id    uuid default null,
  p_branch_id   uuid default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  me       uuid := authz.require_login();
  v_email  text := lower(btrim(coalesce(p_email, '')));
  v_level  text;
  v_id     uuid;
begin
  select scope_level into v_level from public.roles where id = p_role_id;
  if v_level is null then
    raise exception 'Unknown role %', p_role_id using errcode = 'invalid_parameter_value';
  end if;
  if v_email !~ '^[^@\s]+@[^@\s]+$' then
    raise exception 'Please enter a valid email address' using errcode = 'invalid_parameter_value';
  end if;
  if not authz.can_assign(p_role_id, p_customer_id, p_brand_id, p_branch_id) then
    raise exception 'You are not allowed to give this role at this place'
      using errcode = 'insufficient_privilege';
  end if;
  if authz.place_is_archived(p_customer_id, p_brand_id, p_branch_id) then
    raise exception 'This place is archived' using errcode = 'invalid_parameter_value';
  end if;
  if exists (
    select 1 from public.invitations i
    where i.email = v_email and i.role_id = p_role_id
      and i.customer_id is not distinct from p_customer_id
      and i.brand_id    is not distinct from p_brand_id
      and i.branch_id   is not distinct from p_branch_id
      and i.accepted_at is null and i.cancelled_at is null and i.expires_at > now()
  ) then
    raise exception 'This person already has a pending invite for this role here'
      using errcode = 'unique_violation';
  end if;
  if exists (
    select 1 from public.assignments a
    join public.user_profiles u on u.id = a.user_id
    where lower(u.email) = v_email and a.role_id = p_role_id
      and a.customer_id is not distinct from p_customer_id
      and a.brand_id    is not distinct from p_brand_id
      and a.branch_id   is not distinct from p_branch_id
      and a.ends_at is null
  ) then
    raise exception 'This person already has this role here' using errcode = 'unique_violation';
  end if;

  insert into public.invitations (email, role_id, scope_level, customer_id, brand_id, branch_id, invited_by)
  values (v_email, p_role_id, v_level, p_customer_id, p_brand_id, p_branch_id, me)
  returning id into v_id;
  return v_id;
end;
$$;

-- Withdraw a pending invite. Allowed for anyone who could send it.
create function public.cancel_invitation(p_invitation_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  me  uuid := authz.require_login();
  inv public.invitations;
begin
  select * into inv from public.invitations where id = p_invitation_id for update;
  if not found or not authz.can_assign(inv.role_id, inv.customer_id, inv.brand_id, inv.branch_id) then
    raise exception 'Invitation not found' using errcode = 'no_data_found';
  end if;
  if inv.accepted_at is not null or inv.cancelled_at is not null then
    raise exception 'This invitation is no longer pending' using errcode = 'invalid_parameter_value';
  end if;
  update public.invitations set cancelled_at = now(), cancelled_by = me where id = inv.id;
end;
$$;

-- Turn the logged-in person's pending invites into assignments. The app calls
-- this right after every login. Matching is by the login's email, which
-- Supabase has confirmed (invite link / email confirmation).
-- An invite is skipped (left pending) if it expired, the place is archived,
-- the customer is suspended, or the person who sent it has since lost the
-- right to give that role. Returns how many invites were accepted.
create function public.accept_my_invitations()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  me       uuid := authz.require_login();
  v_email  text;
  inv      public.invitations;
  v_asg    uuid;
  accepted integer := 0;
begin
  select lower(email) into v_email from public.user_profiles
  where id = me and not is_blocked;
  if v_email is null then
    return 0;
  end if;

  for inv in
    select * from public.invitations i
    where i.email = v_email
      and i.accepted_at is null and i.cancelled_at is null and i.expires_at > now()
    order by i.created_at
    for update
  loop
    continue when authz.place_is_archived(inv.customer_id, inv.brand_id, inv.branch_id);
    continue when exists (select 1 from public.customers c
                          where c.id = inv.customer_id and c.status = 'suspended');
    continue when inv.invited_by is not null
              and not authz.user_could_assign(inv.invited_by, inv.role_id,
                                              inv.customer_id, inv.brand_id, inv.branch_id);

    -- Already holds this exact role here? Just close the invite.
    select a.id into v_asg from public.assignments a
    where a.user_id = me and a.role_id = inv.role_id
      and a.customer_id is not distinct from inv.customer_id
      and a.brand_id    is not distinct from inv.brand_id
      and a.branch_id   is not distinct from inv.branch_id
      and a.ends_at is null;

    if v_asg is null then
      insert into public.assignments (user_id, role_id, scope_level, customer_id, brand_id, branch_id, granted_by)
      values (me, inv.role_id, inv.scope_level, inv.customer_id, inv.brand_id, inv.branch_id, inv.invited_by)
      returning id into v_asg;
    end if;

    update public.invitations
    set accepted_at = now(), accepted_by = me, assignment_id = v_asg
    where id = inv.id;
    accepted := accepted + 1;
    v_asg := null;
  end loop;
  return accepted;
end;
$$;

-- Give a role to someone who is already on your staff (you can see them).
create function public.grant_role(
  p_user_id     uuid,
  p_role_id     text,
  p_customer_id uuid default null,
  p_brand_id    uuid default null,
  p_branch_id   uuid default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  me      uuid := authz.require_login();
  v_level text;
  v_id    uuid;
begin
  select scope_level into v_level from public.roles where id = p_role_id;
  if v_level is null then
    raise exception 'Unknown role %', p_role_id using errcode = 'invalid_parameter_value';
  end if;
  if p_user_id is null or not authz.can_view_user(p_user_id) then
    raise exception 'Person not found' using errcode = 'no_data_found';
  end if;
  if not authz.can_assign(p_role_id, p_customer_id, p_brand_id, p_branch_id) then
    raise exception 'You are not allowed to give this role at this place'
      using errcode = 'insufficient_privilege';
  end if;
  if exists (select 1 from public.user_profiles where id = p_user_id and is_blocked) then
    raise exception 'This person is blocked' using errcode = 'invalid_parameter_value';
  end if;
  if authz.place_is_archived(p_customer_id, p_brand_id, p_branch_id) then
    raise exception 'This place is archived' using errcode = 'invalid_parameter_value';
  end if;

  begin
    insert into public.assignments (user_id, role_id, scope_level, customer_id, brand_id, branch_id, granted_by)
    values (p_user_id, p_role_id, v_level, p_customer_id, p_brand_id, p_branch_id, me)
    returning id into v_id;
  exception when unique_violation then
    raise exception 'This person already has this role here' using errcode = 'unique_violation';
  end;
  return v_id;
end;
$$;

-- End one assignment. Allowed for the person themselves (stepping down) or
-- anyone who could have granted it. The last-Owner rule still applies.
create function public.end_assignment(p_assignment_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  me  uuid := authz.require_login();
  asg public.assignments;
begin
  select * into asg from public.assignments where id = p_assignment_id for update;
  if not found
     or not (asg.user_id = me
             or authz.can_assign(asg.role_id, asg.customer_id, asg.brand_id, asg.branch_id)) then
    raise exception 'Assignment not found' using errcode = 'no_data_found';
  end if;
  if asg.ends_at is not null and asg.ends_at <= now() then
    return;   -- already ended
  end if;
  update public.assignments
  set ends_at = greatest(now(), starts_at)
  where id = asg.id;
end;
$$;

-- End every role this person holds in one customer that the caller may
-- manage. This is how a restaurant "removes" someone; it does not touch the
-- person's jobs at other customers. Returns how many roles were ended.
create function public.remove_person_from_customer(p_user_id uuid, p_customer_id uuid)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  me    uuid := authz.require_login();
  asg   public.assignments;
  ended integer := 0;
begin
  for asg in
    select * from public.assignments a
    where a.user_id = p_user_id and a.customer_id = p_customer_id
      and (a.ends_at is null or a.ends_at > now())
    for update
  loop
    if p_user_id = me or authz.can_assign(asg.role_id, asg.customer_id, asg.brand_id, asg.branch_id) then
      update public.assignments set ends_at = greatest(now(), starts_at) where id = asg.id;
      ended := ended + 1;
    end if;
  end loop;
  return ended;
end;
$$;

-- Block or unblock a login everywhere. Platform Super Admin only, because a
-- person may work for several customers. The last-Owner rule still applies.
create function public.set_user_blocked(p_user_id uuid, p_blocked boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := authz.require_login();
begin
  if not authz.has_permission('user.block', null, null, null) then
    raise exception 'Only Platform staff can block a login' using errcode = 'insufficient_privilege';
  end if;
  if p_user_id = me then
    raise exception 'You cannot block yourself' using errcode = 'invalid_parameter_value';
  end if;
  update public.user_profiles
  set is_blocked = coalesce(p_blocked, false),
      blocked_at = case when coalesce(p_blocked, false) then now() end
  where id = p_user_id;
  if not found then
    raise exception 'Person not found' using errcode = 'no_data_found';
  end if;
end;
$$;

-- Only logged-in users may call the staff tools; logged-out visitors cannot.
revoke all on function
  public.invite_staff(text, text, uuid, uuid, uuid),
  public.cancel_invitation(uuid),
  public.accept_my_invitations(),
  public.grant_role(uuid, text, uuid, uuid, uuid),
  public.end_assignment(uuid),
  public.remove_person_from_customer(uuid, uuid),
  public.set_user_blocked(uuid, boolean)
  from public, anon;
grant execute on function
  public.invite_staff(text, text, uuid, uuid, uuid),
  public.cancel_invitation(uuid),
  public.accept_my_invitations(),
  public.grant_role(uuid, text, uuid, uuid, uuid),
  public.end_assignment(uuid),
  public.remove_person_from_customer(uuid, uuid),
  public.set_user_blocked(uuid, boolean)
  to authenticated;
