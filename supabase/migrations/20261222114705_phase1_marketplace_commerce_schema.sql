
do $$ begin create type public.shop_order_status as enum ('placed','accepted','preparing','ready_for_pickup','picked_up','out_for_delivery','delivered','cancelled','rejected'); exception when duplicate_object then null; end $$;
do $$ begin create type public.marketplace_order_status as enum ('placed','processing','partially_completed','completed','cancelled'); exception when duplicate_object then null; end $$;
do $$ begin create type public.payment_status as enum ('pending','paid','failed','refunded','cod_due'); exception when duplicate_object then null; end $$;
do $$ begin create type public.delivery_assignment_status as enum ('assigned','accepted','at_shop','picked_up','out_for_delivery','delivered','cancelled'); exception when duplicate_object then null; end $$;

create table if not exists public.shop_categories (
 id uuid primary key default gen_random_uuid(),
 name text not null unique,
 slug text not null unique,
 icon text,
 is_active boolean not null default true,
 sort_order integer not null default 0,
 created_at timestamptz not null default now()
);

create table if not exists public.products (
 id uuid primary key default gen_random_uuid(),
 shop_id uuid not null references public.shops(id) on delete cascade,
 category_id uuid references public.shop_categories(id) on delete set null,
 name text not null check(length(trim(name)) between 1 and 180),
 description text not null default '',
 sku text,
 barcode text,
 image_url text,
 unit text not null default 'piece',
 price numeric(12,2) not null check(price >= 0),
 is_available boolean not null default true,
 is_active boolean not null default true,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 unique(shop_id,sku),
 unique(shop_id,barcode)
);

create table if not exists public.inventory (
 product_id uuid primary key references public.products(id) on delete cascade,
 shop_id uuid not null references public.shops(id) on delete cascade,
 quantity numeric(12,3) not null default 0 check(quantity >= 0),
 reserved_quantity numeric(12,3) not null default 0 check(reserved_quantity >= 0 and reserved_quantity <= quantity),
 low_stock_threshold numeric(12,3) not null default 0 check(low_stock_threshold >= 0),
 updated_at timestamptz not null default now()
);

create table if not exists public.inventory_movements (
 id uuid primary key default gen_random_uuid(),
 product_id uuid not null references public.products(id) on delete restrict,
 shop_id uuid not null references public.shops(id) on delete restrict,
 movement_type text not null check(movement_type in ('opening','restock','sale','reservation','release','adjustment','return')),
 quantity_change numeric(12,3) not null,
 quantity_after numeric(12,3) not null check(quantity_after >= 0),
 reference_type text,
 reference_id uuid,
 note text,
 actor_id uuid references auth.users(id) on delete set null,
 created_at timestamptz not null default now()
);

create table if not exists public.customer_addresses (
 id uuid primary key default gen_random_uuid(),
 user_id uuid not null references auth.users(id) on delete cascade,
 label text not null default 'Home',
 recipient_name text not null,
 phone text not null,
 address_line text not null,
 service_area_id uuid references public.service_areas(id) on delete set null,
 city text not null,
 state text not null default 'Maharashtra',
 postal_code text,
 latitude numeric(10,7),
 longitude numeric(10,7),
 is_default boolean not null default false,
 created_at timestamptz not null default now()
);

create table if not exists public.carts (
 id uuid primary key default gen_random_uuid(),
 customer_id uuid not null unique references auth.users(id) on delete cascade,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now()
);

create table if not exists public.cart_items (
 id uuid primary key default gen_random_uuid(),
 cart_id uuid not null references public.carts(id) on delete cascade,
 product_id uuid not null references public.products(id) on delete cascade,
 quantity numeric(12,3) not null check(quantity > 0),
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 unique(cart_id,product_id)
);

