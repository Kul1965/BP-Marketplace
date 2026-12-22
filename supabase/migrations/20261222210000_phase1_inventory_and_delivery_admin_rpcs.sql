
create or replace function public.initialize_marketplace_inventory()
returns trigger language plpgsql security definer set search_path=''
as $$
begin
  insert into public.inventory(product_id,shop_id,quantity,reserved_quantity)
  values(new.id,new.shop_id,0,0)
  on conflict(product_id) do nothing;
  return new;
end;
$$;

drop trigger if exists initialize_marketplace_inventory on public.products;
create trigger initialize_marketplace_inventory
after insert on public.products
for each row execute function public.initialize_marketplace_inventory();

alter table public.inventory_movements
  add column if not exists reserved_after numeric(12,3) not null default 0;

create or replace function private.adjust_marketplace_inventory(
  target_product uuid,
  quantity_delta numeric,
  movement_kind text,
  movement_note text default null
) returns jsonb
language plpgsql security definer set search_path=''
as $$
declare
  v_shop uuid;
  v_inventory public.inventory%rowtype;
  v_new_quantity numeric(12,3);
begin
  if (select auth.uid()) is null then raise exception 'Sign in required'; end if;
  if quantity_delta is null or quantity_delta=0 then raise exception 'Quantity change cannot be zero'; end if;
  if movement_kind not in ('opening','restock','adjustment','return') then
    raise exception 'Invalid stock movement type';
  end if;
  if movement_kind in ('opening','restock','return') and quantity_delta < 0 then
    raise exception 'This movement type must add stock';
  end if;

  select p.shop_id into v_shop from public.products p where p.id=target_product and p.is_active;
  if not found then raise exception 'Product not found or inactive'; end if;
  if not private.has_shop_permission(v_shop,'inventory_manage') then
    raise exception 'Inventory permission required';
  end if;

  select * into v_inventory from public.inventory where product_id=target_product for update;
  if not found then raise exception 'Inventory record not found'; end if;
  v_new_quantity := v_inventory.quantity + quantity_delta;
  if v_new_quantity < v_inventory.reserved_quantity then
    raise exception 'Stock cannot be reduced below reserved quantity';
  end if;

  update public.inventory
  set quantity=v_new_quantity,updated_at=now()
  where product_id=target_product;

  insert into public.inventory_movements(
    product_id,shop_id,movement_type,quantity_change,quantity_after,reserved_after,note,actor_id
  ) values(
    target_product,v_shop,movement_kind,quantity_delta,v_new_quantity,
    v_inventory.reserved_quantity,movement_note,(select auth.uid())
  );

  return jsonb_build_object(
    'product_id',target_product,
    'quantity',v_new_quantity,
    'reserved_quantity',v_inventory.reserved_quantity,
    'available_quantity',v_new_quantity-v_inventory.reserved_quantity
  );
end;
$$;

create or replace function public.adjust_marketplace_inventory(
  target_product uuid,
  quantity_delta numeric,
  movement_kind text,
  movement_note text default null
) returns jsonb language sql security invoker set search_path=''
as $$
  select private.adjust_marketplace_inventory(target_product,quantity_delta,movement_kind,movement_note);
$$;

create or replace function private.admin_set_delivery_partner_verified(target_user uuid, verified boolean, active boolean)
returns void language plpgsql security definer set search_path=''
as $$
begin
  if not private.is_platform_admin() then raise exception 'Platform admin access required'; end if;
  update public.delivery_partner_profiles
  set is_verified=verified,
      is_active=(verified and active),
      is_available=case when not (verified and active) then false else is_available end,
      updated_at=now()
  where user_id=target_user;
  if not found then raise exception 'Delivery partner profile not found'; end if;
end;
$$;

create or replace function public.admin_set_delivery_partner_verified(target_user uuid, verified boolean, active boolean default true)
returns void language sql security invoker set search_path=''
as $$
  select private.admin_set_delivery_partner_verified(target_user,verified,active);
$$;

revoke all on function public.initialize_marketplace_inventory() from public,anon,authenticated;
revoke all on function private.adjust_marketplace_inventory(uuid,numeric,text,text) from public,anon;
revoke all on function public.adjust_marketplace_inventory(uuid,numeric,text,text) from public,anon;
revoke all on function private.admin_set_delivery_partner_verified(uuid,boolean,boolean) from public,anon;
revoke all on function public.admin_set_delivery_partner_verified(uuid,boolean,boolean) from public,anon;
grant execute on function private.adjust_marketplace_inventory(uuid,numeric,text,text) to authenticated;
grant execute on function public.adjust_marketplace_inventory(uuid,numeric,text,text) to authenticated;
grant execute on function private.admin_set_delivery_partner_verified(uuid,boolean,boolean) to authenticated;
grant execute on function public.admin_set_delivery_partner_verified(uuid,boolean,boolean) to authenticated;
