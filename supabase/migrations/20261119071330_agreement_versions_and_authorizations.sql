alter table public.agreements
  add column family_id uuid references public.agreements(id),
  add column renewed_from_id uuid references public.agreements(id);
update public.agreements set family_id=id;
alter table public.agreements alter column family_id set not null;
create index agreements_family_idx on public.agreements(family_id,effective_from);

create table public.agreement_versions (
  id uuid primary key default gen_random_uuid(),
  agreement_id uuid not null references public.agreements(id),
  revision integer not null check(revision>0),
  document_number text not null unique,
  effective_from date not null,
  tariff_version text not null,
  bag_weight_kg numeric(8,3) not null check(bag_weight_kg>0),
  reason text not null,
  status text not null check(status in ('PENDING','APPROVED','RETURNED')),
  prepared_by uuid references public.profiles(id),
  reviewed_by uuid references public.profiles(id),
  reviewed_at timestamptz,
  review_note text,
  signed_document_id uuid references public.documents(id),
  created_at timestamptz not null default now(),
  unique(agreement_id,revision)
);
create index agreement_versions_date_idx on public.agreement_versions(agreement_id,effective_from desc)
  where status='APPROVED';
create unique index agreement_one_pending_version_idx on public.agreement_versions(agreement_id) where status='PENDING';
alter table public.agreement_versions enable row level security;
revoke all on public.agreement_versions from public,anon,authenticated;
grant select on public.agreement_versions to authenticated;
create policy agreement_versions_read on public.agreement_versions for select to authenticated
using(exists(select 1 from public.agreements a where a.id=agreement_id));

insert into public.agreement_versions(agreement_id,revision,document_number,effective_from,tariff_version,bag_weight_kg,reason,status,prepared_by)
select id,1,agreement_number,effective_from,tariff_version,default_bag_weight_kg,'Original agreement terms','APPROVED',created_by
from public.agreements;

create function private.agreement_document_number(p_client uuid,p_year integer)
returns text language plpgsql security definer set search_path='' as $$
declare company text; serial bigint; prefix text;
begin
  select case when c.code ~ '^HYK-[A-Z]{3}-' then split_part(c.code,'-',2)
    else upper(substring(regexp_replace(c.legal_name,'[^A-Za-z]','','g') from 1 for 3)) end
  into company from public.clients c where c.id=p_client;
  if length(company)<>3 then raise exception 'Set a three-letter company code before creating an agreement.'; end if;
  prefix:='AGR-'||company||'-'||p_year||'-';
  perform pg_advisory_xact_lock(hashtextextended(prefix,0));
  select coalesce(max(substring(document_number from '[0-9]+$')::bigint),0)+1 into serial
  from public.agreement_versions where document_number like prefix||'%' and document_number ~ '[0-9]+$';
  return prefix||lpad(serial::text,greatest(3,length(serial::text)),'0');
end;
$$;
revoke all on function private.agreement_document_number(uuid,integer) from public,anon,authenticated;

create function private.initialize_agreement_version()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  new.family_id:=coalesce(new.family_id,new.id);
  if coalesce(nullif(btrim(new.agreement_number),''),'AUTO')='AUTO' then
    new.agreement_number:=private.agreement_document_number(new.client_id,extract(year from new.effective_from)::integer);
  end if;
  return new;
end;
$$;
revoke all on function private.initialize_agreement_version() from public,anon,authenticated;
create trigger agreement_initialize_version before insert on public.agreements
for each row execute function private.initialize_agreement_version();

create function private.record_initial_agreement_version()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  insert into public.agreement_versions(agreement_id,revision,document_number,effective_from,tariff_version,bag_weight_kg,reason,status,prepared_by)
  values(new.id,1,new.agreement_number,new.effective_from,new.tariff_version,new.default_bag_weight_kg,
    case when new.renewed_from_id is null then 'Original agreement terms' else 'Renewed agreement term' end,'APPROVED',new.created_by);
  return new;
end;
$$;
revoke all on function private.record_initial_agreement_version() from public,anon,authenticated;
create trigger agreement_initial_version after insert on public.agreements
for each row execute function private.record_initial_agreement_version();

