alter table public.marketplace_orders
  add column if not exists assigned_delivery_staff_id text,
  add column if not exists assigned_delivery_staff_name text,
  add column if not exists assigned_at timestamptz;

create index if not exists marketplace_orders_delivery_queue_idx
  on public.marketplace_orders (business_id, delivery_status, created_at desc);

create or replace function public.marketplace_assign_delivery(
  p_order_id uuid,
  p_staff_id text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order public.marketplace_orders%rowtype;
  v_state jsonb;
  v_staff jsonb;
  v_staff_name text;
  v_revision bigint;
  v_new_state jsonb;
  v_new_orders jsonb;
  v_status text;
begin
  if auth.uid() is null then
    raise exception 'Sign in required' using errcode='42501';
  end if;
  select * into v_order from public.marketplace_orders where id=p_order_id for update;
  if not found then raise exception 'Marketplace order not found' using errcode='P0002'; end if;
  if not public.is_platform_admin() and not exists (
    select 1 from public.business_memberships m
     where m.business_id=v_order.business_id and m.user_id=auth.uid()
       and lower(m.role) in ('owner','admin')
  ) then raise exception 'Only the platform admin or shop owner/admin can assign delivery' using errcode='42501'; end if;
  select bs.state,bs.revision into v_state,v_revision
    from public.business_state bs where bs.business_id=v_order.business_id for update;
  if not found then raise exception 'Shop state not found' using errcode='P0002'; end if;
  if coalesce(trim(p_staff_id),'')='' then
    v_staff_name:=''; v_status:='NEEDS_ASSIGNMENT';
  else
    select x into v_staff
      from jsonb_array_elements(coalesce(v_state#>'{business,deliveryStaff}','[]'::jsonb)) x
     where x->>'id'=p_staff_id limit 1;
    if v_staff is null then raise exception 'Delivery staff not found in this shop' using errcode='22023'; end if;
    v_staff_name:=coalesce(v_staff->>'name','');
    if v_staff_name='' or coalesce(v_staff->>'portalToken','')='' then
      raise exception 'Create the delivery staff QR link before assigning orders' using errcode='22023';
    end if;
    v_status:='ASSIGNED';
  end if;
  select coalesce(jsonb_agg(
    case when x->>'marketplaceOrderId'=p_order_id::text then
      jsonb_set(jsonb_set(jsonb_set(x,'{porter}',to_jsonb(v_staff_name),true),
        '{porterId}',to_jsonb(coalesce(p_staff_id,'')),true),
        '{status}',to_jsonb(case when v_status='ASSIGNED' then 'ASSIGNED' else 'NEW' end),true)
        || jsonb_build_object('deliveryStatus',v_status)
    else x end order by ord
  ),'[]'::jsonb) into v_new_orders
  from jsonb_array_elements(coalesce(v_state#>'{business,orders}','[]'::jsonb)) with ordinality a(x,ord);
  if not exists (select 1 from jsonb_array_elements(coalesce(v_state#>'{business,orders}','[]'::jsonb)) x
                 where x->>'marketplaceOrderId'=p_order_id::text) then
    raise exception 'Matching POS order record not found' using errcode='P0002';
  end if;
  v_new_state:=jsonb_set(v_state,'{business,orders}',v_new_orders,true);
  update public.business_state set state=v_new_state,revision=v_revision+1,updated_by=auth.uid(),updated_at=now()
   where business_id=v_order.business_id;
  update public.marketplace_orders
     set assigned_delivery_staff_id=nullif(p_staff_id,''),
         assigned_delivery_staff_name=nullif(v_staff_name,''),
         assigned_at=case when v_status='ASSIGNED' then now() else null end,
         delivery_status=v_status,
         status=case when v_status='ASSIGNED' then 'ASSIGNED' else 'NEW' end
   where id=p_order_id;
  return jsonb_build_object('success',true,'order_id',p_order_id,'delivery_status',v_status,
    'staff_id',nullif(p_staff_id,''),'staff_name',nullif(v_staff_name,''),'revision',v_revision+1);
end;
$$;
revoke all on function public.marketplace_assign_delivery(uuid,text) from public,anon;
grant execute on function public.marketplace_assign_delivery(uuid,text) to authenticated;