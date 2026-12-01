-- Keep a complete term snapshot before agreement versioning and pricing are enabled.
create table public.agreement_change_history (
  id uuid primary key default gen_random_uuid(),
  agreement_id uuid not null references public.agreements(id),
  organization_id uuid not null references public.organizations(id),
  version integer not null check (version > 0),
  action text not null check (action in ('BASELINE', 'CREATED', 'UPDATED')),
  recorded_at timestamptz not null default now(),
  recorded_by uuid references public.profiles(id),
  terms jsonb not null check (jsonb_typeof(terms) = 'object'),
  unique (agreement_id, version)
);

create index agreement_change_history_organization_idx
  on public.agreement_change_history(organization_id);

alter table public.agreement_change_history enable row level security;
revoke all on public.agreement_change_history from public, anon, authenticated;
grant select on public.agreement_change_history to authenticated;

create policy agreement_change_history_read
on public.agreement_change_history for select to authenticated
using (
  organization_id = (
    select p.organization_id from public.profiles p
    where p.id = (select auth.uid()) and p.active
  )
);

-- A baseline records the terms present at installation, without inventing prior revisions.
insert into public.agreement_change_history (
  agreement_id, organization_id, version, action, terms
)
select a.id, c.organization_id, 1, 'BASELINE', to_jsonb(a)
from public.agreements a join public.clients c on c.id = a.client_id;

create function private.record_agreement_terms()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  organization uuid;
  next_version integer;
begin
  if tg_op = 'UPDATE' and to_jsonb(new) = to_jsonb(old) then
    return new;
  end if;

  select c.organization_id into strict organization
  from public.clients c where c.id = new.client_id;

  -- Updates already hold the agreement row lock, serializing version allocation.
  select coalesce(max(h.version), 0) + 1 into next_version
  from public.agreement_change_history h where h.agreement_id = new.id;

  insert into public.agreement_change_history (
    agreement_id, organization_id, version, action, recorded_by, terms
  ) values (
    new.id, organization, next_version,
    case when tg_op = 'INSERT' then 'CREATED' else 'UPDATED' end,
    (select auth.uid()), to_jsonb(new)
  );
  return new;
end;
$$;
revoke all on function private.record_agreement_terms() from public, anon, authenticated;

create trigger agreement_terms_history
after insert or update on public.agreements
for each row execute function private.record_agreement_terms();

create trigger agreement_history_immutable
before update or delete on public.agreement_change_history
for each row execute function private.prevent_mutation();
