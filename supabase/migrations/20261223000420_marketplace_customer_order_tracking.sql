create or replace function public.marketplace_sync_order_status()
returns trigger
language plpgsql
security definer
set search_path=''
as $$
begin
  if new.state is distinct from old.state then
    update public.marketplace_orders mo
       set status = coalesce(nullif(x->>'status',''),mo.status),
           delivery_status = coalesce(nullif(x->>'deliveryStatus',''),mo.delivery_status),
           assigned_delivery_staff_name = nullif(x->>'porter','')
      from jsonb_array_elements(coalesce(new.state#>'{business,orders}','[]'::jsonb)) x
     where x->>'marketplaceOrderId' = mo.id::text
       and mo.business_id = new.business_id
       and (
         mo.status is distinct from coalesce(nullif(x->>'status',''),mo.status)
         or mo.delivery_status is distinct from coalesce(nullif(x->>'deliveryStatus',''),mo.delivery_status)
         or mo.assigned_delivery_staff_name is distinct from nullif(x->>'porter','')
       );
  end if;
  return new;
end;
$$;

drop trigger if exists marketplace_order_status_sync on public.business_state;
create trigger marketplace_order_status_sync
after update of state on public.business_state
for each row execute function public.marketplace_sync_order_status();

create or replace function public.marketplace_track_order(p_order_code text,p_customer_phone text)
returns jsonb
language plpgsql
security definer
set search_path=''
as $$
declare
  v_order public.marketplace_orders%rowtype;
  v_shop text;
  v_items jsonb;
begin
  if length(trim(coalesce(p_order_code,''))) < 6 or length(trim(coalesce(p_order_code,''))) > 40
     or length(regexp_replace(coalesce(p_customer_phone,''),'[^0-9]','','g')) < 7 then
    return jsonb_build_object('found',false);
  end if;
  select mo.* into v_order from public.marketplace_orders mo
   where upper(mo.order_code)=upper(trim(p_order_code))
     and regexp_replace(mo.customer_phone,'[^0-9]','','g')=regexp_replace(p_customer_phone,'[^0-9]','','g')
   limit 1;
  if not found then return jsonb_build_object('found',false); end if;
  select b.name into v_shop from public.businesses b where b.id=v_order.business_id;
  select coalesce(jsonb_agg(jsonb_build_object('name',i.product_name,'quantity',i.quantity,'unit_price',i.unit_price,'line_total',i.line_total) order by i.id),'[]'::jsonb)
    into v_items from public.marketplace_order_items i where i.order_id=v_order.id;
  return jsonb_build_object('found',true,'order',jsonb_build_object(
    'order_code',v_order.order_code,'shop_name',v_shop,'status',v_order.status,
    'delivery_status',v_order.delivery_status,'delivery_staff',v_order.assigned_delivery_staff_name,
    'subtotal',v_order.subtotal,'payment_method',v_order.payment_method,
    'created_at',v_order.created_at,'items',v_items));
end;
$$;
revoke all on function public.marketplace_track_order(text,text) from public;
grant execute on function public.marketplace_track_order(text,text) to anon,authenticated;