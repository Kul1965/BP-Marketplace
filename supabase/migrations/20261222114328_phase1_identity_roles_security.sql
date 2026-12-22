
create extension if not exists pgcrypto;
create schema if not exists private;
revoke all on schema private from public, anon;
grant usage on schema private to authenticated, service_role;

do $$ begin
  create type public.app_role as enum ('customer','shop_owner','shop_staff','delivery_partner','platform_admin');
exception when duplicate_object then null; end $$;
do $$ begin
  create type public.shop_status as enum ('pending','active','suspended','rejected');
exception when duplicate_object then null; end $$;

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text not null default '',
  phone text,
  avatar_url text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.user_roles (
  user_id uuid not null references auth.users(id) on delete cascade,
  role public.app_role not null default 'customer',
  created_at timestamptz not null default now(),
  created_by uuid references auth.users(id) on delete set null,
  primary key (user_id, role)
);

create table if not exists public.service_areas (
  id uuid primary key default gen_random_uuid(),
  area_name text not null,
  city text not null,
  state text not null default 'Maharashtra',
  postal_codes text[] not null default '{}',
  coverage_type text not null default 'nearby' check (coverage_type in ('nearby','city')),
  center_lat numeric(10,7),
  center_lng numeric(10,7),
  radius_km numeric(8,2) check (radius_km is null or radius_km > 0),
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  unique (area_name, city, state)
);