create table if not exists public.orders (
 id uuid primary key default gen_random_uuid(),
 order_number text not null unique default ('BPM-' || upper(substr(replace(gen_random_uuid()::text,'-',''),1,12))),
 customer_id uuid not null references auth.users(id) on delete restrict,
 delivery_address jsonb not null check(jsonb_typeof(delivery_address)='object'),
 status public.marketplace_order_status not null default 'placed',
 payment_status public.payment_status not null default 'pending',
 payment_method text not null default 'cod',
 subtotal numeric(12,2) not null default 0 check(subtotal >= 0),
 delivery_fee numeric(12,2) not null default 0 check(delivery_fee >= 0),
 commission_total numeric(12,2) not null default 0 check(commission_total >= 0),
 total numeric(12,2) not null default 0 check(total >= 0),
 customer_note text,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now()
);

create table if not exists public.shop_orders (
 id uuid primary key default gen_random_uuid(),
 order_id uuid not null references public.orders(id) on delete cascade,
 shop_id uuid not null references public.shops(id) on delete restrict,
 status public.shop_order_status not null default 'placed',
 subtotal numeric(12,2) not null default 0 check(subtotal >= 0),
 delivery_fee numeric(12,2) not null default 0 check(delivery_fee >= 0),
 commission_rate numeric(5,2) not null default 0 check(commission_rate between 0 and 100),
 commission_amount numeric(12,2) not null default 0 check(commission_amount >= 0),
 shop_net_amount numeric(12,2) not null default 0 check(shop_net_amount >= 0),
 total numeric(12,2) not null default 0 check(total >= 0),
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 unique(order_id,shop_id)
);

create table if not exists public.order_items (
 id uuid primary key default gen_random_uuid(),
 shop_order_id uuid not null references public.shop_orders(id) on delete cascade,
 product_id uuid references public.products(id) on delete set null,
 product_name text not null,
 sku text,
 unit text not null default 'piece',
 unit_price numeric(12,2) not null check(unit_price >= 0),
 quantity numeric(12,3) not null check(quantity > 0),
 line_total numeric(12,2) not null check(line_total >= 0),
 created_at timestamptz not null default now()
);

create table if not exists public.commission_rules (
 id uuid primary key default gen_random_uuid(),
 shop_id uuid references public.shops(id) on delete cascade,
 commission_percent numeric(5,2) not null check(commission_percent between 0 and 100),
 is_active boolean not null default true,
 created_by uuid references auth.users(id) on delete set null,
 created_at timestamptz not null default now()
);
create unique index if not exists one_active_global_commission_rule
 on public.commission_rules((is_active)) where shop_id is null and is_active;
create unique index if not exists one_active_shop_commission_rule
 on public.commission_rules(shop_id) where shop_id is not null and is_active;

create table if not exists public.payments (
 id uuid primary key default gen_random_uuid(),
 order_id uuid not null references public.orders(id) on delete restrict,
 customer_id uuid not null references auth.users(id) on delete restrict,
 amount numeric(12,2) not null check(amount >= 0),
 method text not null,
 status public.payment_status not null default 'pending',
 provider text,
 provider_reference text,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now()
);

create table if not exists public.shop_ledger_entries (
 id uuid primary key default gen_random_uuid(),
 shop_id uuid not null references public.shops(id) on delete restrict,
 shop_order_id uuid references public.shop_orders(id) on delete set null,
 entry_type text not null check(entry_type in ('sale','commission','refund','settlement','adjustment')),
 amount numeric(12,2) not null,
 description text not null default '',
 created_at timestamptz not null default now()
);

create table if not exists public.shop_settlements (
 id uuid primary key default gen_random_uuid(),
 shop_id uuid not null references public.shops(id) on delete restrict,
 amount numeric(12,2) not null check(amount > 0),
 status text not null default 'pending' check(status in ('pending','processing','paid','held','failed')),
 reference text,
 created_at timestamptz not null default now(),
 paid_at timestamptz
);

