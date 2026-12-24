-- Remove the optional third argument so PostgREST can resolve both
-- the legacy two-argument same-shop call and the explicit cross-shop call.
drop function if exists public.marketplace_assign_delivery(uuid,text,uuid);
create function public.marketplace_assign_delivery(p_order_id uuid,p_staff_id text,p_staff_business_id uuid)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare v_order_business uuid; v_state jsonb; v_staff jsonb; v_staff_name text; v_revision bigint; v_new_state jsonb; v_new_orders jsonb; v_status text; v_staff_business uuid;
begin
  if auth.uid() is null then raise exception 'Sign in required' using errcode='42501'; end if;
  select business_id into v_order_business from public.marketplace_orders where id=p_order_id for update;
  if not found then raise exception 'Marketplace order not found' using errcode='P0002'; end if;
  if not public.is_platform_admin() and not exists(select 1 from public.business_memberships m where m.business_id=v_order_business and m.user_id=auth.uid() and lower(m.role) in ('owner','admin')) then
    raise exception 'Only the platform admin or shop owner/admin can assign delivery' using errcode='42501';
  end if;
  if coalesce(trim(p_staff_id),'')='' then v_staff_name:='';v_status:='NEEDS_ASSIGNMENT';
  else
    select bs.business_id,x into v_staff_business,v_staff from public.business_state bs
    cross join lateral jsonb_array_elements(coalesce(bs.state#>'{business,deliveryStaff}','[]'::jsonb)) x
    where bs.business_id=p_staff_business_id and x->>'id'=p_staff_id limit 1 for update of bs;
    if v_staff is null then raise exception 'Delivery staff not found in selected business' using errcode='22023'; end if;
    v_staff_name:=coalesce(v_staff->>'name','');
    if v_staff_name='' or coalesce(v_staff->>'portalToken','')='' then raise exception 'Create the delivery staff QR link before assigning orders' using errcode='22023'; end if;
    v_status:='ASSIGNED';
  end if;
  select state,revision into v_state,v_revision from public.business_state where business_id=v_order_business for update;
  if not found then raise exception 'Shop state not found' using errcode='P0002'; end if;
  if not exists(select 1 from jsonb_array_elements(coalesce(v_state#>'{business,orders}','[]'::jsonb)) x where x->>'marketplaceOrderId'=p_order_id::text) then raise exception 'Matching POS order record not found' using errcode='P0002'; end if;
  select coalesce(jsonb_agg(case when x->>'marketplaceOrderId'=p_order_id::text then
    jsonb_set(jsonb_set(jsonb_set(x,'{porter}',to_jsonb(v_staff_name),true),'{porterId}',to_jsonb(coalesce(p_staff_id,'')),true),
    '{status}',to_jsonb(case when v_status='ASSIGNED' then 'ASSIGNED' else 'NEW' end),true)
    || jsonb_build_object('deliveryStatus',v_status,'deliveryStaffBusinessId',v_staff_business)
    else x end order by ord),'[]'::jsonb) into v_new_orders
  from jsonb_array_elements(coalesce(v_state#>'{business,orders}','[]'::jsonb)) with ordinality a(x,ord);
  v_new_state:=jsonb_set(v_state,'{business,orders}',v_new_orders,true);
  update public.business_state set state=v_new_state,revision=v_revision+1,updated_by=auth.uid(),updated_at=now() where business_id=v_order_business;
  update public.marketplace_orders set assigned_delivery_staff_id=nullif(p_staff_id,''),assigned_delivery_staff_name=nullif(v_staff_name,''),
    assigned_at=case when v_status='ASSIGNED' then now() else null end,delivery_status=v_status,
    status=case when v_status='ASSIGNED' then 'ASSIGNED' else 'NEW' end where id=p_order_id;
  return jsonb_build_object('success',true,'order_id',p_order_id,'delivery_status',v_status,'staff_id',nullif(p_staff_id,''),
    'staff_name',nullif(v_staff_name,''),'staff_business_id',v_staff_business,'revision',v_revision+1);
end;
$function$;
create or replace function public.marketplace_assign_delivery(p_order_id uuid,p_staff_id text)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare v_business_id uuid;
begin
  select business_id into v_business_id from public.marketplace_orders where id=p_order_id;
  if not found then raise exception 'Marketplace order not found' using errcode='P0002'; end if;
  return public.marketplace_assign_delivery(p_order_id,p_staff_id,v_business_id);
end;
$function$;
