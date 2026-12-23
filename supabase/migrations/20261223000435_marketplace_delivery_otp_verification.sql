create table if not exists public.marketplace_delivery_otps (
  order_id uuid primary key references public.marketplace_orders(id) on delete cascade,
  otp_hash text not null,
  expires_at timestamptz not null,
  attempts integer not null default 0 check (attempts between 0 and 5),
  verified_at timestamptz,
  created_at timestamptz not null default now()
);
alter table public.marketplace_delivery_otps enable row level security;
revoke all on public.marketplace_delivery_otps from anon, authenticated;
grant all on public.marketplace_delivery_otps to service_role;

create or replace function public.marketplace_verify_delivery_otp(p_order_id uuid,p_staff_id text,p_otp text)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare v_order public.marketplace_orders%rowtype; v_otp public.marketplace_delivery_otps%rowtype; v_state jsonb;
begin
  if p_otp !~ '^[0-9]{6}$' then return jsonb_build_object('success',false,'message','Enter the 6-digit customer OTP'); end if;
  select * into v_order from public.marketplace_orders where id=p_order_id for update;
  if not found then return jsonb_build_object('success',false,'message','Order not found'); end if;
  if coalesce(v_order.assigned_delivery_staff_id,'')<>coalesce(p_staff_id,'') or v_order.delivery_status not in ('ASSIGNED','PICKED_UP','ARRIVED') then
    return jsonb_build_object('success',false,'message','This order is not assigned to this delivery account');
  end if;
  select state into v_state from public.business_state where business_id=v_order.business_id;
  if not exists(select 1 from jsonb_array_elements(coalesce(v_state#>'{business,deliveryStaff}','[]'::jsonb)) s where s->>'id'=p_staff_id) then
    return jsonb_build_object('success',false,'message','Delivery staff access not found');
  end if;
  select * into v_otp from public.marketplace_delivery_otps where order_id=p_order_id for update;
  if not found then return jsonb_build_object('success',false,'message','Customer OTP is not available. Ask customer to show the order confirmation.'); end if;
  if v_otp.verified_at is not null then return jsonb_build_object('success',true,'already_verified',true,'message','OTP already verified'); end if;
  if v_otp.expires_at<now() then return jsonb_build_object('success',false,'message','OTP expired. Customer must contact the shop for a new order confirmation.'); end if;
  if v_otp.attempts>=5 then return jsonb_build_object('success',false,'message','Too many incorrect attempts. Contact the shop admin.'); end if;
  if v_otp.otp_hash<>encode(extensions.digest(p_otp,'sha256'),'hex') then
    update public.marketplace_delivery_otps set attempts=attempts+1 where order_id=p_order_id;
    return jsonb_build_object('success',false,'message','Incorrect OTP. Try again.');
  end if;
  update public.marketplace_delivery_otps set verified_at=now() where order_id=p_order_id;
  update public.marketplace_orders set status='DELIVERED',delivery_status='DELIVERED' where id=p_order_id;
  update public.business_state bs set state=jsonb_set(bs.state,'{business,orders}',(
    select coalesce(jsonb_agg(case when x->>'marketplaceOrderId'=p_order_id::text then jsonb_set(jsonb_set(x,'{status}','"DELIVERED"'::jsonb,true),'{deliveryStatus}','"DELIVERED"'::jsonb,true)||jsonb_build_object('deliveredAt',now()) else x end order by ord),'[]'::jsonb)
    from jsonb_array_elements(coalesce(bs.state#>'{business,orders}','[]'::jsonb)) with ordinality a(x,ord)
  ),true),revision=bs.revision+1,updated_at=now() where bs.business_id=v_order.business_id;
  return jsonb_build_object('success',true,'message','OTP verified. Delivery completed.');
end; $$;
revoke all on function public.marketplace_verify_delivery_otp(uuid,text,text) from public,anon,authenticated;
grant execute on function public.marketplace_verify_delivery_otp(uuid,text,text) to service_role;

create or replace function public.marketplace_place_order(p_customer_name text,p_customer_phone text,p_delivery_address text,p_items jsonb)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare
  v_item jsonb; v_product_id text; v_qty integer; v_state jsonb; v_products jsonb; v_product jsonb; v_updated_products jsonb; v_orders jsonb; v_order_id uuid; v_order_code text; v_total numeric(12,2); v_line numeric(12,2); v_name text; v_price numeric(12,2); v_order_items jsonb; v_result jsonb:='[]'::jsonb; v_group record; v_biz_name text; v_otp text;
begin
  if length(trim(coalesce(p_customer_name,'')))<2 or length(trim(p_customer_name))>100 then raise exception 'Enter customer name (2–100 characters)' using errcode='22023'; end if;
  if length(regexp_replace(coalesce(p_customer_phone,''),'[^0-9+]','','g'))<7 or length(regexp_replace(coalesce(p_customer_phone,''),'[^0-9+]','','g'))>20 then raise exception 'Enter a valid customer phone number' using errcode='22023'; end if;
  if length(trim(coalesce(p_delivery_address,'')))<5 or length(trim(p_delivery_address))>500 then raise exception 'Enter the complete delivery address' using errcode='22023'; end if;
  if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items)<1 or jsonb_array_length(p_items)>40 then raise exception 'Cart must contain 1–40 items' using errcode='22023'; end if;
  if exists(select 1 from jsonb_array_elements(p_items) x where coalesce(x->>'business_id','') !~* '^[0-9a-f-]{36}$' or coalesce(x->>'product_id','')='' or coalesce(x->>'qty','') !~ '^[1-9][0-9]{0,2}$' or (x->>'qty')::integer>99) then raise exception 'Cart contains an invalid product or quantity' using errcode='22023'; end if;
  for v_group in select (x->>'business_id')::uuid as business_id from jsonb_array_elements(p_items) x group by (x->>'business_id')::uuid order by (x->>'business_id')::uuid loop
    select bs.state into v_state from public.business_state bs join public.marketplace_business_settings ms on ms.business_id=bs.business_id where bs.business_id=v_group.business_id and ms.is_listed=true and ms.pickup_enabled=true for update of bs;
    if not found then raise exception 'A selected shop is no longer available' using errcode='P0001'; end if;
    v_products:=coalesce(v_state#>'{business,products}','[]'::jsonb); v_updated_products:=v_products; v_orders:=coalesce(v_state#>'{business,orders}','[]'::jsonb); v_total:=0; v_order_items:='[]'::jsonb;
    for v_item in select x from jsonb_array_elements(p_items) x where (x->>'business_id')::uuid=v_group.business_id loop
      v_product_id:=v_item->>'product_id'; v_qty:=(v_item->>'qty')::integer;
      select p into v_product from jsonb_array_elements(v_updated_products) p where p->>'id'=v_product_id limit 1;
      if v_product is null then raise exception 'A product is no longer available' using errcode='P0001'; end if;
      if coalesce((v_product->>'stock')::numeric,0)<v_qty then raise exception 'Not enough stock for %',v_product->>'name' using errcode='P0001'; end if;
      v_name:=coalesce(v_product->>'name','Product'); v_price:=coalesce(nullif(v_product->>'sell','')::numeric,0);
      if v_price<0 then raise exception 'Invalid product price' using errcode='22023'; end if;
      v_line:=v_price*v_qty; v_total:=v_total+v_line;
      v_order_items:=v_order_items||jsonb_build_array(jsonb_build_object('id',v_product_id,'name',v_name,'qty',v_qty,'price',v_price,'buy',coalesce(nullif(v_product->>'buy','')::numeric,0)));
      select jsonb_agg(case when p->>'id'=v_product_id then jsonb_set(jsonb_set(p,'{stock}',to_jsonb(greatest(0,coalesce((p->>'stock')::numeric,0)-v_qty)),true),'{sold}',to_jsonb(coalesce((p->>'sold')::numeric,0)+v_qty),true) else p end order by ord) into v_updated_products from jsonb_array_elements(v_updated_products) with ordinality a(p,ord);
    end loop;
    v_order_id:=gen_random_uuid(); v_order_code:='MP-'||upper(substr(replace(v_order_id::text,'-',''),1,10)); v_otp:=lpad(floor(random()*1000000)::integer::text,6,'0');
    select name into v_biz_name from public.businesses where id=v_group.business_id;
    insert into public.marketplace_orders(id,order_code,business_id,customer_name,customer_phone,delivery_address,subtotal) values(v_order_id,v_order_code,v_group.business_id,trim(p_customer_name),trim(p_customer_phone),trim(p_delivery_address),v_total);
    insert into public.marketplace_delivery_otps(order_id,otp_hash,expires_at) values(v_order_id,encode(extensions.digest(v_otp,'sha256'),'hex'),now()+interval '48 hours');
    insert into public.marketplace_order_items(order_id,product_id,product_name,quantity,unit_price,line_total) select v_order_id,x->>'id',x->>'name',(x->>'qty')::integer,(x->>'price')::numeric,(x->>'qty')::integer*(x->>'price')::numeric from jsonb_array_elements(v_order_items) x;
    v_orders:=v_orders||jsonb_build_array(jsonb_build_object('id',v_order_code,'time',to_char(now(),'HH12:MI AM'),'items',v_order_items,'total',v_total,'porter','','status','NEW','payment','Cash on Delivery','customerId','','customerName',trim(p_customer_name),'customerPhone',trim(p_customer_phone),'customerAddress',trim(p_delivery_address),'marketplaceOrderId',v_order_id::text,'deliveryStatus','NEEDS_ASSIGNMENT'));
    update public.business_state set state=jsonb_set(jsonb_set(v_state,'{business,products}',v_updated_products,true),'{business,orders}',v_orders,true),revision=revision+1,updated_at=now() where business_id=v_group.business_id;
    v_result:=v_result||jsonb_build_array(jsonb_build_object('order_id',v_order_id,'order_code',v_order_code,'business_name',v_biz_name,'subtotal',v_total,'status','NEW','delivery_otp',v_otp));
  end loop;
  return jsonb_build_object('orders',v_result,'message','Order placed. Keep each delivery OTP private and share it only with your delivery partner at handover.');
end; $$;
revoke all on function public.marketplace_place_order(text,text,text,jsonb) from public;
grant execute on function public.marketplace_place_order(text,text,text,jsonb) to anon,authenticated;
