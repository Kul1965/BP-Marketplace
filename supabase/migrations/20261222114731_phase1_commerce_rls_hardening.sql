
-- Avoid overlapping SELECT policies while keeping all access scoped by role.
drop policy if exists categories_admin_manage on public.shop_categories;
create policy categories_admin_insert on public.shop_categories for insert to authenticated with check(private.is_platform_admin());
create policy categories_admin_update on public.shop_categories for update to authenticated using(private.is_platform_admin()) with check(private.is_platform_admin());
create policy categories_admin_delete on public.shop_categories for delete to authenticated using(private.is_platform_admin());
grant insert,update,delete on public.shop_categories to authenticated;

drop policy if exists products_manage on public.products;
create policy products_insert_manage on public.products for insert to authenticated
with check(private.has_shop_permission(shop_id,'catalog_manage') or private.is_platform_admin());
create policy products_update_manage on public.products for update to authenticated
using(private.has_shop_permission(shop_id,'catalog_manage') or private.is_platform_admin())
with check(private.has_shop_permission(shop_id,'catalog_manage') or private.is_platform_admin());
create policy products_delete_manage on public.products for delete to authenticated
using(private.has_shop_permission(shop_id,'catalog_manage') or private.is_platform_admin());

drop policy if exists inventory_manage on public.inventory;
revoke insert,update,delete on public.inventory from anon,authenticated;

drop policy if exists commission_rules_admin_manage on public.commission_rules;
create policy commission_rules_admin_insert on public.commission_rules for insert to authenticated with check(private.is_platform_admin());
create policy commission_rules_admin_update on public.commission_rules for update to authenticated using(private.is_platform_admin()) with check(private.is_platform_admin());
create policy commission_rules_admin_delete on public.commission_rules for delete to authenticated using(private.is_platform_admin());
grant insert,update,delete on public.commission_rules to authenticated;

create or replace function private.can_access_delivery_assignment(target_assignment uuid)
returns boolean language sql stable security definer set search_path=''
as $$
 select exists(
   select 1 from public.delivery_assignments da
   join public.shop_orders so on so.id=da.shop_order_id
   join public.orders o on o.id=so.order_id
   where da.id=target_assignment
     and (da.delivery_partner_id=(select auth.uid())
       or o.customer_id=(select auth.uid())
       or private.is_shop_member(so.shop_id)
       or private.is_platform_admin())
 );
$$;

drop policy if exists delivery_events_partner_insert on public.delivery_events;
create policy delivery_events_partner_insert on public.delivery_events for insert to authenticated
with check (
  event_type in ('accepted','at_shop','out_for_delivery','location_update','failed_attempt')
  and exists(select 1 from public.delivery_assignments da
             where da.id=assignment_id and da.delivery_partner_id=(select auth.uid()))
);

drop policy if exists reviews_customer_insert on public.reviews;
create policy reviews_customer_insert on public.reviews for insert to authenticated
with check (
 customer_id=(select auth.uid())
 and exists(select 1 from public.shop_orders so join public.orders o on o.id=so.order_id
            where so.id=shop_order_id and so.shop_id=reviews.shop_id
              and o.customer_id=(select auth.uid()) and so.status='delivered')
);
drop policy if exists reviews_customer_update on public.reviews;
create policy reviews_customer_update on public.reviews for update to authenticated
using(customer_id=(select auth.uid()))
with check (
 customer_id=(select auth.uid())
 and exists(select 1 from public.shop_orders so join public.orders o on o.id=so.order_id
            where so.id=shop_order_id and so.shop_id=reviews.shop_id
              and o.customer_id=(select auth.uid()) and so.status='delivered')
);

-- Public reviews expose only non-identifying columns; customer_id stays private.
revoke select on public.reviews from anon,authenticated;
grant select(id,shop_id,rating,comment,created_at) on public.reviews to anon,authenticated;
