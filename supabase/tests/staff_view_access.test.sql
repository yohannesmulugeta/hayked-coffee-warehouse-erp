-- Local/staging regression test. All fixture changes are rolled back.
begin;
do $test$
declare admin_id uuid; manager_id uuid; total integer; was_denied boolean:=false;
begin
  select id into strict admin_id from public.profiles where active and role='system_admin' order by id limit 1;
  select id into strict manager_id from public.profiles where active and role='warehouse_manager' order by id limit 1;
  perform set_config('request.jwt.claim.sub',admin_id::text,true);
  select count(*) into total from public.get_my_view_access() where allowed;
  if total<>21 then raise exception 'Administrator module access did not load.'; end if;
  perform set_config('request.jwt.claim.sub',manager_id::text,true);
  if exists(select 1 from public.get_my_view_access() where view_key='Administration' and allowed) then
    raise exception 'Warehouse manager gained administration access.';
  end if;
  begin
    perform public.set_admin_view_override(manager_id,'Finance',true);
  exception when others then was_denied:=true;
  end;
  if not was_denied then raise exception 'Non-administrator changed module permissions.'; end if;
  update public.profiles set active=false where id=manager_id;
  if exists(select 1 from public.get_my_view_access()) then raise exception 'Inactive staff retained module access.'; end if;
  perform set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000000',true);
  if exists(select 1 from public.get_my_view_access()) then raise exception 'Unknown staff received module access.'; end if;
  raise notice 'PASS active admin access, manager boundary, independent permission editing, inactive and unknown users';
end; $test$;
rollback;