create function private.agreement_terms_on(p_agreement uuid,p_on date)
returns public.agreement_versions language sql stable security definer set search_path='' as $$
  select v from public.agreement_versions v join public.agreements a on a.id=v.agreement_id
  where a.family_id=(select family_id from public.agreements where id=p_agreement)
    and a.status in ('ACTIVE','EXPIRED') and a.effective_from<=p_on
    and v.status='APPROVED' and v.effective_from<=p_on
  order by a.effective_from desc,v.effective_from desc,v.revision desc limit 1;
$$;
revoke all on function private.agreement_terms_on(uuid,date) from public,anon,authenticated;

create function public.save_agreement_amendment(p_agreement uuid,p_effective date,p_tariff text,p_bag_weight numeric,p_reason text)
returns uuid language plpgsql security definer set search_path='' as $$
declare a public.agreements; result uuid; v public.agreement_versions; next_revision integer;
begin
  perform private.require_role('system_admin','warehouse_manager');
  select * into a from public.agreements where id=p_agreement for update;
  if not found then raise exception 'Agreement not found.'; end if;
  perform private.assert_operation_client(a.client_id);
  if p_effective is null or a.status<>'ACTIVE' or a.effective_from>p_effective or (a.effective_to is not null and a.effective_to<p_effective)
    or p_effective<(now() at time zone 'Africa/Addis_Ababa')::date then
    raise exception 'Amendments must take effect today or later within the agreement term.';
  end if;
  if p_bag_weight is null or p_bag_weight<=0 or p_bag_weight::text in ('NaN','Infinity','-Infinity')
    or length(btrim(coalesce(p_reason,'')))<5 then raise exception 'Enter a positive bag weight and amendment reason.'; end if;
  v:=private.agreement_terms_on(a.id,p_effective);
  if not exists(select 1 from public.tariff_versions t where t.version_code=p_tariff and t.active and t.effective_from<=p_effective
    and (p_tariff=v.tariff_version or (t.verified_by_1 is not null and t.verified_by_2 is not null and t.verified_by_1<>t.verified_by_2))) then
    raise exception 'Choose an active independently verified price version.';
  end if;
  if exists(select 1 from public.agreement_versions where agreement_id=a.id and status='APPROVED' and effective_from>=p_effective) then
    raise exception 'Choose a date after the latest approved agreement version.';
  end if;
  select coalesce(max(revision),0)+1 into next_revision from public.agreement_versions where agreement_id=a.id;
  insert into public.agreement_versions(agreement_id,revision,document_number,effective_from,tariff_version,bag_weight_kg,reason,status,prepared_by)
  values(a.id,next_revision,private.agreement_document_number(a.client_id,extract(year from a.effective_from)::integer),
    p_effective,p_tariff,p_bag_weight,btrim(p_reason),'PENDING',(select auth.uid())) returning id into result;
  perform private.record_audit('AGREEMENT_AMENDMENT_SUBMITTED','AGREEMENT',a.id,jsonb_build_object('version_id',result,'effective_from',p_effective));
  return result;
end;
$$;

create function public.review_agreement_amendment(p_version uuid,p_approve boolean,p_note text)
returns void language plpgsql security definer set search_path='' as $$
declare a public.agreements; v public.agreement_versions;
begin
  perform private.require_role('system_admin','warehouse_manager');
  select agreement.* into a from public.agreements agreement join public.agreement_versions version on version.agreement_id=agreement.id
    where version.id=p_version for update of agreement;
  if not found then raise exception 'Agreement amendment not found.'; end if;
  perform private.assert_operation_client(a.client_id);
  select * into v from public.agreement_versions where id=p_version for update;
  if v.status<>'PENDING' then raise exception 'Only pending amendments can be reviewed.'; end if;
  if v.prepared_by=(select auth.uid()) then raise exception 'Another authorized employee must review this amendment.'; end if;
  if length(btrim(coalesce(p_note,'')))<5 then raise exception 'Enter a review note.'; end if;
  if p_approve then
    if not exists(select 1 from public.tariff_versions t where t.version_code=v.tariff_version and t.active
      and t.effective_from<=v.effective_from and (t.version_code=a.tariff_version or
        (t.verified_by_1 is not null and t.verified_by_2 is not null and t.verified_by_1<>t.verified_by_2))) then
      raise exception 'The amendment price version must still be active and independently verified.';
    end if;
    if v.effective_from<(now() at time zone 'Africa/Addis_Ababa')::date or a.status<>'ACTIVE'
      or (a.effective_to is not null and v.effective_from>a.effective_to) then raise exception 'The effective date or agreement status changed. Return and resubmit the amendment.'; end if;
    if not exists(select 1 from public.documents where id=v.signed_document_id and reference_type='AGREEMENT' and reference_id=a.id) then
      raise exception 'Attach the signed amendment before approving it.';
    end if;
  end if;
  update public.agreement_versions set status=case when p_approve then 'APPROVED' else 'RETURNED' end,
    reviewed_by=(select auth.uid()),reviewed_at=now(),review_note=btrim(p_note) where id=v.id;
  perform private.record_audit('AGREEMENT_AMENDMENT_REVIEWED','AGREEMENT',a.id,jsonb_build_object('version_id',v.id,'approved',p_approve,'note',p_note));
