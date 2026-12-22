
create or replace function public.sync_marketplace_staff_role()
returns trigger language plpgsql security definer set search_path=''
as $$
declare
  affected_user uuid;
begin
  if tg_op='DELETE' then
    affected_user := old.user_id;
  else
    affected_user := new.user_id;
  end if;

  if exists (
    select 1 from public.shop_members m
    where m.user_id=affected_user and m.is_active
  ) then
    insert into public.user_roles(user_id,role)
    values(affected_user,'shop_staff')
    on conflict(user_id,role) do nothing;
  else
    delete from public.user_roles
    where user_id=affected_user and role='shop_staff';
  end if;

  if tg_op='DELETE' then return old; end if;
  return new;
end;
$$;

drop trigger if exists sync_marketplace_staff_role on public.shop_members;
create trigger sync_marketplace_staff_role
after insert or update of is_active or delete on public.shop_members
for each row execute function public.sync_marketplace_staff_role();

create or replace function public.add_marketplace_delivery_role()
returns trigger language plpgsql security definer set search_path=''
as $$
begin
  insert into public.user_roles(user_id,role)
  values(new.user_id,'delivery_partner')
  on conflict(user_id,role) do nothing;
  return new;
end;
$$;

drop trigger if exists on_marketplace_delivery_profile_created on public.delivery_partner_profiles;
create trigger on_marketplace_delivery_profile_created
after insert on public.delivery_partner_profiles
for each row execute function public.add_marketplace_delivery_role();

revoke all on function public.sync_marketplace_staff_role() from public,anon,authenticated;
revoke all on function public.add_marketplace_delivery_role() from public,anon,authenticated;
