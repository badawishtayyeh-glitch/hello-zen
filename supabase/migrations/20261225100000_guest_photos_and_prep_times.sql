-- =============================================================================
-- Migration: dish photos and preparation times for guests (Phase 4, step 5)
-- =============================================================================
-- The guest pages need two more things from the database.
--
-- 1. Photos. The photo bucket stays private. A guest's page may ask for
--    one-hour links, only for photos of dishes on a menu that is published at
--    a branch now, and only for photos it can already name: guest_menu gives
--    their names. Nobody without a login can list the photos.
--
-- 2. Preparation times, from real orders and never from a promise: how long
--    a dish usually took at this branch in the last 14 days, from the moment
--    it was sent until it was ready. Dishes with fewer than 20 such orders
--    have no time.
--
-- Spec: docs/phase-4/ordering-and-kitchen-spec.md
-- =============================================================================

-- Is this the photo of a dish on a menu that some branch shows now?
create function authz.photo_is_on_a_menu(p_name text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from authz.photo_place(p_name) p
    join public.branch_menus bm on bm.customer_id = p.customer_id and bm.brand_id = p.brand_id
    join public.menus m on m.id = bm.menu_id and m.archived_at is null
    join public.menu_versions v on v.id = bm.menu_version_id
    where jsonb_path_exists(v.content, '$.sections[*].items[*] ? (@.photo_path == $name)',
                            jsonb_build_object('name', p_name)));
$$;
revoke all on function authz.photo_is_on_a_menu(text) from public;
grant execute on function authz.photo_is_on_a_menu(text) to anon, authenticated;

-- Supabase Storage says which operation is running. Only "make links" passes;
-- listing, reading directly or changing photos does not.
-- (https://supabase.com/docs/guides/storage/schema/helper-functions)
create policy product_photos_guest_links on storage.objects
  for select to anon, authenticated
  using (bucket_id = 'product-photos'
         and storage.allow_only_operation('object.sign_many')
         and authz.photo_is_on_a_menu(name));

-- When an item became ready.
create index order_events_ready_idx on public.order_events (branch_id, created_at)
  where event = 'item_moved' and details ->> 'to' = 'ready';

-- { "<product>": minutes }, rounded up to 5 minutes. The page asks once.
create function public.guest_prep_times(p_key text)
returns jsonb
language plpgsql
security definer
set search_path = ''
set jit = off
as $$
declare
  x  record;
begin
  select * into x from authz.open_guest(p_key, false);
  return (
    select coalesce(jsonb_object_agg(d.product_id, d.minutes), '{}')
    from (
      select i.product_id,
             greatest(5, ceil(percentile_cont(0.5) within group (order by extract(epoch from r.ready_at - i.created_at)) / 300) * 5)::int as minutes
      from (
        select e.order_item_id, max(e.created_at) as ready_at   -- the last time, if it was undone
        from public.order_events e
        where e.branch_id = (x.b).id and e.event = 'item_moved' and e.details ->> 'to' = 'ready'
          and e.created_at > now() - interval '14 days'
        group by e.order_item_id
      ) r
      join public.order_items i on i.id = r.order_item_id and i.status in ('ready', 'served')
      join public.orders o on o.id = i.order_id and o.source <> 'pager'   -- those wait for payment first
      group by i.product_id
      having count(*) >= 20
    ) d);
end;
$$;
revoke all on function public.guest_prep_times(text) from public;
grant execute on function public.guest_prep_times(text) to anon, authenticated;