end;
$$;

create function public.renew_client_agreement(p_agreement uuid,p_from date,p_to date,p_tariff text,p_bag_weight numeric)
returns uuid language plpgsql security definer set search_path='' as $$
declare a public.agreements; result uuid; today date:=(now() at time zone 'Africa/Addis_Ababa')::date;
begin
  perform private.require_role('system_admin','warehouse_manager');
  select * into a from public.agreements where id=p_agreement for update;
  if not found then raise exception 'Agreement not found.'; end if;
  perform private.assert_operation_client(a.client_id);
  if a.status='TERMINATED' or a.effective_to is null or p_from<a.effective_to+1 or p_to<p_from
    or p_from<today or p_to is null then raise exception 'A renewal must start after expiry and end on or after its start date.'; end if;
  if exists(select 1 from public.agreements where renewed_from_id=a.id) then raise exception 'This agreement already has a renewal.'; end if;
  if p_bag_weight is null or p_bag_weight<=0 or p_bag_weight::text in ('NaN','Infinity','-Infinity') then raise exception 'Enter a positive billing bag weight.'; end if;
  if not exists(select 1 from public.tariff_versions where version_code=p_tariff and active and effective_from<=p_from) then
    raise exception 'Choose an active price version covering the renewal start.';
  end if;
  insert into public.agreements(client_id,agreement_number,effective_from,effective_to,status,tariff_version,default_bag_weight_kg,created_by,family_id,renewed_from_id)
  values(a.client_id,'AUTO',p_from,p_to,'ACTIVE',p_tariff,p_bag_weight,(select auth.uid()),a.family_id,a.id) returning id into result;
  perform private.record_audit('AGREEMENT_RENEWED','AGREEMENT',a.id,jsonb_build_object('new_agreement_id',result,'from',p_from,'to',p_to));
  return result;
end;
$$;
create unique index agreement_one_renewal_idx on public.agreements(renewed_from_id) where renewed_from_id is not null;

alter table public.authorized_representatives
  add column identity_type text check(identity_type in ('FAYDA','COMPANY_ID')),
  add column agreement_id uuid references public.agreements(id);
create index representatives_agreement_idx on public.authorized_representatives(agreement_id);
alter table public.authorized_representatives
  drop constraint authorized_representatives_client_id_identity_number_key;
create unique index representatives_agreement_identity_idx
  on public.authorized_representatives(client_id,agreement_id,identity_number) where agreement_id is not null;
create unique index representatives_legacy_identity_idx
  on public.authorized_representatives(client_id,identity_number) where agreement_id is null;

create function private.bind_representative_agreement()
returns trigger language plpgsql security definer set search_path='' as $$
declare a public.agreements;
begin
  if new.agreement_id is null then return new; end if;
  select * into a from public.agreements where id=new.agreement_id;
  if not found or a.client_id<>new.client_id then raise exception 'Choose an agreement belonging to this representative client.'; end if;
  new.valid_from:=a.effective_from; new.valid_to:=a.effective_to;
  if a.status in ('EXPIRED','TERMINATED') or (a.effective_to is not null and a.effective_to<(now() at time zone 'Africa/Addis_Ababa')::date) then
    new.active:=false;
  end if;
  return new;
end;
$$;
revoke all on function private.bind_representative_agreement() from public,anon,authenticated;
create trigger representative_agreement_validity before insert or update on public.authorized_representatives
for each row execute function private.bind_representative_agreement();

