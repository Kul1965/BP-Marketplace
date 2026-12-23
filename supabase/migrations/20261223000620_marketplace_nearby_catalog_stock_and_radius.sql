drop function if exists public.marketplace_nearby_catalog(numeric,numeric,numeric);
create function public.marketplace_nearby_catalog(
  p_latitude numeric, p_longitude numeric, p_radius_km numeric default 20
)
returns table (
  business_id uuid, business_name text, business_address text, distance_km numeric,
  product_id text, product_name text, sku text, category text, price numeric,
  stock_on_hand numeric, available boolean
)
language plpgsql stable security definer set search_path = '' as $$
begin
  if p_latitude is null or p_latitude < -90 or p_latitude > 90
     or p_longitude is null or p_longitude < -180 or p_longitude > 180 then
    raise exception 'A valid customer location is required' using errcode = '22023';
  end if;
  if p_radius_km is null or p_radius_km < 1 or p_radius_km > 100 then
    raise exception 'Search radius must be 1 to 100 km' using errcode = '22023';
  end if;
  return query
  select b.id, b.name, s.address, round(d.km::numeric,2),
         c.product_id, c.product_name, c.sku, c.category, c.price,
         c.stock_on_hand, true
  from public.marketplace_catalog c
  join public.marketplace_business_settings s on s.business_id=c.business_id
  join public.businesses b on b.id=c.business_id
  cross join lateral (
    select 6371.0 * acos(least(1.0,greatest(-1.0,
      cos(radians(p_latitude))*cos(radians(s.latitude))
      *cos(radians(s.longitude)-radians(p_longitude))
      +sin(radians(p_latitude))*sin(radians(s.latitude))
    ))) as km
  ) d
  where s.is_listed and s.latitude is not null and s.longitude is not null
    and c.is_available and c.stock_on_hand>0
    and d.km <= least(p_radius_km,s.delivery_radius_km)
  order by d.km,b.name,c.product_name;
end;
$$;
revoke all on function public.marketplace_nearby_catalog(numeric,numeric,numeric) from public;
grant execute on function public.marketplace_nearby_catalog(numeric,numeric,numeric) to anon, authenticated;