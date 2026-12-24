-- One checkout is one customer purchase, even when it creates shop-specific fulfilment orders.
alter table public.marketplace_orders
  add column if not exists checkout_id uuid;

update public.marketplace_orders
   set checkout_id = gen_random_uuid()
 where checkout_id is null;

alter table public.marketplace_orders
  alter column checkout_id set default gen_random_uuid(),
  alter column checkout_id set not null;

create index if not exists marketplace_orders_checkout_id_idx
  on public.marketplace_orders(checkout_id, created_at desc);

-- The 6-argument signature matches the current Marketplace checkout client.
create or replace function public.marketplace_place_order(
  p_customer_name text,
  p_customer_phone text,
  p_delivery_address text,
  p_items jsonb,
  p_delivery_latitude double precision default null,
  p_delivery_longitude double precision default null
)
returns jsonb
language plpgsql security definer set search_path=''
as $$
declare
  v_item jsonb; v_product_id text; v_qty integer; v_state jsonb;
  v_products jsonb; v_product jsonb; v_updated_products jsonb; v_orders jsonb;
  v_order_id uuid; v_order_code text; v_total numeric(12,2); v_line numeric(12,2);
  v_name text; v_price numeric(12,2); v_order_items jsonb;
  v_result jsonb:='[]'::jsonb; v_group record; v_biz_name text; v_otp text;
  v_checkout_id uuid := gen_random_uuid();