create function public.save_agreement_representative(p_id uuid,p_client uuid,p_agreement uuid,p_name text,p_identity_type text,p_identity text,p_phone text,p_active boolean)
returns uuid language plpgsql security definer set search_path='' as $$
declare result uuid;
begin
  perform private.require_role('system_admin','warehouse_manager');
  perform private.assert_operation_client(p_client);
  if p_agreement is null or nullif(btrim(p_name),'') is null or nullif(btrim(p_identity),'') is null
    or coalesce(p_identity_type,'') not in ('FAYDA','COMPANY_ID') then raise exception 'Complete the name, identification, and linked agreement.'; end if;
  perform 1 from public.agreements where id=p_agreement and client_id=p_client for share;
  if not found then raise exception 'Choose an agreement belonging to this client.'; end if;
  if p_id is null then
    insert into public.authorized_representatives(client_id,agreement_id,full_name,identity_type,identity_number,phone,valid_from,active)
    values(p_client,p_agreement,btrim(p_name),p_identity_type,btrim(p_identity),nullif(btrim(p_phone),''),current_date,p_active) returning id into result;
  else
    update public.authorized_representatives set agreement_id=p_agreement,full_name=btrim(p_name),identity_type=p_identity_type,
      identity_number=btrim(p_identity),phone=nullif(btrim(p_phone),''),active=p_active where id=p_id and client_id=p_client returning id into result;
    if result is null then raise exception 'Representative not found.'; end if;
  end if;
  perform private.record_audit('AGREEMENT_REPRESENTATIVE_SAVED','REPRESENTATIVE',result,jsonb_build_object('agreement_id',p_agreement,'identity_type',p_identity_type));
  return result;
end;
$$;

create function private.expire_agreement_terms()
returns void language plpgsql security definer set search_path='' as $$
begin
  update public.agreements set status='EXPIRED' where status='ACTIVE' and effective_to<(now() at time zone 'Africa/Addis_Ababa')::date;
  update public.authorized_representatives r set active=false
  from public.agreements a where a.id=r.agreement_id and r.active and (a.status in ('EXPIRED','TERMINATED')
    or a.effective_to<(now() at time zone 'Africa/Addis_Ababa')::date);
end;
$$;
revoke all on function private.expire_agreement_terms() from public,anon,authenticated;

create function private.follow_agreement_authorization()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  if new.status is distinct from old.status or new.effective_to is distinct from old.effective_to then
    update public.authorized_representatives set valid_from=new.effective_from,valid_to=new.effective_to,
      active=case when new.status in ('EXPIRED','TERMINATED') then false else active end where agreement_id=new.id;
  end if;
  return new;
end;
$$;
revoke all on function private.follow_agreement_authorization() from public,anon,authenticated;
create trigger agreement_representative_validity after update on public.agreements
for each row execute function private.follow_agreement_authorization();

revoke all on function public.save_agreement_amendment(uuid,date,text,numeric,text),public.review_agreement_amendment(uuid,boolean,text),
  public.renew_client_agreement(uuid,date,date,text,numeric),
  public.save_agreement_representative(uuid,uuid,uuid,text,text,text,text,boolean) from public,anon;
grant execute on function public.save_agreement_amendment(uuid,date,text,numeric,text),public.review_agreement_amendment(uuid,boolean,text),
  public.renew_client_agreement(uuid,date,date,text,numeric),
  public.save_agreement_representative(uuid,uuid,uuid,text,text,text,text,boolean) to authenticated;

-- Link legacy representatives only when their client has exactly one agreement.
update public.authorized_representatives r set agreement_id=a.id
from public.agreements a where a.client_id=r.client_id
  and (select count(*) from public.agreements candidate where candidate.client_id=r.client_id)=1;

update public.authorized_representatives r set agreement_id=a.id
from public.agreements a where r.agreement_id is null and r.active and a.client_id=r.client_id
  and a.status='ACTIVE' and a.effective_from<=(now() at time zone 'Africa/Addis_Ababa')::date
  and (a.effective_to is null or a.effective_to>=(now() at time zone 'Africa/Addis_Ababa')::date)
  and (select count(*) from public.agreements candidate where candidate.client_id=r.client_id and candidate.status='ACTIVE'
    and candidate.effective_from<=(now() at time zone 'Africa/Addis_Ababa')::date
    and (candidate.effective_to is null or candidate.effective_to>=(now() at time zone 'Africa/Addis_Ababa')::date))=1;

