
drop policy if exists service_areas_admin_manage on public.service_areas;
create policy service_areas_admin_insert on public.service_areas
for insert to authenticated with check (private.is_platform_admin());
create policy service_areas_admin_update on public.service_areas
for update to authenticated using (private.is_platform_admin()) with check (private.is_platform_admin());
create policy service_areas_admin_delete on public.service_areas
for delete to authenticated using (private.is_platform_admin());

drop policy if exists shop_members_owner_manage on public.shop_members;
create policy shop_members_owner_insert on public.shop_members
for insert to authenticated
with check (private.is_shop_owner(shop_id) or private.is_platform_admin());
create policy shop_members_owner_update on public.shop_members
for update to authenticated
using (private.is_shop_owner(shop_id) or private.is_platform_admin())
with check (private.is_shop_owner(shop_id) or private.is_platform_admin());
create policy shop_members_owner_delete on public.shop_members
for delete to authenticated
using (private.is_shop_owner(shop_id) or private.is_platform_admin());
