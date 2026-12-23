-- Customer-owned Marketplace account mapping and private order history.
create table if not exists public.marketplace_customer_accounts (
  user_id uuid primary key references auth.users(id) on delete cascade,
  full_name text not null,
  username text not null unique,
  phone text not null unique,
  created_by uuid references auth.users(id),
  created_at timestamptz not null default now(),
  is_active boolean not null default true
);
alter table public.marketplace_customer_accounts enable row level security;
revoke all on public.marketplace_customer_accounts from anon, authenticated;
grant all on public.marketplace_customer_accounts to service_role;

create or replace function public.marketplace_customer_my_orders()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare v_phone text; v_active boolean;
begin
  select phone,is_active into v_phone,v_active
  from public.marketplace_customer_accounts where user_id=auth.uid();
  if v_phone is null or not coalesce(v_active,false) then
    raise exception 'Customer account is not active';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'order_code',o.order_code,'shop_name',b.name,'status',o.status,
      'delivery_status',o.delivery_status,'subtotal',o.subtotal,
      'payment_method',o.payment_method,'created_at',o.created_at,
      'delivery_staff',o.assigned_delivery_staff_name,
      'items',coalesce((select jsonb_agg(jsonb_build_object('name',i.product_name,'quantity',i.quantity,'line_total',i.line_total) order by i.id) from public.marketplace_order_items i where i.order_id=o.id),'[]'::jsonb)
    ) order by o.created_at desc)
    from public.marketplace_orders o join public.businesses b on b.id=o.business_id
    where regexp_replace(o.customer_phone,'[^0-9+]','','g')=v_phone
  ),'[]'::jsonb);
end;
$$;
revoke all on function public.marketplace_customer_my_orders() from public, anon;
grant execute on function public.marketplace_customer_my_orders() to authenticated;
