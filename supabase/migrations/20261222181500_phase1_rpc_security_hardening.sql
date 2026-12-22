
create or replace function private.admin_set_marketplace_role(target_user uuid, target_role public.app_role, enabled boolean)
returns void language plpgsql security definer set search_path=''
as $$
begin
  if not private.is_platform_admin() then raise exception 'Platform admin access required'; end if;
  if target_role = 'customer' then raise exception 'Customer role is assigned automatically at signup'; end if;
  if not exists (select 1 from auth.users where id=target_user) then raise exception 'User not found'; end if;
  if enabled then
    insert into public.user_roles(user_id,role,created_by)
    values(target_user,target_role,(select auth.uid()))
    on conflict(user_id,role) do nothing;
  else
    if target_role='platform_admin'
       and (select count(*) from public.user_roles where role='platform_admin') <= 1 then
      raise exception 'Cannot remove the last platform administrator';
    end if;
    delete from public.user_roles where user_id=target_user and role=target_role;
  end if;
end;
$$;

create or replace function private.admin_set_marketplace_shop_status(target_shop uuid, new_status public.shop_status)
returns void language plpgsql security definer set search_path=''
as $$
begin
  if not private.is_platform_admin() then raise exception 'Platform admin access required'; end if;
  update public.shops set status=new_status,updated_at=now() where id=target_shop;
  if not found then raise exception 'Shop not found'; end if;
end;
$$;

revoke all on function public.admin_set_marketplace_role(uuid,public.app_role,boolean) from public,anon,authenticated;
revoke all on function public.admin_set_marketplace_shop_status(uuid,public.shop_status) from public,anon,authenticated;

create or replace function public.admin_set_marketplace_role(target_user uuid, target_role public.app_role, enabled boolean)
returns void language sql security invoker set search_path=''
as $$ select private.admin_set_marketplace_role(target_user,target_role,enabled); $$;

create or replace function public.admin_set_marketplace_shop_status(target_shop uuid, new_status public.shop_status)
returns void language sql security invoker set search_path=''
as $$ select private.admin_set_marketplace_shop_status(target_shop,new_status); $$;

revoke all on function private.admin_set_marketplace_role(uuid,public.app_role,boolean) from public,anon;
revoke all on function private.admin_set_marketplace_shop_status(uuid,public.shop_status) from public,anon;
grant execute on function private.admin_set_marketplace_role(uuid,public.app_role,boolean) to authenticated;
grant execute on function private.admin_set_marketplace_shop_status(uuid,public.shop_status) to authenticated;
grant execute on function public.admin_set_marketplace_role(uuid,public.app_role,boolean) to authenticated;
grant execute on function public.admin_set_marketplace_shop_status(uuid,public.shop_status) to authenticated;

create or replace function private.has_shop_permission(target_shop uuid, permission_key text)
returns boolean language sql stable security definer set search_path=''
as $$
  select private.is_platform_admin()
    or private.is_shop_owner(target_shop)
    or exists (
      select 1 from public.shop_members m
      where m.shop_id=target_shop and m.user_id=(select auth.uid()) and m.is_active
        and (m.permissions -> permission_key) = 'true'::jsonb
    );
$$;
