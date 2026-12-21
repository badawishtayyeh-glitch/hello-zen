-- =============================================================================
-- Migration: access for the invite email sender (Phase 1, step 4)
-- =============================================================================
-- The invite-staff Edge Function uses the project's secret key (database role
-- "service_role") for two small jobs:
--   * check whether an email already has a Hello-Zen login, and
--   * record when the invite email was sent (invitations.email_sent_at).
-- Because "automatic API access" is OFF in this project, service_role gets
-- nothing by default, so we grant exactly these columns and nothing more.
-- The browser roles (anon, authenticated) are not changed.
-- =============================================================================

grant select (id, email) on public.user_profiles to service_role;
grant select (id, email_sent_at) on public.invitations to service_role;
grant update (email_sent_at) on public.invitations to service_role;
