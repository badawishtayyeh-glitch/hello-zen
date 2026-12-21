-- =============================================================================
-- Phase 2: product photos (docs/phase-2/menus-and-prices-spec.md)
--
-- A private storage "bucket" (folder area) for product photos.
--   * Every photo lives at  <customer id>/<brand id>/<file name>
--   * People who can see a brand's menu can see its photos.
--   * People who can change the brand's catalogue can add, replace or
--     remove photos (so a suspended customer cannot: read-only).
--   * Only JPEG, PNG or WebP pictures, at most 5 MB each.
--   * products.photo_path must point inside the product's own brand folder.
-- The bucket is private: the app shows photos through short-lived links.
-- =============================================================================

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('product-photos', 'product-photos', false, 5242880,
        array['image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do nothing;

-- Reads "<customer>/<brand>/<file>" safely. Anything else (wrong shape,
-- not real ids, a deeper folder) gives NULLs, so every rule below says no.
create function authz.photo_place(p_name text, out customer_id uuid, out brand_id uuid)
language plpgsql
immutable
set search_path = ''
as $$
declare
  parts text[] := string_to_array(p_name, '/');
begin
  if cardinality(parts) <> 3 or coalesce(parts[3], '') = ''
     or parts[1] !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
     or parts[2] !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    return;
  end if;
  customer_id := parts[1]::uuid;
  brand_id := parts[2]::uuid;
end;
$$;
revoke all on function authz.photo_place(text) from public, anon;
grant execute on function authz.photo_place(text) to authenticated;

create function authz.can_see_photo(p_name text)
returns boolean
language sql
stable
set search_path = ''
as $$
  select coalesce((select authz.can_view_menu(p.customer_id, p.brand_id)
                   from authz.photo_place(p_name) p
                   where p.customer_id is not null), false);
$$;

create function authz.can_change_photo(p_name text)
returns boolean
language sql
stable
set search_path = ''
as $$
  select coalesce((select authz.has_permission('catalogue.manage', p.customer_id, p.brand_id, null)
                   from authz.photo_place(p_name) p
                   where p.customer_id is not null), false);
$$;
revoke all on function authz.can_see_photo(text), authz.can_change_photo(text) from public, anon;
grant execute on function authz.can_see_photo(text), authz.can_change_photo(text) to authenticated;

create policy product_photos_select on storage.objects
  for select to authenticated
  using (bucket_id = 'product-photos' and authz.can_see_photo(name));
create policy product_photos_insert on storage.objects
  for insert to authenticated
  with check (bucket_id = 'product-photos' and authz.can_change_photo(name));
create policy product_photos_update on storage.objects
  for update to authenticated
  using (bucket_id = 'product-photos' and authz.can_change_photo(name))
  with check (bucket_id = 'product-photos' and authz.can_change_photo(name));
create policy product_photos_delete on storage.objects
  for delete to authenticated
  using (bucket_id = 'product-photos' and authz.can_change_photo(name));

-- A product may only point at a photo in its own brand's folder.
alter table public.products
  add constraint products_photo_in_own_folder check (
    photo_path is null
    or starts_with(photo_path, customer_id::text || '/' || brand_id::text || '/')
  );