create table if not exists public.delivery_assignments (
 id uuid primary key default gen_random_uuid(),
 shop_order_id uuid not null references public.shop_orders(id) on delete cascade,
 delivery_partner_id uuid not null references auth.users(id) on delete restrict,
 assigned_by uuid references auth.users(id) on delete set null,
 pickup_otp_hash text,
 delivery_otp_hash text,
 status public.delivery_assignment_status not null default 'assigned',
 pickup_verified_at timestamptz,
 delivery_verified_at timestamptz,
 assigned_at timestamptz not null default now(),
 updated_at timestamptz not null default now()
);

create table if not exists public.delivery_events (
 id uuid primary key default gen_random_uuid(),
 assignment_id uuid not null references public.delivery_assignments(id) on delete cascade,
 event_type text not null check(event_type in ('assigned','accepted','at_shop','pickup_verified','out_for_delivery','location_update','delivery_verified','failed_attempt','cancelled')),
 latitude numeric(10,7),
 longitude numeric(10,7),
 note text,
 created_by uuid references auth.users(id) on delete set null,
 created_at timestamptz not null default now()
);

create table if not exists public.order_status_events (
 id uuid primary key default gen_random_uuid(),
 order_id uuid references public.orders(id) on delete cascade,
 shop_order_id uuid references public.shop_orders(id) on delete cascade,
 old_status text,
 new_status text not null,
 note text,
 actor_id uuid references auth.users(id) on delete set null,
 created_at timestamptz not null default now(),
 check(order_id is not null or shop_order_id is not null)
);

create table if not exists public.reviews (
 id uuid primary key default gen_random_uuid(),
 shop_order_id uuid not null unique references public.shop_orders(id) on delete cascade,
 shop_id uuid not null references public.shops(id) on delete cascade,
 customer_id uuid not null references auth.users(id) on delete cascade,
 rating smallint not null check(rating between 1 and 5),
 comment text not null default '',
 created_at timestamptz not null default now()
);

create table if not exists public.notifications (
 id uuid primary key default gen_random_uuid(),
 user_id uuid not null references auth.users(id) on delete cascade,
 notification_type text not null,
 title text not null,
 body text not null default '',
 payload jsonb not null default '{}'::jsonb,
 read_at timestamptz,
 created_at timestamptz not null default now()
);

create table if not exists public.audit_logs (
 id bigint generated always as identity primary key,
 actor_id uuid references auth.users(id) on delete set null,
 action text not null,
 entity_type text not null,
 entity_id text,
 details jsonb not null default '{}'::jsonb,
 created_at timestamptz not null default now()
);

create index if not exists products_shop_active_idx on public.products(shop_id,is_active,is_available);
create index if not exists products_category_idx on public.products(category_id);
create index if not exists inventory_shop_idx on public.inventory(shop_id);
create index if not exists inventory_movements_product_created_idx on public.inventory_movements(product_id,created_at desc);
create index if not exists addresses_user_idx on public.customer_addresses(user_id);
create index if not exists cart_items_cart_idx on public.cart_items(cart_id);
create index if not exists orders_customer_created_idx on public.orders(customer_id,created_at desc);
create index if not exists shop_orders_shop_status_created_idx on public.shop_orders(shop_id,status,created_at desc);
create index if not exists shop_orders_parent_idx on public.shop_orders(order_id);
create index if not exists order_items_suborder_idx on public.order_items(shop_order_id);
create index if not exists delivery_assignments_partner_status_idx on public.delivery_assignments(delivery_partner_id,status);
create index if not exists delivery_assignments_suborder_idx on public.delivery_assignments(shop_order_id);
create index if not exists delivery_events_assignment_created_idx on public.delivery_events(assignment_id,created_at);
create index if not exists notifications_user_created_idx on public.notifications(user_id,created_at desc);
create index if not exists ledger_shop_created_idx on public.shop_ledger_entries(shop_id,created_at desc);

create or replace function private.is_order_customer(target_order uuid)
returns boolean language sql stable security definer set search_path=''
as $$
 select exists(select 1 from public.orders o where o.id=target_order and o.customer_id=(select auth.uid()));
