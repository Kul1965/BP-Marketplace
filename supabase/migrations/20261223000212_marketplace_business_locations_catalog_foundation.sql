create table if not exists public.marketplace_business_settings (
  business_id uuid primary key references public.businesses(id) on delete cascade,
  address text not null default '',
  latitude numeric(10,7),
  longitude numeric(10,7),
  is_listed boolean not null default false,
  pickup_enabled boolean not null default true,
  delivery_radius_km numeric(6,2) not null default 15 check (delivery_radius_km between 1 and 100),
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now(),
  check (latitude is null or latitude between -90 and 90),
  check (longitude is null or longitude between -180 and 180)
);

create table if not exists public.marketplace_catalog (
  business_id uuid not null references public.businesses(id) on delete cascade,
  product_id text not null,
  product_name text not null,
  sku text,
  category text not null default 'General',
  price numeric(12,2) not null default 0 check (price >= 0),
  stock_on_hand numeric(12,3) not null default 0 check (stock_on_hand >= 0),
  is_available boolean not null default false,
  synced_at timestamptz not null default now(),
  primary key (business_id, product_id)
);

create index if not exists marketplace_catalog_available_idx
  on public.marketplace_catalog (business_id, is_available, product_name);
create index if not exists marketplace_settings_public_location_idx
  on public.marketplace_business_settings (is_listed, latitude, longitude);

alter table public.marketplace_business_settings enable row level security;
alter table public.marketplace_catalog enable row level security;

drop policy if exists marketplace_settings_read on public.marketplace_business_settings;
create policy marketplace_settings_read on public.marketplace_business_settings for select to anon, authenticated
using (
  (is_listed and latitude is not null and longitude is not null)
  or public.is_platform_admin()
  or exists (
    select 1 from public.business_memberships m
    where m.business_id = marketplace_business_settings.business_id
      and m.user_id = (select auth.uid()) and m.role in ('owner','admin')
  )
);

drop policy if exists marketplace_settings_insert on public.marketplace_business_settings;
create policy marketplace_settings_insert on public.marketplace_business_settings for insert to authenticated
with check (
  public.is_platform_admin()
  or exists (
    select 1 from public.business_memberships m
    where m.business_id = marketplace_business_settings.business_id
      and m.user_id = (select auth.uid()) and m.role in ('owner','admin')
  )
);

drop policy if exists marketplace_settings_update on public.marketplace_business_settings;
create policy marketplace_settings_update on public.marketplace_business_settings for update to authenticated
using (
  public.is_platform_admin()
  or exists (
    select 1 from public.business_memberships m
    where m.business_id = marketplace_business_settings.business_id
      and m.user_id = (select auth.uid()) and m.role in ('owner','admin')
  )
)
with check (
  public.is_platform_admin()
  or exists (
    select 1 from public.business_memberships m
    where m.business_id = marketplace_business_settings.business_id
      and m.user_id = (select auth.uid()) and m.role in ('owner','admin')
  )
);

drop policy if exists marketplace_catalog_owner_read on public.marketplace_catalog;
create policy marketplace_catalog_owner_read on public.marketplace_catalog for select to authenticated
using (
  public.is_platform_admin()
  or exists (
    select 1 from public.business_memberships m
    where m.business_id = marketplace_catalog.business_id
      and m.user_id = (select auth.uid()) and m.role in ('owner','admin')
  )
);

grant select on public.marketplace_business_settings to anon, authenticated;
grant insert, update on public.marketplace_business_settings to authenticated;
grant select on public.marketplace_catalog to authenticated;
revoke insert, update, delete on public.marketplace_catalog from anon, authenticated;

