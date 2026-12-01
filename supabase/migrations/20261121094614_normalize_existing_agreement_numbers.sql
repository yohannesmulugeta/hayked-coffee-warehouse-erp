-- Administrative number correction only. UUIDs, signed snapshots and terms remain intact.
lock table public.agreements,public.agreement_versions in access exclusive mode;
create table private.agreement_number_history (
 version_id uuid primary key references public.agreement_versions(id),
 agreement_id uuid not null references public.agreements(id),
 previous_number text not null,
 replacement_number text not null unique,
 changed_at timestamptz not null default now()
);
revoke all on private.agreement_number_history from public,anon,authenticated;
do $$
declare item record; prefix text; replacement text;
begin
 for item in select v.id,v.agreement_id,v.document_number,a.client_id,a.effective_from,c.code
  from public.agreement_versions v join public.agreements a on a.id=v.agreement_id join public.clients c on c.id=a.client_id
  order by a.created_at,a.id,v.revision
 loop
  if item.code !~ '^HYK-[A-Z]{3}-' then raise exception 'Client code must be normalized before agreement numbering'; end if;
  prefix:='AGR-'||split_part(item.code,'-',2)||'-'||extract(year from item.effective_from)::integer::text||'-';
  if item.document_number !~ ('^'||prefix||'[0-9]{3,}$') then
   replacement:=private.agreement_document_number(item.client_id,extract(year from item.effective_from)::integer);
   insert into private.agreement_number_history(version_id,agreement_id,previous_number,replacement_number)
    values(item.id,item.agreement_id,item.document_number,replacement);
   update public.agreement_versions set document_number=replacement where id=item.id;
  end if;
 end loop;
end $$;
-- A transaction-scoped exclusive lock prevents concurrent edits while the guard
-- is temporarily disabled. It is restored before committing the migration.
alter table public.agreements disable trigger agreement_protect_terms;
update public.agreements a set agreement_number=v.document_number
from public.agreement_versions v where v.agreement_id=a.id and v.revision=1 and a.agreement_number<>v.document_number;
alter table public.agreements enable trigger agreement_protect_terms;
do $$
begin
 if exists(select 1 from public.agreements a join public.clients c on c.id=a.client_id
  where a.agreement_number !~ ('^AGR-'||split_part(c.code,'-',2)||'-'||extract(year from a.effective_from)::integer::text||'-[0-9]{3,}$')) then
  raise exception 'Agreement numbering verification failed';
 end if;
 if exists(select 1 from pg_trigger where tgrelid='public.agreements'::regclass and tgname='agreement_protect_terms' and tgenabled<>'O') then
  raise exception 'Agreement protection was not restored';
 end if;
end $$;