begin
  if length(trim(coalesce(p_customer_name,'')))<2 or length(trim(p_customer_name))>100 then
    raise exception 'Enter customer name (2–100 characters)' using errcode='22023';
  end if;
  if length(regexp_replace(coalesce(p_customer_phone,''),'[^0-9+]','','g'))<7
     or length(regexp_replace(coalesce(p_customer_phone,''),'[^0-9+]','','g'))>20 then
    raise exception 'Enter a valid customer phone number' using errcode='22023';
  end if;
  if length(trim(coalesce(p_delivery_address,'')))<5 or length(trim(p_delivery_address))>500 then
    raise exception 'Enter the complete delivery address' using errcode='22023';
  end if;
  if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items)<1 or jsonb_array_length(p_items)>40 then
    raise exception 'Cart must contain 1–40 items' using errcode='22023';
  end if;
  if exists(select 1 from jsonb_array_elements(p_items) x
    where coalesce(x->>'business_id','') !~* '^[0-9a-f-]{36}$'
       or coalesce(x->>'product_id','')=''
       or coalesce(x->>'qty','') !~ '^[1-9][0-9]{0,2}$'
       or (x->>'qty')::integer>99) then
    raise exception 'Cart contains an invalid product or quantity' using errcode='22023';
  end if;

  for v_group in
    select (x->>'business_id')::uuid as business_id
      from jsonb_array_elements(p_items) x
     group by (x->>'business_id')::uuid
     order by (x->>'business_id')::uuid
  loop
    select bs.state into v_state
      from public.business_state bs
      join public.marketplace_business_settings ms on ms.business_id=bs.business_id
     where bs.business_id=v_group.business_id and ms.is_listed=true and ms.pickup_enabled=true
     for update of bs;
    if not found then raise exception 'A selected shop is no longer available' using errcode='P0001'; end if;

    v_products:=coalesce(v_state#>'{business,products}','[]'::jsonb);
    v_updated_products:=v_products;
    v_orders:=coalesce(v_state#>'{business,orders}','[]'::jsonb);
    v_total:=0; v_order_items:='[]'::jsonb;

    for v_item in
      select x from jsonb_array_elements(p_items) x
       where (x->>'business_id')::uuid=v_group.business_id
    loop
      v_product_id:=v_item->>'product_id'; v_qty:=(v_item->>'qty')::integer;
      select p into v_product from jsonb_array_elements(v_updated_products) p
       where p->>'id'=v_product_id limit 1;
      if v_product is null then raise exception 'A product is no longer available' using errcode='P0001'; end if;
      if coalesce((v_product->>'stock')::numeric,0)<v_qty then
        raise exception 'Not enough stock for %',v_product->>'name' using errcode='P0001';
      end if;
      v_name:=coalesce(v_product->>'name','Product');
      v_price:=coalesce(nullif(v_product->>'sell','')::numeric,0);
      if v_price<0 then raise exception 'Invalid product price' using errcode='22023'; end if;
      v_line:=v_price*v_qty; v_total:=v_total+v_line;
      v_order_items:=v_order_items||jsonb_build_array(jsonb_build_object(
        'id',v_product_id,'name',v_name,'qty',v_qty,'price',v_price,
        'buy',coalesce(nullif(v_product->>'buy','')::numeric,0)));
      select jsonb_agg(
        case when p->>'id'=v_product_id then
          jsonb_set(jsonb_set(p,'{stock}',to_jsonb(greatest(0,coalesce((p->>'stock')::numeric,0)-v_qty)),true),
                    '{sold}',to_jsonb(coalesce((p->>'sold')::numeric,0)+v_qty),true)
        else p end order by ord)
        into v_updated_products
        from jsonb_array_elements(v_updated_products) with ordinality a(p,ord);
    end loop;

    v_order_id:=gen_random_uuid();
    v_order_code:='MP-'||upper(substr(replace(v_order_id::text,'-',''),1,10));
    v_otp:=lpad(floor(random()*1000000)::integer::text,6,'0');
    select name into v_biz_name from public.businesses where id=v_group.business_id;

    insert into public.marketplace_orders(
      id,checkout_id,order_code,business_id,customer_name,customer_phone,delivery_address,subtotal
    ) values(
      v_order_id,v_checkout_id,v_order_code,v_group.business_id,trim(p_customer_name),
      trim(p_customer_phone),trim(p_delivery_address),v_total
    );

    insert into public.marketplace_delivery_otps(order_id,otp_hash,expires_at)
    values(v_order_id,encode(extensions.digest(v_otp,'sha256'),'hex'),now()+interval '48 hours');

    insert into public.marketplace_order_items(order_id,product_id,product_name,quantity,unit_price,line_total)
      select v_order_id,x->>'id',x->>'name',(x->>'qty')::integer,(x->>'price')::numeric,
             (x->>'qty')::integer*(x->>'price')::numeric
        from jsonb_array_elements(v_order_items) x;

    v_orders:=v_orders||jsonb_build_array(jsonb_build_object(
      'id',v_order_code,'time',to_char(now(),'HH12:MI AM'),'items',v_order_items,'total',v_total,
      'porter','','status','NEW','payment','Cash on Delivery','customerId','',
      'customerName',trim(p_customer_name),'customerPhone',trim(p_customer_phone),
      'customerAddress',trim(p_delivery_address),'marketplaceOrderId',v_order_id::text,
      'deliveryStatus','NEEDS_ASSIGNMENT'
    ));

    update public.business_state
       set state=jsonb_set(jsonb_set(v_state,'{business,products}',v_updated_products,true),
                           '{business,orders}',v_orders,true),
           revision=revision+1,updated_at=now()
     where business_id=v_group.business_id;

    v_result:=v_result||jsonb_build_array(jsonb_build_object(
      'order_id',v_order_id,'order_code',v_order_code,'checkout_id',v_checkout_id,
      'business_id',v_group.business_id,'business_name',v_biz_name,'subtotal',v_total,
      'status','NEW','delivery_otp',v_otp
    ));
  end loop;

  return jsonb_build_object(
    'checkout_id',v_checkout_id,'orders',v_result,
    'message','One Marketplace checkout confirmed. Each shop will fulfil its own items under this purchase.'
  );
end;
$$;
revoke all on function public.marketplace_place_order(text,text,text,jsonb,double precision,double precision) from public;
grant execute on function public.marketplace_place_order(text,text,text,jsonb,double precision,double precision) to anon,authenticated;

-- Customer dashboard reads one purchase containing one fulfilment card per shop.
create or replace function public.marketplace_customer_my_orders()
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_phone text; v_active boolean;
begin
  select phone,is_active into v_phone,v_active
    from public.marketplace_customer_accounts where user_id=auth.uid();
  if v_phone is null or not coalesce(v_active,false) then
    raise exception 'Customer account is not active';
  end if;

  return coalesce((
    select jsonb_agg(p.purchase order by p.created_at desc)
      from (
        select o.checkout_id,min(o.created_at) as created_at,
          jsonb_build_object(
            'checkout_id',o.checkout_id,
            'created_at',min(o.created_at),
            'total',sum(o.subtotal),
            'payment_method','Cash on Delivery',
            'shops',jsonb_agg(jsonb_build_object(
              'order_code',o.order_code,'shop_name',b.name,
              'status',o.status,'delivery_status',o.delivery_status,
              'subtotal',o.subtotal,'delivery_staff',o.assigned_delivery_staff_name,
              'items',coalesce((
                select jsonb_agg(jsonb_build_object(
                  'name',i.product_name,'quantity',i.quantity,'unit_price',i.unit_price,
                  'line_total',i.line_total
                ) order by i.id)
                from public.marketplace_order_items i where i.order_id=o.id
              ),'[]'::jsonb)
            ) order by b.name)
          ) as purchase
        from public.marketplace_orders o
        join public.businesses b on b.id=o.business_id
        where regexp_replace(o.customer_phone,'[^0-9]','','g')
              =regexp_replace(v_phone,'[^0-9]','','g')
        group by o.checkout_id
      ) p
  ),'[]'::jsonb);
end;
$$;
revoke all on function public.marketplace_customer_my_orders() from public,anon;
grant execute on function public.marketplace_customer_my_orders() to authenticated;
