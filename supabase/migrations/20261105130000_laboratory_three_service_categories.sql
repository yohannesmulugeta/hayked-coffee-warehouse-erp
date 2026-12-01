-- Classify laboratory work by ownership and physical sample source.
alter table public.lab_samples drop constraint lab_service_context_check;
alter table public.lab_samples drop constraint lab_samples_service_type_check;

update public.lab_samples s set service_type = case
  when s.service_type = 'INTERNAL' and s.lot_id is not null and
    (s.internal_entity <> 'HAYKED' or not exists (
      select 1 from public.coffee_lots l where l.id = s.lot_id and l.ownership_type = 'HAYKED')) then null
  when s.service_type = 'INTERNAL' then 'COMPANY'
  when s.service_type = 'EXTERNAL' and s.lot_id is not null and exists (
    select 1 from public.coffee_lots l where l.id = s.lot_id
      and l.client_id = s.client_id and l.ownership_type = 'CLIENT') then 'WAREHOUSE_CLIENT'
  when s.service_type = 'EXTERNAL' and s.lot_id is not null then null
  else s.service_type
end
where s.service_type in ('INTERNAL', 'EXTERNAL');

alter table public.lab_samples
  add constraint lab_samples_service_type_check check (service_type in ('COMPANY', 'WAREHOUSE_CLIENT', 'EXTERNAL')),
  add constraint lab_service_context_check check (
    service_type is null or (
      sample_reason is not null and taken_by is not null and taken_at is not null and
      ((service_type = 'COMPANY' and internal_entity is not null and client_id is null
        and request_number is null and sample_reason in ('ARRIVAL', 'PROCESSING', 'STORAGE', 'OTHER')) or
       (service_type = 'WAREHOUSE_CLIENT' and internal_entity is null and client_id is not null
        and lot_id is not null and request_number is not null
        and sample_reason in ('ARRIVAL', 'PROCESSING', 'STORAGE', 'OTHER', 'CLIENT_REQUEST')) or
       (service_type = 'EXTERNAL' and internal_entity is null and client_id is not null
        and lot_id is null and request_number is not null and sample_reason = 'CLIENT_REQUEST'))
    )
  );

create or replace function public.create_lab_service_sample(
  p_service_type text, p_internal_entity text, p_client_id uuid, p_lot_id uuid,
  p_received_on date, p_origin text, p_process text, p_sample_reason text,
  p_taken_by text, p_taken_at timestamptz, p_collection_note text
) returns uuid language plpgsql security definer set search_path = '' as $$
declare v_org uuid; v_id uuid; v_code text; v_request_number text;
begin
  perform private.require_role('system_admin', 'warehouse_manager', 'processing_supervisor', 'quality_manager');
  select organization_id into v_org from public.profiles where id = (select auth.uid()) and active;
  if v_org is null then raise exception 'Your account is not active.'; end if;

  if p_service_type = 'COMPANY' then
    if p_internal_entity not in ('HAYKED', 'SIBU') or p_internal_entity is null or p_client_id is not null
      or p_sample_reason not in ('ARRIVAL', 'PROCESSING', 'STORAGE', 'OTHER') or p_sample_reason is null then
      raise exception 'Choose Hayked or Sibu and a valid company sample reason.';
    end if;
    if p_lot_id is not null and (p_internal_entity <> 'HAYKED' or not exists (
      select 1 from public.coffee_lots l join public.warehouses w on w.id = l.warehouse_id
      where l.id = p_lot_id and w.organization_id = v_org and l.ownership_type = 'HAYKED')) then
      raise exception 'Only a recorded Hayked-owned lot can be linked to company testing.';
    end if;
  elsif p_service_type in ('WAREHOUSE_CLIENT', 'EXTERNAL') then
    if p_internal_entity is not null or not exists (
      select 1 from public.clients c where c.id = p_client_id and c.organization_id = v_org and c.active) then
      raise exception 'Choose an active client in your organization.';
    end if;
    if p_service_type = 'WAREHOUSE_CLIENT' then
      if p_lot_id is null or p_sample_reason not in ('ARRIVAL', 'PROCESSING', 'STORAGE', 'OTHER', 'CLIENT_REQUEST')
        or p_sample_reason is null or not exists (
          select 1 from public.coffee_lots l join public.warehouses w on w.id = l.warehouse_id
          where l.id = p_lot_id and l.client_id = p_client_id and l.ownership_type = 'CLIENT'
            and w.organization_id = v_org) then
        raise exception 'Choose a client-owned warehouse lot and a valid testing reason.';
      end if;
    elsif p_lot_id is not null or p_sample_reason is distinct from 'CLIENT_REQUEST' then
      raise exception 'Independent external samples cannot link to warehouse stock.';
    end if;
    v_request_number := 'LAB-REQ-' || to_char(current_date, 'YYYY') || '-'
      || lpad(nextval('public.lab_request_number_seq'::regclass)::text, 6, '0');
  else
    raise exception 'Choose a laboratory service category.';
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
