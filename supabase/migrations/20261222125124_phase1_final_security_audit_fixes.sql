
-- BP Marketplace Phase 1 final security audit fixes.
-- Keep legacy RPC definitions for migration history, but remove all direct execution.
revoke execute on all functions in schema private from public, anon, authenticated;
revoke usage on schema private from public, anon;
grant usage on schema private to authenticated;

-- Re-grant only the current Phase 1 helper/RPC functions.
grant execute on function private.is_platform_admin() to authenticated;
grant execute on function private.is_shop_owner(uuid) to authenticated;
grant execute on function private.is_shop_member(uuid) to authenticated;
grant execute on function private.has_shop_permission(uuid,text) to authenticated;
grant execute on function private.is_order_customer(uuid) to authenticated;
grant execute on function private.can_access_shop_order(uuid) to authenticated;
grant execute on function private.can_access_delivery_assignment(uuid) to authenticated;
grant execute on function private.adjust_marketplace_inventory(uuid,numeric,text,text) to authenticated;
grant execute on function private.admin_set_marketplace_role(uuid,public.app_role,boolean) to authenticated;
grant execute on function private.admin_set_marketplace_shop_status(uuid,public.shop_status) to authenticated;
grant execute on function private.admin_set_delivery_partner_verified(uuid,boolean,boolean) to authenticated;

-- Anonymous users must not need private-schema helper execution for public catalog reads.
drop policy if exists categories_public_read on public.shop_categories;
create policy categories_anon_read on public.shop_categories
for select to anon using(is_active);
create policy categories_authenticated_read on public.shop_categories
for select to authenticated using(is_active or private.is_platform_admin());

drop policy if exists service_areas_public_read on public.service_areas;
create policy service_areas_anon_read on public.service_areas
for select to anon using(is_active);
create policy service_areas_authenticated_read on public.service_areas
for select to authenticated using(is_active or private.is_platform_admin());

drop policy if exists shops_public_or_member_read on public.shops;
create policy shops_anon_read on public.shops
for select to anon using(status='active');
create policy shops_authenticated_read on public.shops
for select to authenticated
using(status='active' or owner_id=(select auth.uid()) or private.is_shop_member(id) or private.is_platform_admin());

drop policy if exists products_public_read on public.products;
create policy products_anon_read on public.products
for select to anon
using(is_active and is_available and exists(
  select 1 from public.shops s where s.id=products.shop_id and s.status='active'
));
create policy products_authenticated_read on public.products
for select to authenticated
using(
  (is_active and is_available and exists(
    select 1 from public.shops s where s.id=products.shop_id and s.status='active'
  ))
  or private.is_shop_member(shop_id) or private.is_platform_admin()
);

-- Customers, shop owners/staff, assigned delivery partners and admins can track
-- only delivery assignments connected to their own order/shop/assignment.
drop policy if exists delivery_assignments_scoped_read on public.delivery_assignments;
create policy delivery_assignments_scoped_read on public.delivery_assignments
for select to authenticated
using(private.can_access_delivery_assignment(id));

-- A new delivery applicant must not be able to self-mark as available.
drop policy if exists delivery_profile_insert_own on public.delivery_partner_profiles;
create policy delivery_profile_insert_own on public.delivery_partner_profiles
for insert to authenticated
with check(
  user_id=(select auth.uid())
  and is_verified=false
  and is_active=false
  and is_available=false
);

-- Allow users to maintain only their vehicle details directly.
revoke update on public.delivery_partner_profiles from authenticated;
grant update(vehicle_type,vehicle_number) on public.delivery_partner_profiles to authenticated;

-- Availability is controlled through an RPC that requires admin verification/activation.
create or replace function private.set_marketplace_delivery_availability(available boolean)
returns void language plpgsql security definer set search_path=''
as $$
begin
  if (select auth.uid()) is null then raise exception 'Sign in required'; end if;
  update public.delivery_partner_profiles
  set is_available=available,updated_at=now()
  where user_id=(select auth.uid())
    and is_verified=true
    and is_active=true;
  if not found then
    raise exception 'Delivery partner is not verified and active';
  end if;
end;
$$;

create or replace function public.set_marketplace_delivery_availability(available boolean)
returns void language sql security invoker set search_path=''
as $$
  select private.set_marketplace_delivery_availability(available);
$$;

revoke all on function private.set_marketplace_delivery_availability(boolean) from public,anon,authenticated;
grant execute on function private.set_marketplace_delivery_availability(boolean) to authenticated;
revoke all on function public.set_marketplace_delivery_availability(boolean) from public,anon;
grant execute on function public.set_marketplace_delivery_availability(boolean) to authenticated;

-- The legacy enum contains super_admin from an earlier schema. Do not allow new
-- assignments of that obsolete role; platform_admin is the only platform role.
create or replace function private.admin_set_marketplace_role(
  target_user uuid, target_role public.app_role, enabled boolean
) returns void language plpgsql security definer set search_path=''
as $$
begin
  if not private.is_platform_admin() then raise exception 'Platform admin access required'; end if;
  if target_role not in (
    'shop_owner'::public.app_role,
    'shop_staff'::public.app_role,
    'delivery_partner'::public.app_role,
    'platform_admin'::public.app_role
  ) then
    raise exception 'This role cannot be assigned through Marketplace admin';
  end if;
  if not exists(select 1 from auth.users where id=target_user) then
    raise exception 'User not found';
  end if;
  if enabled then
    insert into public.user_roles(user_id,role,created_by)
    values(target_user,target_role,(select auth.uid()))
    on conflict(user_id,role) do nothing;
  else
    if target_role='platform_admin'::public.app_role
       and (select count(*) from public.user_roles where role='platform_admin') <= 1 then
      raise exception 'Cannot remove the last platform administrator';
    end if;
    delete from public.user_roles where user_id=target_user and role=target_role;
  end if;
end;
$$;

-- Re-assert intended access after replacing the security-definer function.
revoke all on function private.admin_set_marketplace_role(uuid,public.app_role,boolean) from public,anon,authenticated;
grant execute on function private.admin_set_marketplace_role(uuid,public.app_role,boolean) to authenticated;
