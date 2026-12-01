-- Existing hosted installations keep their audited access catalog and overrides.
do $restore$
begin
  if to_regprocedure('public.get_my_view_access()') is not null then return; end if;
  execute $ddl$
-- Restore the existing application's server-side module access lookup.
-- Empty overrides preserve every staff member's established role defaults.
create table private.staff_view_overrides (
  profile_id uuid not null references public.profiles(id) on delete cascade,
  view_key text not null check (view_key in ('Clients','Warehouse Receipts','Coffee Lots','Processing','Laboratory','Dispatch','Labour','Finance','Reports','Approvals','Agreements','Representatives','Storage Loss','Ownership Transfers','Bag Control','Generator Requests','Documents','Audit History','Arrears Cases')),
  allowed boolean not null,
  updated_by uuid not null references public.profiles(id),
  updated_at timestamptz not null default now(),
  primary key(profile_id,view_key)
);
alter table private.staff_view_overrides enable row level security;
revoke all on private.staff_view_overrides from public,anon,authenticated;

create function public.get_my_view_access()
returns table(view_key text,allowed boolean)
language sql stable security definer set search_path='' as $$
  select v.view_key,case when v.view_key in ('Dashboard','Administration')
    then v.view_key=any(d.defaults)
    else coalesce(o.allowed,v.view_key=any(d.defaults)) end
  from public.profiles p
  cross join lateral(select case p.role
    when 'system_admin' then array['Dashboard','Processing','Laboratory','Clients','Agreements','Representatives','Warehouse Receipts','Coffee Lots','Storage Loss','Bag Control','Labour','Generator Requests','Dispatch','Ownership Transfers','Finance','Arrears Cases','Reports','Documents','Approvals','Audit History','Administration']::text[]
    when 'warehouse_manager' then array['Dashboard','Processing','Laboratory','Clients','Agreements','Representatives','Warehouse Receipts','Coffee Lots','Storage Loss','Bag Control','Labour','Generator Requests','Dispatch','Ownership Transfers','Finance','Arrears Cases','Reports','Documents','Approvals','Audit History']::text[]
    when 'warehouse_officer' then array['Dashboard','Processing','Laboratory','Clients','Representatives','Warehouse Receipts','Coffee Lots','Storage Loss','Bag Control','Labour','Generator Requests','Dispatch','Ownership Transfers','Reports','Documents','Approvals']::text[]
    when 'processing_supervisor' then array['Dashboard','Processing','Laboratory','Clients','Coffee Lots','Storage Loss','Labour','Generator Requests','Reports','Documents','Approvals']::text[]
    when 'production_assistant' then array['Dashboard','Processing','Clients','Coffee Lots','Documents']::text[]
    when 'production_assistant_weighbridge' then array['Dashboard','Processing','Clients','Coffee Lots','Dispatch','Documents']::text[]
    when 'quality_manager' then array['Dashboard','Laboratory','Clients','Coffee Lots','Approvals']::text[]
    when 'finance_officer' then array['Dashboard','Laboratory','Clients','Agreements','Coffee Lots','Finance','Arrears Cases','Reports','Documents','Approvals','Audit History']::text[]
    when 'auditor' then array['Dashboard','Laboratory','Clients','Agreements','Coffee Lots','Arrears Cases','Reports','Documents','Audit History']::text[]
    when 'viewer' then array['Dashboard','Laboratory','Clients','Coffee Lots','Reports','Documents']::text[]
    else array[]::text[] end as defaults) d
  cross join unnest(array['Dashboard','Processing','Laboratory','Clients','Agreements','Representatives','Warehouse Receipts','Coffee Lots','Storage Loss','Bag Control','Labour','Generator Requests','Dispatch','Ownership Transfers','Finance','Arrears Cases','Reports','Documents','Approvals','Audit History','Administration']::text[]) v(view_key)
  left join private.staff_view_overrides o on o.profile_id=p.id and o.view_key=v.view_key
  where p.id=(select auth.uid()) and p.active;
$$;
revoke all on function public.get_my_view_access() from public,anon;
grant execute on function public.get_my_view_access() to authenticated;

create function public.list_admin_view_overrides()
returns table(profile_id uuid,view_key text,allowed boolean)
language plpgsql stable security definer set search_path='' as $$
begin
  perform private.require_role('system_admin');
  return query select o.profile_id,o.view_key,o.allowed from private.staff_view_overrides o
    join public.profiles p on p.id=o.profile_id
    join public.profiles actor on actor.id=(select auth.uid()) and actor.organization_id=p.organization_id;
end; $$;
revoke all on function public.list_admin_view_overrides() from public,anon;
grant execute on function public.list_admin_view_overrides() to authenticated;

create function public.set_admin_view_override(p_profile_id uuid,p_view_key text,p_allowed boolean)
returns void language plpgsql security definer set search_path='' as $$
begin
  perform private.require_role('system_admin');
  if p_view_key not in ('Clients','Warehouse Receipts','Coffee Lots','Processing','Laboratory','Dispatch','Labour','Finance','Reports','Approvals','Agreements','Representatives','Storage Loss','Ownership Transfers','Bag Control','Generator Requests','Documents','Audit History','Arrears Cases') then raise exception 'Unknown configurable module.'; end if;
  if not exists(select 1 from public.profiles p join public.profiles actor on actor.id=(select auth.uid())
    where p.id=p_profile_id and p.organization_id=actor.organization_id) then raise exception 'Staff profile is outside your organization.'; end if;
  if p_allowed is null then delete from private.staff_view_overrides where profile_id=p_profile_id and view_key=p_view_key;
  else insert into private.staff_view_overrides(profile_id,view_key,allowed,updated_by)
    values(p_profile_id,p_view_key,p_allowed,(select auth.uid()))
    on conflict(profile_id,view_key) do update set allowed=excluded.allowed,updated_by=excluded.updated_by,updated_at=now(); end if;
  perform private.record_audit('STAFF_VIEW_ACCESS_UPDATED','PROFILE',p_profile_id,jsonb_build_object('view',p_view_key,'allowed',p_allowed));
end; $$;
revoke all on function public.set_admin_view_override(uuid,text,boolean) from public,anon;
grant execute on function public.set_admin_view_override(uuid,text,boolean) to authenticated;
notify pgrst,'reload schema';
$ddl$;
end $restore$;