create table if not exists public.shops (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references auth.users(id) on delete restrict,
  name text not null check (length(trim(name)) between 2 and 120),
  slug text not null unique,
  description text not null default '',
  phone text,
  logo_url text,
  banner_url text,
  address_line text not null,
  service_area_id uuid references public.service_areas(id) on delete set null,
  city text not null,
  state text not null default 'Maharashtra',
  postal_code text,
  latitude numeric(10,7),
  longitude numeric(10,7),
  status public.shop_status not null default 'pending',
  accepts_orders boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.shop_members (
  id uuid primary key default gen_random_uuid(),
  shop_id uuid not null references public.shops(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  role public.app_role not null default 'shop_staff' check (role = 'shop_staff'),
  permissions jsonb not null default '{}'::jsonb check (jsonb_typeof(permissions) = 'object'),
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  unique (shop_id, user_id)
);

create table if not exists public.delivery_partner_profiles (
  user_id uuid primary key references auth.users(id) on delete cascade,
  vehicle_type text,
  vehicle_number text,
  is_available boolean not null default false,
  is_verified boolean not null default false,
  is_active boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists shops_owner_idx on public.shops(owner_id);
create index if not exists shops_area_status_idx on public.shops(service_area_id,status);
create index if not exists shop_members_user_active_idx on public.shop_members(user_id,is_active);
create index if not exists user_roles_user_idx on public.user_roles(user_id);

create or replace function private.is_platform_admin()
returns boolean language sql stable security definer set search_path=''
as $$
  select exists (
    select 1 from public.user_roles r
    where r.user_id = (select auth.uid()) and r.role = 'platform_admin'
  );
$$;

create or replace function private.is_shop_owner(target_shop uuid)
returns boolean language sql stable security definer set search_path=''
as $$
  select exists (
    select 1 from public.shops s
    where s.id = target_shop and s.owner_id = (select auth.uid())
  );
$$;

create or replace function private.is_shop_member(target_shop uuid)
returns boolean language sql stable security definer set search_path=''
as $$
  select private.is_shop_owner(target_shop)
    or exists (
      select 1 from public.shop_members m
      where m.shop_id = target_shop and m.user_id = (select auth.uid()) and m.is_active
    );
$$;

create or replace function private.has_shop_permission(target_shop uuid, permission_key text)
returns boolean language sql stable security definer set search_path=''
as $$
  select private.is_platform_admin()
    or private.is_shop_owner(target_shop)
    or exists (
      select 1 from public.shop_members m
      where m.shop_id = target_shop
        and m.user_id = (select auth.uid())
        and m.is_active
        and coalesce((m.permissions ->> permission_key)::boolean, false)
    );
$$;

create or replace function public.handle_new_marketplace_user()
returns trigger language plpgsql security definer set search_path=''
as $$
begin
  insert into public.profiles(id, full_name, phone)
  values (new.id, coalesce(new.raw_user_meta_data ->> 'full_name',''), new.phone)
  on conflict (id) do nothing;

  insert into public.user_roles(user_id, role)
  values (new.id, 'customer')
  on conflict (user_id, role) do nothing;
  return new;
end;
$$;

drop trigger if exists on_marketplace_user_created on auth.users;
create trigger on_marketplace_user_created
after insert on auth.users
for each row execute function public.handle_new_marketplace_user();

create or replace function public.protect_marketplace_shop_fields()
returns trigger language plpgsql security definer set search_path=''
as $$
begin
  if not private.is_platform_admin() then
    if tg_op = 'INSERT' then
      new.status := 'pending';
    else
      if new.owner_id is distinct from old.owner_id then
        raise exception 'Only platform admin can change shop ownership';
      end if;
      if new.status is distinct from old.status then
        raise exception 'Only platform admin can change shop approval status';
      end if;
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists protect_marketplace_shop_fields on public.shops;
create trigger protect_marketplace_shop_fields
before insert or update on public.shops
for each row execute function public.protect_marketplace_shop_fields();

create or replace function public.add_marketplace_shop_owner()
returns trigger language plpgsql security definer set search_path=''
as $$
begin
  insert into public.user_roles(user_id,role)
  values (new.owner_id,'shop_owner')
  on conflict (user_id,role) do nothing;
  return new;
end;
$$;

drop trigger if exists on_marketplace_shop_created on public.shops;
create trigger on_marketplace_shop_created
after insert on public.shops
for each row execute function public.add_marketplace_shop_owner();

create or replace function public.admin_set_marketplace_role(target_user uuid, target_role public.app_role, enabled boolean)
returns void language plpgsql security definer set search_path=''
as $$
begin
  if not private.is_platform_admin() then
    raise exception 'Platform admin access required';
  end if;
  if target_role = 'customer' then
    raise exception 'Customer role is assigned automatically at signup';
  end if;
  if enabled then
    insert into public.user_roles(user_id,role,created_by)
    values (target_user,target_role,(select auth.uid()))
    on conflict (user_id,role) do nothing;
  else
    if target_role = 'platform_admin'
       and (select count(*) from public.user_roles where role='platform_admin') <= 1 then
      raise exception 'Cannot remove the last platform administrator';
    end if;
    delete from public.user_roles where user_id=target_user and role=target_role;
  end if;
end;
$$;

create or replace function public.admin_set_marketplace_shop_status(target_shop uuid, new_status public.shop_status)
returns void language plpgsql security definer set search_path=''
as $$
begin
  if not private.is_platform_admin() then
    raise exception 'Platform admin access required';
  end if;
  update public.shops set status=new_status, updated_at=now() where id=target_shop;
  if not found then raise exception 'Shop not found'; end if;
end;
$$;

alter table public.profiles enable row level security;
alter table public.user_roles enable row level security;
alter table public.service_areas enable row level security;
alter table public.shops enable row level security;
alter table public.shop_members enable row level security;
alter table public.delivery_partner_profiles enable row level security;

drop policy if exists profiles_read_own_or_admin on public.profiles;
create policy profiles_read_own_or_admin on public.profiles
for select to authenticated
using (id=(select auth.uid()) or private.is_platform_admin());

drop policy if exists profiles_update_own on public.profiles;
create policy profiles_update_own on public.profiles
for update to authenticated
using (id=(select auth.uid()) or private.is_platform_admin())
with check (id=(select auth.uid()) or private.is_platform_admin());

drop policy if exists roles_read_own_or_admin on public.user_roles;
create policy roles_read_own_or_admin on public.user_roles
for select to authenticated
using (user_id=(select auth.uid()) or private.is_platform_admin());

drop policy if exists service_areas_public_read on public.service_areas;
create policy service_areas_public_read on public.service_areas
for select to anon,authenticated
using (is_active or private.is_platform_admin());

drop policy if exists service_areas_admin_manage on public.service_areas;
create policy service_areas_admin_manage on public.service_areas
for all to authenticated
using (private.is_platform_admin())
with check (private.is_platform_admin());

drop policy if exists shops_public_or_member_read on public.shops;
create policy shops_public_or_member_read on public.shops
for select to anon,authenticated
using (status='active' or owner_id=(select auth.uid()) or private.is_shop_member(id) or private.is_platform_admin());

drop policy if exists shops_owner_create on public.shops;
create policy shops_owner_create on public.shops
for insert to authenticated
with check (owner_id=(select auth.uid()));

drop policy if exists shops_owner_update on public.shops;
create policy shops_owner_update on public.shops
for update to authenticated
using (owner_id=(select auth.uid()) or private.is_platform_admin())
with check (owner_id=(select auth.uid()) or private.is_platform_admin());

drop policy if exists shop_members_read on public.shop_members;
create policy shop_members_read on public.shop_members
for select to authenticated
using (user_id=(select auth.uid()) or private.is_shop_owner(shop_id) or private.is_platform_admin());

drop policy if exists shop_members_owner_manage on public.shop_members;
create policy shop_members_owner_manage on public.shop_members
for all to authenticated
using (private.is_shop_owner(shop_id) or private.is_platform_admin())
with check (private.is_shop_owner(shop_id) or private.is_platform_admin());

drop policy if exists delivery_profile_read on public.delivery_partner_profiles;
create policy delivery_profile_read on public.delivery_partner_profiles
for select to authenticated
using (user_id=(select auth.uid()) or private.is_platform_admin());

drop policy if exists delivery_profile_insert_own on public.delivery_partner_profiles;
create policy delivery_profile_insert_own on public.delivery_partner_profiles
for insert to authenticated
with check (user_id=(select auth.uid()) and is_verified=false and is_active=false);

drop policy if exists delivery_profile_update_own on public.delivery_partner_profiles;
create policy delivery_profile_update_own on public.delivery_partner_profiles
for update to authenticated
using (user_id=(select auth.uid()))
with check (user_id=(select auth.uid()));

grant select,update on public.profiles to authenticated;
grant select on public.user_roles to authenticated;
grant select on public.service_areas to anon,authenticated;
grant insert,select,update on public.service_areas to authenticated;
grant select,insert,update on public.shops to authenticated;
grant select on public.shops to anon;
grant select,insert,update,delete on public.shop_members to authenticated;
grant select,insert on public.delivery_partner_profiles to authenticated;
grant update(vehicle_type,vehicle_number,is_available) on public.delivery_partner_profiles to authenticated;

revoke all on function public.handle_new_marketplace_user() from public,anon,authenticated;
revoke all on function public.protect_marketplace_shop_fields() from public,anon,authenticated;
revoke all on function public.add_marketplace_shop_owner() from public,anon,authenticated;
revoke all on function public.admin_set_marketplace_role(uuid,public.app_role,boolean) from public,anon;
revoke all on function public.admin_set_marketplace_shop_status(uuid,public.shop_status) from public,anon;
grant execute on function public.admin_set_marketplace_role(uuid,public.app_role,boolean) to authenticated;
grant execute on function public.admin_set_marketplace_shop_status(uuid,public.shop_status) to authenticated;
grant execute on function private.is_platform_admin() to authenticated;
grant execute on function private.is_shop_owner(uuid) to authenticated;
grant execute on function private.is_shop_member(uuid) to authenticated;
grant execute on function private.has_shop_permission(uuid,text) to authenticated;

-- One-time bootstrap: the project currently has exactly one existing auth account.
-- Promote it only if no platform administrator exists yet.
do $$
begin
  if (select count(*) from auth.users) = 1
     and not exists (select 1 from public.user_roles where role='platform_admin') then
    insert into public.user_roles(user_id,role)
    select id,'platform_admin'::public.app_role from auth.users;
  end if;
end;
$$;
