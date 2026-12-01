-- Extend laboratory work without changing existing assessments or reports.
alter table public.profiles drop constraint profiles_role_check;
alter table public.profiles add constraint profiles_role_check check (role in (
  'system_admin', 'warehouse_manager', 'warehouse_officer', 'processing_supervisor',
  'quality_manager', 'finance_officer', 'auditor', 'viewer',
  'production_assistant', 'production_assistant_weighbridge'
));

alter table public.lab_samples alter column client_id drop not null;
alter table public.lab_samples
  add column service_type text check (service_type in ('INTERNAL', 'EXTERNAL')),
  add column internal_entity text check (internal_entity in ('HAYKED', 'SIBU')),
  add column request_number text unique,
  add column sample_reason text check (sample_reason in ('ARRIVAL', 'PROCESSING', 'STORAGE', 'OTHER', 'CLIENT_REQUEST')),
  add column taken_by text,
  add column taken_at timestamptz,
  add column collection_note text,
  add constraint lab_service_context_check check (
    service_type is null or (
      sample_reason is not null and taken_by is not null and taken_at is not null and
      ((service_type = 'INTERNAL' and internal_entity is not null and client_id is null
        and request_number is null and sample_reason <> 'CLIENT_REQUEST') or
       (service_type = 'EXTERNAL' and internal_entity is null and client_id is not null
        and request_number is not null and sample_reason = 'CLIENT_REQUEST'))
    )
  );
create sequence public.lab_request_number_seq;
revoke all on sequence public.lab_request_number_seq from public, anon, authenticated;
alter table public.lab_reports add column report_number text unique;
create sequence public.lab_report_number_seq;
revoke all on sequence public.lab_report_number_seq from public, anon, authenticated;

-- The dedicated role can see the reference records needed in the lab, not other modules.
create policy quality_profile_read on public.profiles for select to authenticated
  using (id = (select auth.uid()) and (select private.has_role('quality_manager')));
create policy quality_warehouse_read on public.warehouses for select to authenticated
  using ((select private.has_role('quality_manager')) and organization_id =
    (select organization_id from public.profiles where id = (select auth.uid()) and active));
create policy quality_client_read on public.clients for select to authenticated
  using ((select private.has_role('quality_manager')) and organization_id =
    (select organization_id from public.profiles where id = (select auth.uid()) and active));
create policy quality_lot_read on public.coffee_lots for select to authenticated
  using ((select private.has_role('quality_manager')) and exists (
    select 1 from public.warehouses w join public.profiles p on p.organization_id = w.organization_id
    where w.id = coffee_lots.warehouse_id and p.id = (select auth.uid()) and p.active));
create policy quality_lab_document_read on public.documents for select to authenticated
  using ((select private.has_role('quality_manager')) and reference_type = 'LAB_SAMPLE' and exists (
    select 1 from public.lab_samples s where s.id = documents.reference_id));
create policy quality_lab_document_insert on public.documents for insert to authenticated
  with check ((select private.has_role('quality_manager')) and uploaded_by = (select auth.uid())
    and reference_type = 'LAB_SAMPLE' and document_type = 'LAB_SOURCE_EVIDENCE' and exists (
      select 1 from public.lab_samples s where s.id = documents.reference_id));
create policy quality_lab_storage_read on storage.objects for select to authenticated
  using (bucket_id = 'erp-documents' and (select private.has_role('quality_manager'))
    and exists (select 1 from public.documents d join public.lab_samples s on s.id = d.reference_id
      where d.object_path = name and d.reference_type = 'LAB_SAMPLE'));
create policy quality_lab_storage_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'erp-documents' and (select private.has_role('quality_manager'))
    and owner_id = (select auth.uid())::text and (storage.foldername(name))[1] = (select auth.uid())::text
    and (storage.foldername(name))[2] = 'laboratory');
create policy quality_lab_storage_cleanup on storage.objects for delete to authenticated
  using (bucket_id = 'erp-documents' and (select private.has_role('quality_manager'))
    and owner_id = (select auth.uid())::text and (storage.foldername(name))[1] = (select auth.uid())::text
    and (storage.foldername(name))[2] = 'laboratory');

