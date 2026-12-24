-- Allow platform-wide delivery assignment across any listed business.
-- Delivery staff keep their original profile and portal token; orders remain owned by their shop.

create or replace function public.marketplace_assign_delivery(
  p_order_id uuid,
  p_staff_id text,
  p_staff_business_id uuid default null
) returns jsonb
language plpgsql
security definer
set search_path=''
as $function$
declare
  v_order public.marketplace_orders%rowtype;
  v_state jsonb;
  v_staff jsonb;
  v_staff_name text;
  v_revision bigint;
  v_new_state jsonb;
  v_new_orders jsonb;
  v_status text;
  v_staff_business_id uuid;
begin
  if auth.uid() is null then raise exception 'Sign in required' using errcode='42501'; end if;
  select * into v_order from public.marketplace_orders where id=p_order_id for update;
  if not found then raise exception 'Marketplace order not found' using errcode='P0002'; end if;
  if not public.is_platform_admin()
     and not exists(select 1 from public.business_memberships m where m.business_id=v_order.business_id and m.user_id=auth.uid() and lower(m.role) in ('owner','admin')) then
    raise exception 'Only the platform admin or shop owner/admin can assign delivery' using errcode='42501';
  end if;

  if coalesce(trim(p_staff_id),'')='' then
    v_staff_name:=''; v_status:='NEEDS_ASSIGNMENT';
  else
    select bs.business_id,x into v_staff_business_id,v_staff
      from public.business_state bs
      cross join lateral jsonb_array_elements(coalesce(bs.state#>'{business,deliveryStaff}','[]'::jsonb)) x
     where x->>'id'=p_staff_id and (p_staff_business_id is null or bs.business_id=p_staff_business_id)
     order by bs.updated_at desc limit 1 for update of bs;
    if v_staff is null then raise exception 'Delivery staff not found' using errcode='22023'; end if;
    v_staff_name:=coalesce(v_staff->>'name','');
    if v_staff_name='' or coalesce(v_staff->>'portalToken','')='' then raise exception 'Create the delivery staff QR link before assigning orders' using errcode='22023'; end if;
    v_status:='ASSIGNED';
  end if;

  select state,revision into v_state,v_revision from public.business_state where business_id=v_order.business_id for update;
  if not found then raise exception 'Shop state not found' using errcode='P0002'; end if;
  if not exists(select 1 from jsonb_array_elements(coalesce(v_state#>'{business,orders}','[]'::jsonb)) x where x->>'marketplaceOrderId'=p_order_id::text) then
    raise exception 'Matching POS order record not found' using errcode='P0002';
  end if;

  select coalesce(jsonb_agg(
    case when x->>'marketplaceOrderId'=p_order_id::text then
      jsonb_set(jsonb_set(jsonb_set(x,'{porter}',to_jsonb(v_staff_name),true),'{porterId}',to_jsonb(coalesce(p_staff_id,'')),true),
        '{status}',to_jsonb(case when v_status='ASSIGNED' then 'ASSIGNED' else 'NEW' end),true)
      || jsonb_build_object('deliveryStatus',v_status,'deliveryStaffBusinessId',v_staff_business_id)
    else x end order by ord),'[]'::jsonb)
    into v_new_orders
    from jsonb_array_elements(coalesce(v_state#>'{business,orders}','[]'::jsonb)) with ordinality a(x,ord);

  v_new_state:=jsonb_set(v_state,'{business,orders}',v_new_orders,true);
  update public.business_state set state=v_new_state,revision=v_revision+1,updated_by=auth.uid(),updated_at=now() where business_id=v_order.business_id;
  update public.marketplace_orders set assigned_delivery_staff_id=nullif(p_staff_id,''),assigned_delivery_staff_name=nullif(v_staff_name,''),
    assigned_at=case when v_status='ASSIGNED' then now() else null end,delivery_status=v_status,
    status=case when v_status='ASSIGNED' then 'ASSIGNED' else 'NEW' end where id=p_order_id;
  return jsonb_build_object('success',true,'order_id',p_order_id,'delivery_status',v_status,'staff_id',nullif(p_staff_id,''),
    'staff_name',nullif(v_staff_name,''),'staff_business_id',v_staff_business_id,'revision',v_revision+1);
end;
$function$;

create or replace function public.marketplace_verify_delivery_otp(p_order_id uuid,p_staff_id text,p_otp text)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare
  v_order public.marketplace_orders%rowtype;
  v_otp public.marketplace_delivery_otps%rowtype;
  v_staff_exists boolean;
begin
  if p_otp !~ '^[0-9]{6}$' then return jsonb_build_object('success',false,'message','Enter the 6-digit customer OTP'); end if;
  select * into v_order from public.marketplace_orders where id=p_order_id for update;
  if not found then return jsonb_build_object('success',false,'message','Order not found'); end if;
  if coalesce(v_order.assigned_delivery_staff_id,'')<>coalesce(p_staff_id,'') or v_order.delivery_status not in ('ASSIGNED','PICKED_UP','ARRIVED') then
    return jsonb_build_object('success',false,'message','This order is not assigned to this delivery account');
  end if;
  select exists(select 1 from public.business_state bs
    cross join lateral jsonb_array_elements(coalesce(bs.state#>'{business,deliveryStaff}','[]'::jsonb)) s
    where s->>'id'=p_staff_id and coalesce(s->>'portalToken','')<>'') into v_staff_exists;
  if not v_staff_exists then return jsonb_build_object('success',false,'message','Delivery staff access not found'); end if;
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
    select coalesce(jsonb_agg(case when x->>'marketplaceOrderId'=p_order_id::text
      then jsonb_set(jsonb_set(x,'{status}','"DELIVERED"'::jsonb,true),'{deliveryStatus}','"DELIVERED"'::jsonb,true)||jsonb_build_object('deliveredAt',now())
      else x end order by ord),'[]'::jsonb)
    from jsonb_array_elements(coalesce(bs.state#>'{business,orders}','[]'::jsonb)) with ordinality a(x,ord)
  ),true),revision=bs.revision+1,updated_at=now() where bs.business_id=v_order.business_id;
  return jsonb_build_object('success',true,'message','OTP verified. Delivery completed.');
end;
$function$;
