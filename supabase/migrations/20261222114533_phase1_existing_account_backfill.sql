
insert into public.profiles(id,full_name,phone)
select u.id,coalesce(u.raw_user_meta_data->>'full_name',''),u.phone
from auth.users u
on conflict(id) do nothing;

insert into public.user_roles(user_id,role)
select u.id,'customer'::public.app_role
from auth.users u
on conflict(user_id,role) do nothing;