create function public.create_lab_service_sample(
  p_service_type text, p_internal_entity text, p_client_id uuid, p_lot_id uuid,
  p_received_on date, p_origin text, p_process text, p_sample_reason text,
  p_taken_by text, p_taken_at timestamptz, p_collection_note text
) returns uuid language plpgsql security definer set search_path = '' as $$
declare v_org uuid; v_id uuid; v_code text; v_request_number text;
begin
  perform private.require_role('system_admin', 'warehouse_manager', 'processing_supervisor', 'quality_manager');
  select organization_id into v_org from public.profiles where id = (select auth.uid()) and active;
  if v_org is null then raise exception 'Your account is not active.'; end if;
  if p_service_type = 'INTERNAL' then
    if p_internal_entity not in ('HAYKED', 'SIBU') or p_internal_entity is null or p_client_id is not null
      or p_sample_reason not in ('ARRIVAL', 'PROCESSING', 'STORAGE', 'OTHER') or p_sample_reason is null then
      raise exception 'Choose Hayked or Sibu and a valid internal sample reason.';
    end if;
  elsif p_service_type = 'EXTERNAL' then
    if p_internal_entity is not null or p_sample_reason is distinct from 'CLIENT_REQUEST'
      or not exists (select 1 from public.clients c where c.id = p_client_id
        and c.organization_id = v_org and c.active) then
      raise exception 'Choose an active external client and client request reason.';
    end if;
    v_request_number := 'LAB-REQ-' || to_char(current_date, 'YYYY') || '-'
      || lpad(nextval('public.lab_request_number_seq'::regclass)::text, 6, '0');
  else
    raise exception 'Choose internal or external laboratory service.';
  end if;
  if p_lot_id is not null and not exists (select 1 from public.coffee_lots l
    join public.warehouses w on w.id = l.warehouse_id
    where l.id = p_lot_id and w.organization_id = v_org
      and (p_client_id is null or l.client_id = p_client_id)) then
    raise exception 'The selected warehouse lot does not belong to this service client.';
  end if;
  if p_received_on is null or p_received_on > current_date
    or p_taken_at is null or p_taken_at > now() then
    raise exception 'Choose valid sample receipt and collection dates.';
  end if;
  if char_length(btrim(coalesce(p_origin, ''))) not between 2 and 120
    or p_process not in ('Washed', 'Natural', 'UG') or p_process is null
    or char_length(btrim(coalesce(p_taken_by, ''))) not between 2 and 120
    or char_length(coalesce(p_collection_note, '')) > 2000 then
    raise exception 'Complete valid coffee and sample collection details.';
  end if;
  v_code := 'LAB-' || to_char(current_date, 'YYYY') || '-'
    || lpad(nextval('public.lab_sample_number_seq'::regclass)::text, 6, '0');
  insert into public.lab_samples (organization_id, sample_code, service_type, internal_entity,
    request_number, client_id, lot_id, received_on, origin, process, sample_reason,
    taken_by, taken_at, collection_note, created_by)
  values (v_org, v_code, p_service_type, p_internal_entity, v_request_number, p_client_id,
    p_lot_id, p_received_on, btrim(p_origin), p_process, p_sample_reason,
    btrim(p_taken_by), p_taken_at, nullif(btrim(p_collection_note), ''), (select auth.uid()))
  returning id into v_id;
  perform private.record_audit('LAB_SAMPLE_CREATED', 'LAB_SAMPLE', v_id,
    jsonb_build_object('sample_code', v_code, 'request_number', v_request_number,
      'service_type', p_service_type, 'client_id', p_client_id, 'lot_id', p_lot_id));
  return v_id;
end; $$;
revoke all on function public.create_lab_service_sample(text,text,uuid,uuid,date,text,text,text,text,timestamptz,text) from public, anon;
grant execute on function public.create_lab_service_sample(text,text,uuid,uuid,date,text,text,text,text,timestamptz,text) to authenticated;