$$;

create or replace function private.can_access_shop_order(target_shop_order uuid)
returns boolean language sql stable security definer set search_path=''
as $$
 select exists(
   select 1 from public.shop_orders so
   join public.orders o on o.id=so.order_id
   where so.id=target_shop_order
     and (o.customer_id=(select auth.uid()) or private.is_shop_member(so.shop_id) or private.is_platform_admin())
 );
$$;

create or replace function private.can_access_delivery_assignment(target_assignment uuid)
returns boolean language sql stable security definer set search_path=''
as $$
 select exists(
   select 1 from public.delivery_assignments da
   where da.id=target_assignment
     and (da.delivery_partner_id=(select auth.uid()) or private.is_platform_admin()
       or exists(select 1 from public.shop_orders so join public.orders o on o.id=so.order_id
                 where so.id=da.shop_order_id and o.customer_id=(select auth.uid())))
 );
$$;

-- Enable row-level security on all marketplace commerce tables.
alter table public.shop_categories enable row level security;
alter table public.products enable row level security;
alter table public.inventory enable row level security;
alter table public.inventory_movements enable row level security;
alter table public.customer_addresses enable row level security;
alter table public.carts enable row level security;
alter table public.cart_items enable row level security;
alter table public.orders enable row level security;
alter table public.shop_orders enable row level security;
alter table public.order_items enable row level security;
alter table public.commission_rules enable row level security;
alter table public.payments enable row level security;
alter table public.shop_ledger_entries enable row level security;
alter table public.shop_settlements enable row level security;
alter table public.delivery_assignments enable row level security;
alter table public.delivery_events enable row level security;
alter table public.order_status_events enable row level security;
alter table public.reviews enable row level security;
alter table public.notifications enable row level security;
alter table public.audit_logs enable row level security;

create policy categories_public_read on public.shop_categories for select to anon,authenticated using(is_active or private.is_platform_admin());
create policy categories_admin_manage on public.shop_categories for all to authenticated using(private.is_platform_admin()) with check(private.is_platform_admin());

create policy products_public_read on public.products for select to anon,authenticated
using (
 (is_active and is_available and exists(select 1 from public.shops s where s.id=shop_id and s.status='active'))
 or private.is_shop_member(shop_id) or private.is_platform_admin()
);
create policy products_manage on public.products for all to authenticated
using(private.has_shop_permission(shop_id,'catalog_manage') or private.is_platform_admin())
with check(private.has_shop_permission(shop_id,'catalog_manage') or private.is_platform_admin());

create policy inventory_shop_read on public.inventory for select to authenticated
using(private.is_shop_member(shop_id) or private.is_platform_admin());
create policy inventory_manage on public.inventory for all to authenticated
using(private.has_shop_permission(shop_id,'inventory_manage') or private.is_platform_admin())
with check(private.has_shop_permission(shop_id,'inventory_manage') or private.is_platform_admin());

create policy inventory_movements_shop_read on public.inventory_movements for select to authenticated
using(private.is_shop_member(shop_id) or private.is_platform_admin());

create policy customer_addresses_own on public.customer_addresses for all to authenticated
using(user_id=(select auth.uid())) with check(user_id=(select auth.uid()));

create policy carts_own on public.carts for all to authenticated
using(customer_id=(select auth.uid())) with check(customer_id=(select auth.uid()));
create policy cart_items_own on public.cart_items for all to authenticated
using(exists(select 1 from public.carts c where c.id=cart_id and c.customer_id=(select auth.uid())))
with check(exists(select 1 from public.carts c where c.id=cart_id and c.customer_id=(select auth.uid())));

create policy orders_customer_read on public.orders for select to authenticated
using(customer_id=(select auth.uid()) or private.is_platform_admin());
create policy shop_orders_scoped_read on public.shop_orders for select to authenticated
using(exists(select 1 from public.orders o where o.id=order_id and o.customer_id=(select auth.uid()))
 or private.is_shop_member(shop_id) or private.is_platform_admin());