create or replace function public.sync_marketplace_catalog(p_business_id uuid, p_state jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_business jsonb;
  v_product jsonb;
  v_stock numeric;
  v_price numeric;
begin
  v_business := coalesce(p_state->'business', '{}'::jsonb);
  insert into public.marketplace_business_settings (business_id, address)
  values (p_business_id, coalesce(v_business->>'address',''))
  on conflict (business_id) do update
    set address = case when nullif(trim(excluded.address),'') is not null
      then excluded.address else public.marketplace_business_settings.address end,
      updated_at = now();

  for v_product in
    select value from jsonb_array_elements(
      case when jsonb_typeof(v_business->'products') = 'array'
        then v_business->'products' else '[]'::jsonb end
    )
  loop
    if nullif(v_product->>'id','') is null then continue; end if;
    v_stock := case when coalesce(v_product->>'stock','') ~ '^[0-9]+(\.[0-9]+)?$'
      then (v_product->>'stock')::numeric else 0 end;
    v_price := case when coalesce(v_product->>'sell',v_product->>'price','') ~ '^[0-9]+(\.[0-9]+)?$'
      then coalesce(v_product->>'sell',v_product->>'price')::numeric else 0 end;

    insert into public.marketplace_catalog (
      business_id, product_id, product_name, sku, category, price, stock_on_hand, is_available, synced_at
    ) values (
      p_business_id, v_product->>'id',
      coalesce(nullif(trim(v_product->>'name'),''),'Unnamed product'),
      nullif(trim(v_product->>'sku'),''),
      coalesce(nullif(trim(v_product->>'cat'),''),'General'),
      v_price, v_stock,
      v_stock > 0 and v_price > 0
        and lower(coalesce(v_product->>'active','true')) not in ('false','0','no')
        and lower(coalesce(v_product->>'isActive','true')) not in ('false','0','no'),
      now()
    )
    on conflict (business_id, product_id) do update set
      product_name = excluded.product_name, sku = excluded.sku, category = excluded.category,
      price = excluded.price, stock_on_hand = excluded.stock_on_hand,
      is_available = excluded.is_available, synced_at = now();
  end loop;

  update public.marketplace_catalog c
  set is_available = false, stock_on_hand = 0, synced_at = now()
  where c.business_id = p_business_id
    and not exists (
      select 1 from jsonb_array_elements(
        case when jsonb_typeof(v_business->'products') = 'array'
          then v_business->'products' else '[]'::jsonb end
      ) p where p->>'id' = c.product_id
    );
end;
$$;

revoke all on function public.sync_marketplace_catalog(uuid,jsonb) from public, anon, authenticated;

create or replace function public.handle_marketplace_business_state_sync()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  perform public.sync_marketplace_catalog(new.business_id, new.state);
  return new;
end;
$$;
revoke all on function public.handle_marketplace_business_state_sync() from public, anon, authenticated;

drop trigger if exists business_state_marketplace_catalog_sync on public.business_state;
create trigger business_state_marketplace_catalog_sync
after insert or update of state on public.business_state
for each row execute function public.handle_marketplace_business_state_sync();

do $$
declare r record;
begin
  for r in select business_id, state from public.business_state loop
    perform public.sync_marketplace_catalog(r.business_id, r.state);
  end loop;
end;
$$;

create or replace function public.marketplace_nearby_catalog(
  p_latitude numeric, p_longitude numeric, p_radius_km numeric default 20
)
returns table (
  business_id uuid, business_name text, business_address text, distance_km numeric,
  product_id text, product_name text, sku text, category text, price numeric, available boolean
)
language plpgsql stable security definer set search_path = '' as $$
begin
  if p_latitude is null or p_latitude < -90 or p_latitude > 90
     or p_longitude is null or p_longitude < -180 or p_longitude > 180 then
    raise exception 'A valid customer location is required' using errcode = '22023';
  end if;
  if p_radius_km is null or p_radius_km < 1 or p_radius_km > 100 then
    raise exception 'Search radius must be between 1 and 100 km' using errcode = '22023';
  end if;
  return query
  select b.id, b.name, s.address,
    round((6371.0 * acos(least(1.0, greatest(-1.0,
      cos(radians(p_latitude)) * cos(radians(s.latitude))
      * cos(radians(s.longitude) - radians(p_longitude))
      + sin(radians(p_latitude)) * sin(radians(s.latitude))
    )))::numeric, 2),
    c.product_id, c.product_name, c.sku, c.category, c.price, true
  from public.marketplace_catalog c
  join public.marketplace_business_settings s on s.business_id = c.business_id
  join public.businesses b on b.id = c.business_id
  where s.is_listed and s.pickup_enabled and s.latitude is not null and s.longitude is not null
    and c.is_available and c.stock_on_hand > 0
    and (6371.0 * acos(least(1.0, greatest(-1.0,
      cos(radians(p_latitude)) * cos(radians(s.latitude))
      * cos(radians(s.longitude) - radians(p_longitude))
      + sin(radians(p_latitude)) * sin(radians(s.latitude))
    ))) <= p_radius_km
  order by 4, b.name, c.product_name;
end;
$$;

revoke all on function public.marketplace_nearby_catalog(numeric,numeric,numeric) from public;
grant execute on function public.marketplace_nearby_catalog(numeric,numeric,numeric) to anon, authenticated;