create function private.check_receipt_representative_agreement()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  if exists(select 1 from public.authorized_representatives r where r.id=new.representative_id
    and r.agreement_id is not null and r.agreement_id<>new.agreement_id) then
    raise exception 'The representative must be authorized under the selected agreement.';
  end if;
  return new;
end;
$$;
revoke all on function private.check_receipt_representative_agreement() from public,anon,authenticated;
create trigger receipt_representative_agreement before insert or update of representative_id,agreement_id on public.warehouse_receipts
for each row execute function private.check_receipt_representative_agreement();

create function private.protect_agreement_terms()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  if (new.family_id,new.renewed_from_id,new.created_by) is distinct from (old.family_id,old.renewed_from_id,old.created_by) then
    raise exception 'Agreement lineage and preparer cannot be changed.';
  end if;
  if old.status<>'DRAFT' and (new.client_id,new.agreement_number,new.effective_from,new.effective_to,new.tariff_version,new.default_bag_weight_kg)
    is distinct from (old.client_id,old.agreement_number,old.effective_from,old.effective_to,old.tariff_version,old.default_bag_weight_kg) then
    raise exception 'Use an amendment for price changes or a renewal for a new agreement period.';
  end if;
  if old.status='DRAFT' then
    update public.agreement_versions set effective_from=new.effective_from,tariff_version=new.tariff_version,
      bag_weight_kg=new.default_bag_weight_kg where agreement_id=new.id and revision=1;
  end if;
  return new;
end;
$$;
revoke all on function private.protect_agreement_terms() from public,anon,authenticated;
create trigger agreement_protect_terms before update on public.agreements
for each row execute function private.protect_agreement_terms();

create extension if not exists pg_cron with schema pg_catalog;
select cron.schedule('hayked-agreement-expiry','0 21 * * *','select private.expire_agreement_terms();');
select private.expire_agreement_terms();

create function public.attach_agreement_amendment_document(p_version uuid,p_document_number text)
returns void language plpgsql security definer set search_path='' as $$
declare v public.agreement_versions; a public.agreements; document_id uuid;
begin
  perform private.require_role('system_admin','warehouse_manager');
  select * into v from public.agreement_versions where id=p_version for update;
  if not found or v.status<>'PENDING' then raise exception 'Choose a pending agreement amendment.'; end if;
  select * into a from public.agreements where id=v.agreement_id;
  perform private.assert_operation_client(a.client_id);
  select id into document_id from public.documents where document_number=p_document_number
    and reference_type='AGREEMENT' and reference_id=a.id and created_at>=v.created_at
    and document_type='CLIENT_AGREEMENT_AMENDMENT';
  if document_id is null then raise exception 'Upload this amendment document to its agreement first.'; end if;
  update public.agreement_versions set signed_document_id=document_id where id=v.id;
end;
$$;
revoke all on function public.attach_agreement_amendment_document(uuid,text) from public,anon;
grant execute on function public.attach_agreement_amendment_document(uuid,text) to authenticated;

-- Inline onboarding representatives inherit the agreement created in the same transaction.
do $migration$
declare definition text:=pg_get_functiondef('public.create_client_setup(jsonb,jsonb,jsonb)'::regprocedure);
  columns text:='client_id, full_name, identity_number, phone, valid_from, valid_to, active';
  values_start text:=$marker$v_client_id, trim(v_representative ->> 'fullName'),$marker$;
begin
  if strpos(definition,columns)=0 or strpos(definition,values_start)=0 then
    raise exception 'Inspect client onboarding representative creation before installing agreement links.';
  end if;
  definition:=replace(definition,columns,'client_id, agreement_id, identity_type, full_name, identity_number, phone, valid_from, valid_to, active');
  definition:=replace(definition,values_start,$marker$v_client_id, v_agreement_id, v_representative->>'identityType', trim(v_representative ->> 'fullName'),$marker$);
  definition:=replace(definition,'for v_representative in select value',
    $marker$if jsonb_array_length(coalesce(p_representatives,'[]'::jsonb))>0 and v_agreement_id is null then
      raise exception 'Create the agreement before adding its representatives.';
    end if;
    for v_representative in select value$marker$);
  definition:=replace(definition,'if trim(coalesce(v_representative',
    $marker$if coalesce(v_representative->>'identityType','') not in ('FAYDA','COMPANY_ID') then
      raise exception 'Select Fayda or Company ID for each representative.';
    end if;
    if trim(coalesce(v_representative$marker$);
  execute definition;
end;
$migration$;