-- Preserve existing assessment logic while allowing the dedicated quality role.
create or replace function public.save_lab_sample(p_sample_id uuid, p_results jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare v_sample public.lab_samples;
begin
  perform private.require_role('system_admin', 'warehouse_manager', 'processing_supervisor', 'quality_manager');
  if p_results is null or jsonb_typeof(p_results) <> 'object' then
    raise exception 'Provide the laboratory result fields.';
  end if;
  select s.* into v_sample from public.lab_samples s
    join public.profiles p on p.organization_id = s.organization_id
    where s.id = p_sample_id and p.id = (select auth.uid()) and p.active
    for update of s;
  if not found then raise exception 'Sample not found in your organization.'; end if;
  if v_sample.status <> 'DRAFT' then raise exception 'Only a draft sample can be edited.'; end if;
  update public.lab_samples set
    moisture_percent = nullif(p_results->>'moisturePercent', '')::numeric,
    screen_14_percent = nullif(p_results->>'screen14Percent', '')::numeric,
    shape_make = nullif(btrim(p_results->>'shapeMake'), ''),
    green_odour = nullif(btrim(p_results->>'greenOdour'), ''),
    green_colour = nullif(btrim(p_results->>'greenColour'), ''),
    green_quality = nullif(btrim(p_results->>'greenQuality'), ''),
    green_comment = nullif(btrim(p_results->>'greenComment'), ''),
    cup_cleanliness = nullif(btrim(p_results->>'cupCleanliness'), ''),
    acidity = nullif(btrim(p_results->>'acidity'), ''),
    body = nullif(btrim(p_results->>'body'), ''),
    flavour = nullif(btrim(p_results->>'flavour'), ''),
    cup_overall = nullif(btrim(p_results->>'cupOverall'), ''),
    cup_comment = nullif(btrim(p_results->>'cupComment'), ''),
    green_value = nullif(p_results->>'greenValue', '')::numeric,
    cup_value = nullif(p_results->>'cupValue', '')::numeric,
    total_value = nullif(p_results->>'totalValue', '')::numeric,
    proposed_grade = nullif(btrim(p_results->>'proposedGrade'), ''),
    recommendation = nullif(btrim(p_results->>'recommendation'), ''),
    last_edited_by = (select auth.uid()), updated_at = now()
  where id = p_sample_id;
  perform private.record_audit('LAB_SAMPLE_SAVED', 'LAB_SAMPLE', p_sample_id,
    jsonb_build_object('sample_code', v_sample.sample_code));
end; $$;

create or replace function public.submit_lab_sample(p_sample_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_sample public.lab_samples;
begin
  perform private.require_role('system_admin', 'warehouse_manager', 'processing_supervisor', 'quality_manager');
  select s.* into v_sample from public.lab_samples s
    join public.profiles p on p.organization_id = s.organization_id
    where s.id = p_sample_id and p.id = (select auth.uid()) and p.active
    for update of s;
  if not found then raise exception 'Sample not found in your organization.'; end if;
  if v_sample.status <> 'DRAFT' then raise exception 'Only a draft sample can be submitted.'; end if;
  if v_sample.green_comment is null or v_sample.cup_comment is null
    or v_sample.proposed_grade is null then
    raise exception 'Complete green quality, cup quality, and proposed grade before review.';
  end if;
  update public.lab_samples set status = 'SUBMITTED', submitted_by = (select auth.uid()),
    submitted_at = now(), updated_at = now() where id = p_sample_id;
  perform private.record_audit('LAB_SAMPLE_SUBMITTED', 'LAB_SAMPLE', p_sample_id,
    jsonb_build_object('sample_code', v_sample.sample_code));
end; $$;

create or replace function public.approve_lab_sample(p_sample_id uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_sample public.lab_samples; v_report_id uuid; v_client_name text; v_lot_number text;
  v_reviewer_name text; v_version integer; v_report_number text; v_approved_at timestamptz := now();
begin
  perform private.require_role('system_admin', 'warehouse_manager', 'quality_manager');
  select s.* into v_sample from public.lab_samples s
    join public.profiles p on p.organization_id = s.organization_id
    where s.id = p_sample_id and p.id = (select auth.uid()) and p.active
    for update of s;
  if not found then raise exception 'Sample not found in your organization.'; end if;
  if v_sample.status <> 'SUBMITTED' then raise exception 'Only a submitted sample can be approved.'; end if;
  if v_sample.submitted_by = (select auth.uid()) then
    raise exception 'Another employee must approve this assessment.';
  end if;
  select c.legal_name into v_client_name from public.clients c where c.id = v_sample.client_id;
  select l.lot_number into v_lot_number from public.coffee_lots l where l.id = v_sample.lot_id;
  select p.full_name into v_reviewer_name from public.profiles p where p.id = (select auth.uid());
  v_version := v_sample.report_version + 1;
  v_report_number := 'LAB-RPT-' || to_char(current_date, 'YYYY') || '-'
    || lpad(nextval('public.lab_report_number_seq'::regclass)::text, 6, '0');
  insert into public.lab_reports(sample_id, version, report_number, snapshot, approved_by, approved_at)
  values(p_sample_id, v_version, v_report_number,
    to_jsonb(v_sample) || jsonb_build_object('client_name', v_client_name,
      'lot_number', v_lot_number,
      'reviewer_name', v_reviewer_name, 'approved_at', v_approved_at,
      'report_number', v_report_number),
    (select auth.uid()), v_approved_at)
  returning id into v_report_id;
  update public.lab_samples set status = 'APPROVED', report_version = v_version,
    updated_at = now() where id = p_sample_id;
  perform private.record_audit('LAB_REPORT_APPROVED', 'LAB_SAMPLE', p_sample_id,
    jsonb_build_object('sample_code', v_sample.sample_code, 'version', v_version,
      'report_id', v_report_id));
  return v_report_id;
end; $$;

create or replace function public.reopen_lab_sample(p_sample_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_sample public.lab_samples;
begin
  perform private.require_role('system_admin', 'warehouse_manager', 'quality_manager');
  select s.* into v_sample from public.lab_samples s
    join public.profiles p on p.organization_id = s.organization_id
    where s.id = p_sample_id and p.id = (select auth.uid()) and p.active
    for update of s;
  if not found then raise exception 'Sample not found in your organization.'; end if;
  if v_sample.status <> 'APPROVED' then raise exception 'Only an approved sample can be revised.'; end if;
  update public.lab_samples set status = 'DRAFT', submitted_by = null,
    submitted_at = null, updated_at = now() where id = p_sample_id;
  perform private.record_audit('LAB_SAMPLE_REOPENED', 'LAB_SAMPLE', p_sample_id,
    jsonb_build_object('previous_report_version', v_sample.report_version));
end; $$;


create or replace function public.update_admin_profile(p_profile_id uuid, p_role text, p_active boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_profile public.profiles;
  v_active_admins integer;
begin
  perform private.require_role('system_admin');
  if p_role not in ('system_admin', 'warehouse_manager', 'warehouse_officer', 'processing_supervisor', 'quality_manager', 'finance_officer', 'auditor', 'viewer') then
    raise exception 'Unsupported user role.';
  end if;
  select * into v_profile from public.profiles where id = p_profile_id for update;
  if not found then raise exception 'User profile not found.'; end if;
  if p_profile_id = (select auth.uid()) and (not p_active or p_role <> 'system_admin') then
    raise exception 'You cannot remove your own system administrator access.';
  end if;
  if v_profile.role = 'system_admin' and v_profile.active and (not p_active or p_role <> 'system_admin') then
    select count(*) into v_active_admins from public.profiles where role = 'system_admin' and active and id <> p_profile_id;
    if v_active_admins = 0 then raise exception 'At least one active system administrator is required.'; end if;
  end if;
  update public.profiles set role = p_role, active = p_active where id = p_profile_id;
  perform private.record_audit('USER_ACCESS_UPDATED', 'PROFILE', p_profile_id,
    jsonb_build_object('previous_role', v_profile.role, 'role', p_role, 'active', p_active));
  return jsonb_build_object('id', p_profile_id, 'role', p_role, 'active', p_active);
end;
$$;


create or replace function public.next_erp_number(
  document_type text,
  warehouse_code text default 'GEL',
  calendar_year integer default extract(year from current_date)::integer
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  organization public.organizations;
  warehouse public.warehouses;
  next_value bigint;
  prefix text;
  sequence_scope text;
begin
  if document_type = 'DOCUMENT' then
    perform private.require_role('system_admin', 'warehouse_manager', 'warehouse_officer', 'processing_supervisor', 'finance_officer', 'quality_manager');
  else
    perform private.require_role('system_admin', 'warehouse_manager', 'warehouse_officer', 'processing_supervisor', 'finance_officer');
  end if;
  if document_type not in ('GRN', 'PROCESSING_REQUEST', 'PROCESSING_ORDER',
    'PROCESSING_INTAKE', 'PROCESSING_COMPLETION', 'DISPATCH', 'INVOICE',
    'PAYMENT', 'DOCUMENT', 'LABOUR', 'ECX_CHECK', 'ARREARS') then
    raise exception 'Unsupported document number type';
  end if;
  if calendar_year < 2000 or calendar_year > 2200 then
    raise exception 'Invalid document year';
  end if;

  select organization_row.* into organization
  from public.organizations organization_row
  join public.profiles profile on profile.organization_id = organization_row.id
  where profile.id = (select auth.uid());
  if not found then raise exception 'User organization not found'; end if;

  select warehouse_row.* into warehouse
  from public.warehouses warehouse_row
  where warehouse_row.organization_id = organization.id
    and warehouse_row.code = warehouse_code and warehouse_row.active;
  if not found then raise exception 'Active warehouse not found'; end if;

  sequence_scope := organization.id || '|' || warehouse.id || '|' || document_type || '|' || calendar_year;
  insert into public.number_sequences (
    scope_key, organization_id, warehouse_id, document_type, calendar_year, last_value
  ) values (
    sequence_scope, organization.id, warehouse.id, document_type, calendar_year, 1
  )
  on conflict (scope_key) do update
    set last_value = public.number_sequences.last_value + 1, updated_at = now()
  returning last_value into next_value;

  prefix := case document_type
    when 'PROCESSING_REQUEST' then 'PR'
    when 'PROCESSING_ORDER' then 'PO'
    when 'PROCESSING_INTAKE' then 'PI'
    when 'PROCESSING_COMPLETION' then 'PC'
    when 'PAYMENT' then 'PAY'
    when 'DOCUMENT' then 'DOC'
    when 'LABOUR' then 'LAB'
    when 'ECX_CHECK' then 'ECX'
    when 'ARREARS' then 'ARR'
    else document_type
  end;
  return prefix || '-' || warehouse.code || '-' || calendar_year || '-' || lpad(next_value::text, 4, '0');
end;
$$;