create policy order_items_scoped_read on public.order_items for select to authenticated
using(private.can_access_shop_order(shop_order_id));

create policy commission_rules_admin_read on public.commission_rules for select to authenticated
using(private.is_platform_admin());
create policy commission_rules_admin_manage on public.commission_rules for all to authenticated
using(private.is_platform_admin()) with check(private.is_platform_admin());

create policy payments_customer_read on public.payments for select to authenticated
using(customer_id=(select auth.uid()) or private.is_platform_admin());

create policy shop_ledger_read on public.shop_ledger_entries for select to authenticated
using(private.is_shop_owner(shop_id) or private.is_platform_admin());
create policy shop_settlements_read on public.shop_settlements for select to authenticated
using(private.is_shop_owner(shop_id) or private.is_platform_admin());

create policy delivery_assignments_scoped_read on public.delivery_assignments for select to authenticated
using(delivery_partner_id=(select auth.uid()) or private.is_platform_admin());
create policy delivery_events_scoped_read on public.delivery_events for select to authenticated
using(private.can_access_delivery_assignment(assignment_id));
create policy delivery_events_partner_insert on public.delivery_events for insert to authenticated
with check(exists(select 1 from public.delivery_assignments da where da.id=assignment_id and da.delivery_partner_id=(select auth.uid())));

create policy order_status_events_scoped_read on public.order_status_events for select to authenticated
using(
 (order_id is not null and exists(select 1 from public.orders o where o.id=order_id and o.customer_id=(select auth.uid())))
 or (shop_order_id is not null and private.can_access_shop_order(shop_order_id))
 or private.is_platform_admin()
);

create policy reviews_public_read on public.reviews for select to anon,authenticated using(true);
create policy reviews_customer_insert on public.reviews for insert to authenticated
with check(customer_id=(select auth.uid()) and exists(
 select 1 from public.shop_orders so join public.orders o on o.id=so.order_id
 where so.id=shop_order_id and so.shop_id=shop_id and o.customer_id=(select auth.uid()) and so.status='delivered'
));
create policy reviews_customer_update on public.reviews for update to authenticated
using(customer_id=(select auth.uid())) with check(customer_id=(select auth.uid()));
create policy notifications_own on public.notifications for select to authenticated using(user_id=(select auth.uid()));
create policy notifications_mark_read on public.notifications for update to authenticated
using(user_id=(select auth.uid())) with check(user_id=(select auth.uid()));
create policy audit_logs_admin_read on public.audit_logs for select to authenticated using(private.is_platform_admin());

-- Explicit grants: sensitive financial, order, stock-ledger and delivery assignment writes remain RPC-only.
grant select on public.shop_categories to anon,authenticated;
grant select,insert,update,delete on public.products to authenticated;
grant select on public.products to anon;
grant select,insert,update,delete on public.inventory to authenticated;
grant select on public.inventory_movements to authenticated;
grant select,insert,update,delete on public.customer_addresses to authenticated;
grant select,insert,update,delete on public.carts,public.cart_items to authenticated;
grant select on public.orders,public.shop_orders,public.order_items to authenticated;
grant select on public.commission_rules to authenticated;
grant select on public.payments to authenticated;
grant select on public.shop_ledger_entries,public.shop_settlements to authenticated;
grant select on public.delivery_assignments to authenticated;
grant select,insert on public.delivery_events to authenticated;
grant select on public.order_status_events to authenticated;
grant select on public.reviews to anon,authenticated;
grant insert,update on public.reviews to authenticated;
grant select,update on public.notifications to authenticated;
grant select on public.audit_logs to authenticated;

grant execute on function private.is_order_customer(uuid) to authenticated;
grant execute on function private.can_access_shop_order(uuid) to authenticated;
grant execute on function private.can_access_delivery_assignment(uuid) to authenticated;
