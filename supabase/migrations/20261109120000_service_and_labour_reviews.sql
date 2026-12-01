-- Work is recorded once. Worker settlement and client invoicing are separate ledgers.
alter table public.labour_records
 add column approval_status text not null default 'LEGACY_POSTED'
   check (approval_status in ('LEGACY_POSTED','PENDING','APPROVED','RETURNED','REJECTED')),
 add column approved_by uuid references public.profiles(id),
 add column approved_at timestamptz,
 add column review_note text;

create table public.labour_payments (
 id uuid primary key default gen_random_uuid(),
 labour_id uuid not null references public.labour_records(id),
 amount_etb numeric(16,2) not null check(amount_etb>0),
 payee text not null check(length(btrim(payee))>1),
 payment_reference text not null check(length(btrim(payment_reference))>2),
 paid_on date not null,
 recorded_by uuid not null references public.profiles(id),
 organization_id uuid not null references public.organizations(id),
 created_at timestamptz not null default now(),
 unique(organization_id,payment_reference)
);
alter table public.labour_payments enable row level security;
create policy labour_payments_finance_read on public.labour_payments for select to authenticated
 using(organization_id=(select organization_id from public.profiles where id=(select auth.uid()))
 and (select private.has_role('system_admin','finance_officer','auditor')));
revoke all on public.labour_payments from public,anon,authenticated;
grant select on public.labour_payments to authenticated;

create table public.service_catalogue (
 code text primary key,
 name text not null,
 section text not null,
 source_reference text,
 active boolean not null default true
);
alter table public.service_catalogue enable row level security;
create policy service_catalogue_read on public.service_catalogue for select to authenticated using(true);
revoke all on public.service_catalogue from public,anon,authenticated;
grant select on public.service_catalogue to authenticated;

create table public.service_jobs (
 id uuid primary key default gen_random_uuid(),
 job_number text not null unique,
 client_id uuid not null references public.clients(id),
 catalogue_code text not null references public.service_catalogue(code),
 processing_order_id uuid references public.processing_orders(id),
 description text not null check(length(btrim(description))>=3),
 requested_quantity numeric(16,3) not null check(requested_quantity>0),
 actual_quantity numeric(16,3) check(actual_quantity>0),
 unit_label text not null check(length(btrim(unit_label))>0),
 requested_on date not null,
 completed_on date,
 evidence_reference text,
 status text not null check(status in ('REQUESTED','APPROVED','RETURNED','COMPLETION_SUBMITTED','COMPLETED','REJECTED')),
 billing_disposition text not null default 'UNDECIDED' check(billing_disposition in ('UNDECIDED','SEPARATE','INCLUDED')),
 billing_reason text,
 service_rate_id uuid references public.service_rate_catalog(id),
 manual_service_id uuid unique references public.manual_service_records(id),
 created_by uuid not null references public.profiles(id),
 request_approved_by uuid references public.profiles(id),
 request_approved_at timestamptz,
 completed_by uuid references public.profiles(id),
 completion_approved_by uuid references public.profiles(id),
 completion_approved_at timestamptz,
 review_note text,
 created_at timestamptz not null default now(),
 check(completed_on is null or completed_on>=requested_on)
);
alter table public.service_jobs enable row level security;
create policy service_jobs_org_read on public.service_jobs for select to authenticated using(exists(
 select 1 from public.clients c join public.profiles p on p.organization_id=c.organization_id
 where c.id=client_id and p.id=(select auth.uid()) and p.active));
revoke all on public.service_jobs from public,anon,authenticated;
grant select on public.service_jobs to authenticated;

create function public.record_labour_payment(p_labour_id uuid,p_amount numeric,p_payee text,p_reference text,p_paid_on date)
returns uuid language plpgsql security definer set search_path='' as $$
declare l public.labour_records; paid numeric; payment_id uuid;
begin
 perform private.require_role('system_admin','finance_officer');
 select * into l from public.labour_records where id=p_labour_id for update;
 if not found then raise exception 'Labor activity not found.'; end if;
 perform private.assert_operation_client(l.client_id);
 if l.approval_status not in ('APPROVED','LEGACY_POSTED') then raise exception 'Approve the labor activity before paying workers.'; end if;
 if p_amount is null or p_amount<=0 or p_amount::text in ('NaN','Infinity','-Infinity') or p_paid_on is null or p_paid_on>current_date then raise exception 'Enter a valid payment amount and date.'; end if;
 select coalesce(sum(amount_etb),0) into paid from public.labour_payments where labour_id=l.id;
 if paid+round(p_amount,2)>l.internal_cost_etb then raise exception 'Payment exceeds the unpaid worker cost.'; end if;
 insert into public.labour_payments(labour_id,amount_etb,payee,payment_reference,paid_on,recorded_by,organization_id)
 select l.id,round(p_amount,2),btrim(p_payee),btrim(p_reference),p_paid_on,p.id,p.organization_id
 from public.profiles p where p.id=(select auth.uid()) returning id into payment_id;
 perform private.record_operation_event('LABOUR',l.id,'WORKER_PAYMENT',jsonb_build_object('payment_id',payment_id,'amount_etb',round(p_amount,2),'reference',p_reference));
 return payment_id;
end; $$;
revoke all on function public.record_labour_payment(uuid,numeric,text,text,date) from public,anon;
grant execute on function public.record_labour_payment(uuid,numeric,text,text,date) to authenticated;

create function public.save_service_job(p_details jsonb,p_id uuid default null)
returns uuid language plpgsql security definer set search_path='' as $$
declare j public.service_jobs; client uuid:=(p_details->>'clientId')::uuid; job_id uuid; qty numeric;
begin
 perform private.require_role('system_admin','warehouse_manager','warehouse_officer','processing_supervisor');
 perform private.assert_operation_client(client);
 qty:=(p_details->>'quantity')::numeric;
 if qty is null or qty<=0 or qty::text in ('NaN','Infinity','-Infinity') then raise exception 'Enter a positive service quantity.'; end if;
 if not exists(select 1 from public.clients where id=client and active) then raise exception 'Choose an active client.'; end if;
 if not exists(select 1 from public.service_catalogue where code=p_details->>'catalogueCode' and active) then raise exception 'Choose a registered service.'; end if;
 if p_details->>'processingOrderId' is not null and not exists(select 1 from public.processing_orders where id=(p_details->>'processingOrderId')::uuid and client_id=client) then raise exception 'The processing order must belong to this client.'; end if;
 if p_id is not null then
   select * into j from public.service_jobs where id=p_id for update;
   if not found or j.created_by<>(select auth.uid()) or j.status<>'RETURNED' or j.request_approved_by is not null then raise exception 'Only the original recorder can correct a returned request.'; end if;
   update public.service_jobs set client_id=client,catalogue_code=p_details->>'catalogueCode',description=btrim(p_details->>'description'),requested_quantity=qty,
     unit_label=btrim(p_details->>'unit'),requested_on=(p_details->>'date')::date,processing_order_id=(p_details->>'processingOrderId')::uuid,status='REQUESTED' where id=p_id;
   job_id:=p_id;
 else
   insert into public.service_jobs(job_number,client_id,catalogue_code,processing_order_id,description,requested_quantity,unit_label,requested_on,status,created_by)
   values(replace(public.next_erp_number('DOCUMENT'),'DOC-','SVC-'),client,p_details->>'catalogueCode',(p_details->>'processingOrderId')::uuid,
     btrim(p_details->>'description'),qty,btrim(p_details->>'unit'),(p_details->>'date')::date,'REQUESTED',(select auth.uid())) returning id into job_id;
 end if;
 perform private.record_operation_event('SERVICE',job_id,'REQUESTED',public.operation_record_context('SERVICE',job_id));
 return job_id;
end; $$;

create function public.complete_service_job(p_id uuid,p_quantity numeric,p_date date,p_evidence text)
returns void language plpgsql security definer set search_path='' as $$
declare j public.service_jobs;
begin
 perform private.require_role('system_admin','warehouse_manager','warehouse_officer','processing_supervisor');
 select * into j from public.service_jobs where id=p_id for update;
 if not found then raise exception 'Service request not found.'; end if;
 perform private.assert_operation_client(j.client_id);
 if j.status not in ('APPROVED','RETURNED') or j.request_approved_by is null then raise exception 'Approve the request before recording completed work.'; end if;
 if p_quantity is null or p_quantity<=0 or p_quantity::text in ('NaN','Infinity','-Infinity') or p_date is null or p_date>current_date or p_date<j.requested_on or length(btrim(coalesce(p_evidence,'')))<3 then raise exception 'Enter the actual quantity, completion date and work evidence reference.'; end if;
 update public.service_jobs set actual_quantity=p_quantity,completed_on=p_date,evidence_reference=btrim(p_evidence),completed_by=(select auth.uid()),status='COMPLETION_SUBMITTED' where id=p_id;
 perform private.record_operation_event('SERVICE',p_id,'COMPLETION_SUBMITTED',public.operation_record_context('SERVICE',p_id));
end; $$;
revoke all on function public.save_service_job(jsonb,uuid),public.complete_service_job(uuid,numeric,date,text) from public,anon;
grant execute on function public.save_service_job(jsonb,uuid),public.complete_service_job(uuid,numeric,date,text) to authenticated;

-- Catalogue names from the supplied register; billing units and prices remain agreement-controlled.
insert into public.service_catalogue(code,name,section,source_reference) values
 ('13.1.1','Washed coffee - Grade 1','Standard machine processing','Register page 3'),
 ('13.1.2','Washed coffee - Grade 2','Standard machine processing','Register page 3'),
 ('13.1.3','Unwashed / natural coffee - Grade 1','Standard machine processing','Register page 3'),
 ('13.1.4','Unwashed / natural coffee - Grade 2','Standard machine processing','Register page 3'),
 ('13.1.5','Unwashed / natural coffee - Grade 3','Standard machine processing','Register page 3'),
 ('13.1.6','Unwashed / natural coffee - Grade 4','Standard machine processing','Register page 3'),
 ('13.1.7','Unwashed / natural coffee - Grade 5','Standard machine processing','Register page 3'),
 ('13.1.8','Reject / by-product coffee - Grade 1','Standard machine processing','Register page 3'),
 ('13.1.9','Reject / by-product coffee - Grade 2','Standard machine processing','Register page 4'),
 ('13.1.10','Reject / by-product coffee - Grade 3','Standard machine processing','Register page 4'),
 ('13.1.11','Reject / by-product coffee - Grade 4','Standard machine processing','Register page 4'),
 ('13.1.12','Reject / by-product coffee - Grade 5','Standard machine processing','Register page 4'),
 ('13.1.13','UG coffee - main-line category','Standard machine processing','Register page 4'),
 ('13.15','C-grade coffee on the main line','Standard machine processing','Register page 4'),
 ('13.2','Special preparation - washed coffee','Special processing and packing','Register page 5'),
 ('13.3','Special preparation - unwashed / Qishir coffee','Special processing and packing','Register page 5'),
 ('13.4','UG unpicked mixed coffee preparation','Special processing and packing','Register page 5'),
 ('13.5 A','Reprocessing after an ECTA quality rejection','Special processing and packing','Register page 5'),
 ('13.5 B','Client-requested reprocessing before inspection','Special processing and packing','Register page 5'),
 ('13.8','Double-bag / GrainPro or EcoTact preparation','Special processing and packing','Register page 5'),
 ('13.9','Additional processing or belt picking','Special processing and packing','Register page 5'),
 ('13.10','Machine blending after quality picking','Special processing and packing','Register page 5'),
 ('13.11','Manual blending after quality picking','Special processing and packing','Register page 5'),
 ('13.12','Blending coffee not processed on the main line','Special processing and packing','Register page 6'),
 ('13.14','Certified-coffee processing / handling','Special processing and packing','Register page 6'),
 ('13.16','Gravity-line preparation or grade improvement','Special processing and packing','Register page 6'),
 ('13.17','Carton packing','Special processing and packing','Register page 6'),
 ('13.18','Vacuum packing','Special processing and packing','Register page 6'),
 ('13.20 A','Air-blower bulk loading - 20-ft container','Special processing and packing','Register page 6'),
 ('13.20 B','Air-blower bulk loading - 40-ft container','Special processing and packing','Register page 6'),
 ('13.21','Sabiya preparation for Sudan-bound coffee','Special processing and packing','Register page 6'),
 ('14','Storage-only coffee','Warehousing and storage','Register page 7'),
 ('15','Raw coffee awaiting export processing','Warehousing and storage','Register page 7'),
 ('16','Empty jute-bag storage','Warehousing and storage','Register page 7'),
 ('16.4','Conditional empty-bag exception charge','Warehousing and storage','Register page CamScanner p9'),
 ('17.1-17.3','Processed clean export coffee storage','Warehousing and storage','Register page 7'),
 ('17.4','Grade-improved coffee storage','Warehousing and storage','Register page 7'),
 ('18','Reject / by-product coffee storage','Warehousing and storage','Register page 7'),
 ('19.1.1','Unloading and stacking incoming coffee','Labour and handling','Register page 8'),
 ('19.1.2','Loading processed export coffee','Labour and handling','Register page 8'),
 ('19.1.3','Rebagging processed coffee and stacking','Labour and handling','Register page 8'),
 ('19.1.4','Feeding coffee into the processing hopper','Labour and handling','Register page 8'),
 ('19.1.5','Internal coffee transfer and stacking','Labour and handling','Register page 8'),
 ('19.1.6','Collecting and stacking processed coffee','Labour and handling','Register page 8'),
 ('19.1.7','Removing, weighing and stacking reject coffee','Labour and handling','Register page 8'),
 ('19.1.8','Preparing, weighing and stacking Sabiya rejects','Labour and handling','Register page 8'),
 ('19.1.9','Sewing and loading Sabiya coffee','Labour and handling','Register page 8'),
 ('19.1.10','Rebagging, weighing and stacking reject coffee','Labour and handling','Register page 8'),
 ('19.1.11','Rebagging 60-kg bags into 85-kg bags','Labour and handling','Register page 8'),
 ('19.1.12','Taking wet coffee out for sun-drying and restacking','Labour and handling','Register page 9'),
 ('19.1.13','Turning coffee during sun-drying','Labour and handling','Register page 9'),
 ('19.1.14','Feeding coffee into the bulk-loading hopper','Labour and handling','Register page 9'),
 ('19.1.15','Loading empty jute bags','Labour and handling','Register page 9'),
 ('19.1.16','Unloading and stacking empty jute bags','Labour and handling','Register page 9'),
 ('19.1.17','Unloading GrainPro cartons','Labour and handling','Register page 9'),
 ('19.1.18','Loading GrainPro cartons','Labour and handling','Register page 9'),
 ('19.1.19','Inserting and tying GrainPro liners','Labour and handling','Register page 9'),
 ('19.1.20','Lining a container with Kraft paper','Labour and handling','Register page 9'),
 ('19.1.21','Manual-scale weighing','Labour and handling','Register page 9'),
 ('19.1.22','Cleaning the processing machine','Labour and handling','Register page 9'),
 ('19.1.23','Tying or sewing and stacking empty jute bundles','Labour and handling','Register page 9'),
 ('19.1.24','Hand-sewing coffee bags','Labour and handling','Register page 9'),
 ('19.1.25','Tying or sticking a bag label','Labour and handling','Register page 10'),
 ('19.1.26','Sewing a bag label','Labour and handling','Register page 10'),
 ('19.1.27','Moving coffee by trolley / handcart','Labour and handling','Register page 10'),
 ('19.1.28','Taking empty jute bags to Warehouse 4','Labour and handling','Register page 10'),
 ('19.1.29','Bagging loose or spilled coffee','Labour and handling','Register page 10'),
 ('19.1.30','Sewing and stacking rejects in Warehouse 3','Labour and handling','Register page 10'),
 ('19.1.31','Moving coffee from Warehouse 3 to the silo','Labour and handling','Register page 10'),
 ('19.1.32','Double-bagging, sewing and stacking','Labour and handling','Register page 10'),
 ('19.1.33','Sewing with un-dyed sisal twine','Labour and handling','Register page 10'),
 ('19.1.34','Sewing with colored sisal twine','Labour and handling','Register page 10'),
 ('19.1.35','Unstacking for additional printing','Labour and handling','Register page 10'),
 ('19.1.36','Portioning coffee and packing it in cartons','Labour and handling','Register page 10'),
 ('19.1.37','Moving coffee to the picking belt','Labour and handling','Register page 11'),
 ('19.1.38','Opening and re-sewing with sisal twine','Labour and handling','Register page 11'),
 ('19.1.39','Changing packed coffee into double bags','Labour and handling','Register page 11'),
 ('19.1.40','Sewing double-bagged coffee','Labour and handling','Register page 11'),
 ('19.1.41','Securing a bulk-container inner lining','Labour and handling','Register page 11'),
 ('19.2','Jute-bag printing','Bag printing','Register page 12'),
 ('4, 10-11','Receiving client-supplied packaging materials','Additional contract activities','Register page 13'),
 ('4.7','Quality sample request and coordination','Additional contract activities','Register page 13'),
 ('4.5-4.6, 22','Dispatch and goods-release coordination','Additional contract activities','Register page 13'),
 ('23.2','Generator-supported processing','Additional contract activities','Register page 13');

create or replace function public.post_labour_entry(
  p_client_id uuid,
  p_work_date date,
  p_activity text,
  p_quantity numeric,
  p_unit_label text,
  p_internal_cost_etb numeric,
  p_lot_id uuid default null,
  p_processing_order_id uuid default null,
  p_dispatch_id uuid default null,
  p_note text default null,
  p_external_reference text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_setting public.labour_charge_settings;
  v_labour public.labour_records;
  v_service public.service_events;
begin
  perform private.require_role('system_admin', 'warehouse_manager', 'warehouse_officer', 'processing_supervisor');
  perform private.assert_operation_client(p_client_id);
  if not exists (select 1 from public.clients where id = p_client_id and active) then raise exception 'Active labour client not found.'; end if;
  if p_work_date is null or p_work_date > current_date then raise exception 'Labour date must be today or earlier.'; end if;
  if nullif(btrim(p_activity), '') is null or p_quantity <= 0 or nullif(btrim(p_unit_label), '') is null then raise exception 'Labour activity, quantity, and unit are required.'; end if;
  if p_internal_cost_etb < 0 then raise exception 'Internal labour cost cannot be negative.'; end if;
  if p_lot_id is not null and not exists (select 1 from public.coffee_lots where id = p_lot_id and client_id = p_client_id) then raise exception 'Selected labour lot does not belong to the client.'; end if;
  if p_processing_order_id is not null and not exists (select 1 from public.processing_orders where id = p_processing_order_id and client_id = p_client_id) then raise exception 'Selected processing order does not belong to the client.'; end if;
  if p_dispatch_id is not null and not exists (select 1 from public.dispatch_orders where id = p_dispatch_id and client_id = p_client_id) then raise exception 'Selected dispatch does not belong to the client.'; end if;

  select * into v_setting from public.labour_charge_settings
  where active and p_work_date >= effective_from and (effective_to is null or p_work_date <= effective_to)
  order by effective_from desc limit 1;
  if not found then raise exception 'No active labour charge addition is configured for this date.'; end if;

  insert into public.labour_records (
    labour_number, work_date, client_id, lot_id, processing_order_id, dispatch_id,
    approval_status, activity, quantity, unit_label, internal_cost_etb, charge_addition_etb,
    client_charge_etb, note, external_reference, created_by
  ) values (
    public.next_erp_number('LABOUR', 'GEL', extract(year from p_work_date)::integer),
    p_work_date, p_client_id, p_lot_id, p_processing_order_id, p_dispatch_id,
    'PENDING', btrim(p_activity), p_quantity, btrim(p_unit_label), round(p_internal_cost_etb, 2),
    v_setting.fixed_addition_etb, round(p_internal_cost_etb + v_setting.fixed_addition_etb, 2),
    nullif(btrim(p_note), ''), nullif(btrim(p_external_reference), ''), (select auth.uid())
  ) returning * into v_labour;

  perform private.record_operation_event('LABOUR',v_labour.id,'SUBMITTED',public.operation_record_context('LABOUR',v_labour.id));
  perform private.record_audit('LABOUR_RECORDED', 'LABOUR_RECORD', v_labour.id,
    jsonb_build_object('labour_number', v_labour.labour_number, 'client_charge_etb', v_labour.client_charge_etb));
  return jsonb_build_object(
    'id', v_labour.id, 'labour_number', v_labour.labour_number,
    'internal_cost_etb', v_labour.internal_cost_etb,
    'charge_addition_etb', v_labour.charge_addition_etb,
    'client_charge_etb', v_labour.client_charge_etb,
    'service_event_id', v_service.id
  );
end;
$$;

revoke all on function public.post_labour_entry(uuid,date,text,numeric,text,numeric,uuid,uuid,uuid,text,text) from public,anon;
grant execute on function public.post_labour_entry(uuid,date,text,numeric,text,numeric,uuid,uuid,uuid,text,text) to authenticated;

create or replace function private.materialize_service_job(
  p_client_id uuid,
  p_service_code text,
  p_service_date date,
  p_description text,
  p_quantity numeric,
  p_unit_label text,
  p_unit_price numeric,
  p_approved_by uuid,
  p_processing_order_id uuid default null,
  p_evidence_reference text default null,
  p_note text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order public.processing_orders;
  v_event public.service_events;
  v_record public.manual_service_records;
  v_rate public.service_rate_catalog;
  v_tariff public.tariff_versions;
  v_total numeric(16,2);
  v_agreement public.agreements;
begin

  if p_service_code not in ('PROCESSING', 'HULLING', 'CLEANING', 'TRANSPORT', 'OTHER', 'LABOUR', 'LOADING', 'UNLOADING', 'WEIGHING', 'BAG_PRINTING', 'PACKING', 'VACUUM_PACKING', 'CONTAINER_HANDLING', 'GENERATOR', 'CERTIFICATION') then
    raise exception 'Choose a supported manual service.';
  end if;
  if p_service_date > current_date then raise exception 'Service date cannot be in the future.'; end if;
  if char_length(btrim(coalesce(p_description, ''))) < 3 then raise exception 'Service description is required.'; end if;
  if p_quantity is null or p_quantity <= 0 or p_quantity::text='NaN' then raise exception 'Quantity must be positive.'; end if;
  if nullif(btrim(p_unit_label), '') is null then raise exception 'Service unit is required.'; end if;
  -- Called only by the locked, approved service-job workflow below.

  if not exists (
    select 1 from public.clients client
    join public.profiles recorder on recorder.id = (select auth.uid())
    where client.id = p_client_id and client.active
      and client.organization_id = recorder.organization_id
  ) then
    raise exception 'Choose an active client in your organization.';
  end if;

  perform 1
  from public.profiles profile
  join public.profiles recorder on recorder.id = (select auth.uid())
  where profile.id = p_approved_by and profile.active
    and profile.organization_id = recorder.organization_id
    and profile.role=any((select reviewer_roles from public.operation_review_policy where kind='SERVICE_COMPLETION'));
  if not found then raise exception 'Choose an active independent approver.'; end if;

  if p_processing_order_id is not null then
    select a.* into v_agreement from public.processing_orders p
      join public.coffee_lots l on l.id=p.lot_id
      join public.warehouse_receipts r on r.id=l.receipt_id
      join public.agreements a on a.id=r.agreement_id
      where p.id=p_processing_order_id and p.client_id=p_client_id;
  else
    select * into v_agreement from public.agreements
      where client_id=p_client_id and status in ('ACTIVE','EXPIRED')
      and effective_from<=p_service_date and (effective_to is null or effective_to>=p_service_date)
      order by effective_from desc,created_at desc limit 1;
  end if;
  if v_agreement.id is null then raise exception 'Choose a service date covered by the client agreement.'; end if;
  select rate.* into v_rate
  from public.service_rate_catalog rate
  join public.tariff_versions tariff on tariff.id = rate.tariff_version_id
  where tariff.version_code = v_agreement.tariff_version
    and rate.service_code = p_service_code
    and lower(rate.unit_label) = lower(btrim(p_unit_label))
    and rate.active and tariff.active
    and p_service_date >= rate.effective_from
    and (rate.effective_to is null or p_service_date <= rate.effective_to)
    and p_service_date >= tariff.effective_from

    and tariff.verified_by_1 is not null
    and tariff.verified_by_2 is not null
    and tariff.verified_by_1 <> tariff.verified_by_2
  order by rate.effective_from desc
  limit 1;
  if not found then
    raise exception 'No independently verified catalog rate exists for this service, unit, and date.';
  end if;
  select * into v_tariff
  from public.tariff_versions
  where id = v_rate.tariff_version_id;
  if abs(coalesce(p_unit_price, -1) - v_rate.unit_price) > 0.001 then
    raise exception 'The entered rate does not match the approved catalog rate of ETB %.', v_rate.unit_price;
  end if;

  if p_processing_order_id is not null then
    select processing.* into v_order from public.processing_orders processing
    where processing.id = p_processing_order_id and processing.client_id = p_client_id;
    if not found then raise exception 'Processing order does not belong to the selected client.'; end if;
    if v_order.status <> 'POSTED' then raise exception 'Only a completed processing order can be charged.'; end if;
  elsif p_service_code in ('PROCESSING', 'HULLING', 'CLEANING') then
    raise exception 'Processing, hulling, and cleaning services require a completed processing order.';
  end if;

  v_total := round(p_quantity * v_rate.unit_price, 2);
  insert into public.service_events (
    client_id, lot_id, service_type, description, quantity, unit_price,
    total_amount, reference_id, status, service_date, unit_label, reference_type, tariff_version
  ) values (
    p_client_id, case when p_processing_order_id is null then null else v_order.lot_id end,
    p_service_code, btrim(p_description), p_quantity, v_rate.unit_price, v_total,
    p_processing_order_id, 'UNBILLED', p_service_date, v_rate.unit_label,
    case when p_processing_order_id is null then 'MANUAL_SERVICE' else 'PROCESSING_ORDER' end, v_tariff.version_code
  ) returning * into v_event;

  insert into public.manual_service_records (
    service_number, client_id, processing_order_id, service_code, service_date,
    description, quantity, unit_label, unit_price, total_amount, approved_by,
    evidence_reference, note, service_event_id, service_rate_id, recorded_by
  ) values (
    'SVC-' || to_char(clock_timestamp(), 'YYYYMMDDHH24MISSMS'), p_client_id,
    p_processing_order_id, p_service_code, p_service_date, btrim(p_description),
    p_quantity, v_rate.unit_label, v_rate.unit_price, v_total, p_approved_by,
    nullif(btrim(p_evidence_reference), ''), nullif(btrim(p_note), ''),
    v_event.id, v_rate.id, (select auth.uid())
  ) returning * into v_record;

  perform private.record_audit(
    'MANUAL_SERVICE_RECORDED', 'MANUAL_SERVICE', v_record.id,
    jsonb_build_object(
      'service_number', v_record.service_number,
      'service_event_id', v_event.id,
      'service_code', p_service_code,
      'processing_order_id', p_processing_order_id,
      'service_rate_id', v_rate.id,
      'tariff_version', v_tariff.version_code,
      'unit_price', v_rate.unit_price,
      'total_amount', v_total,
      'approved_by', p_approved_by,
      'automatic', false
    )
  );
  return jsonb_build_object(
    'id', v_record.id,
    'service_number', v_record.service_number,
    'service_event_id', v_event.id,
    'service_rate_id', v_rate.id,
    'total_amount', v_total
  );
end;
$$;
revoke all on function private.materialize_service_job(uuid,text,date,text,numeric,text,numeric,uuid,uuid,text,text) from public,anon,authenticated;

revoke execute on function public.post_manual_service_record(uuid,text,date,text,numeric,text,numeric,uuid,uuid,text,text) from authenticated;

create function public.set_service_billing(p_id uuid,p_disposition text,p_rate_id uuid,p_reason text)
returns void language plpgsql security definer set search_path='' as $$
declare j public.service_jobs; r public.service_rate_catalog; result jsonb;
begin
 select * into j from public.service_jobs where id=p_id for update;
 if not found then raise exception 'Service job not found.'; end if;
 perform private.assert_operation_client(j.client_id);
 if j.manual_service_id is not null then raise exception 'This service is already charged.'; end if;
 if not private.can_review_operation('SERVICE_COMPLETION',j.created_by,j.completed_by)
   and not private.has_role('system_admin','finance_officer') then raise exception 'Only the service reviewer or Finance can set billing.'; end if;
 if j.status not in ('COMPLETION_SUBMITTED','COMPLETED') then raise exception 'Record completion before selecting billing.'; end if;
 if p_disposition not in ('SEPARATE','INCLUDED') or length(btrim(coalesce(p_reason,'')))<5 then raise exception 'Select billing treatment and record the agreement reference or inclusion reason.'; end if;
 if p_disposition='SEPARATE' then
   select * into r from public.service_rate_catalog where id=p_rate_id and active;
   if not found or lower(r.unit_label)<>lower(j.unit_label) then raise exception 'Select a verified service rate matching the recorded unit.'; end if;
 end if;
 update public.service_jobs set billing_disposition=p_disposition,service_rate_id=case when p_disposition='SEPARATE' then r.id end,billing_reason=btrim(p_reason) where id=j.id;
 if j.status='COMPLETED' and p_disposition='SEPARATE' then
   result:=private.materialize_service_job(j.client_id,r.service_code,j.completed_on,j.description,j.actual_quantity,j.unit_label,r.unit_price,
     j.completion_approved_by,j.processing_order_id,j.evidence_reference,p_reason);
   update public.service_jobs set manual_service_id=(result->>'id')::uuid where id=j.id;
 end if;
 perform private.record_operation_event('SERVICE',j.id,'BILLING_RECORDED',public.operation_record_context('SERVICE',j.id),p_reason);
end; $$;
revoke all on function public.set_service_billing(uuid,text,uuid,text) from public,anon;
grant execute on function public.set_service_billing(uuid,text,uuid,text) to authenticated;

create function private.review_work_charge(p_kind text,p_id uuid,p_decision text,p_note text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare l public.labour_records; j public.service_jobs; r public.service_rate_catalog; event_id uuid; result jsonb;
begin
 if p_kind='LABOUR' then
   select * into l from public.labour_records where id=p_id for update;
   perform private.assert_operation_client(l.client_id);
   if l.approval_status<>'PENDING' then raise exception 'Only pending labor can be reviewed.'; end if;
   if not private.can_review_operation('LABOUR',l.created_by) then raise exception 'Independent labor approval is required.'; end if;
   if p_decision='APPROVED' then
     insert into public.service_events(client_id,lot_id,service_type,description,quantity,unit_price,total_amount,reference_id,status,service_date,unit_label,reference_type)
     values(l.client_id,l.lot_id,'LABOUR','Labor service - '||l.activity,1,l.client_charge_etb,l.client_charge_etb,l.id,'UNBILLED',l.work_date,'activity','LABOUR_RECORD') returning id into event_id;
   end if;
   update public.labour_records set approval_status=p_decision,approved_by=case when p_decision='APPROVED' then (select auth.uid()) end,
     approved_at=case when p_decision='APPROVED' then now() end,review_note=p_note,service_event_id=event_id where id=l.id;
 else
   select * into j from public.service_jobs where id=p_id for update;
   perform private.assert_operation_client(j.client_id);
   if j.status not in ('REQUESTED','COMPLETION_SUBMITTED') then raise exception 'This service is not awaiting a decision.'; end if;
   if not private.can_review_operation(case when j.status='REQUESTED' then 'SERVICE_REQUEST' else 'SERVICE_COMPLETION' end,j.created_by,j.completed_by) then raise exception 'An independent service reviewer is required.'; end if;
   if p_decision<>'APPROVED' then
     update public.service_jobs set status=p_decision,review_note=p_note where id=j.id;
   elsif j.status='REQUESTED' then
     update public.service_jobs set status='APPROVED',request_approved_by=(select auth.uid()),request_approved_at=now(),review_note=p_note where id=j.id;
   else
     if j.billing_disposition='SEPARATE' then
       select * into r from public.service_rate_catalog where id=j.service_rate_id;
       result:=private.materialize_service_job(j.client_id,r.service_code,j.completed_on,j.description,j.actual_quantity,j.unit_label,r.unit_price,
         (select auth.uid()),j.processing_order_id,j.evidence_reference,j.billing_reason);
     end if;
     update public.service_jobs set status='COMPLETED',completion_approved_by=(select auth.uid()),completion_approved_at=now(),review_note=p_note,
       manual_service_id=(result->>'id')::uuid where id=j.id;
   end if;
 end if;
 return jsonb_build_object('decision',p_decision);
end; $$;
revoke all on function private.review_work_charge(text,uuid,text,text) from public,anon,authenticated;

notify pgrst,'reload schema';

create or replace function public.review_operation(p_kind text,p_id uuid,p_decision text,p_note text,p_version text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare context jsonb; result jsonb; source jsonb; target uuid; policy text; q uuid;
begin
 if p_decision not in ('APPROVED','RETURNED','REJECTED') or length(btrim(coalesce(p_note,'')))<5 then
   raise exception 'Choose a decision and record what was checked or needs correction.';
 end if;
 -- Lock the selected ticket before checking its displayed version.
 if p_kind='QUANTITY_CHECK' then perform 1 from public.quantity_checks where id=p_id for update;
 elsif p_kind='APPROVAL' then perform 1 from public.approvals where id=p_id for update;
 elsif p_kind='PROCESSING_REQUEST' then perform 1 from public.processing_requests where id=p_id for update;
 elsif p_kind='DISPATCH_ORDER' then perform 1 from public.dispatch_orders where id=p_id for update;
 elsif p_kind='WAREHOUSE_RECEIPT' then perform 1 from public.warehouse_receipts where id=p_id for update;
 elsif p_kind='LABOUR' then perform 1 from public.labour_records where id=p_id for update;
 elsif p_kind='SERVICE' then perform 1 from public.service_jobs where id=p_id for update;
 else raise exception 'Use the applicable service or financial review action.'; end if;
 context:=public.operation_record_context(p_kind,p_id);source:=context->'source';target:=(context->>'sourceId')::uuid;policy:=context->>'policyKind';
 if context->>'version' is distinct from p_version then raise exception 'This record changed while you reviewed it. Reload and check the latest version.'; end if;
 if not (context->>'canReview')::boolean then raise exception 'An authorized independent reviewer is required.'; end if;
 if p_kind in ('LABOUR','SERVICE') then
   result:=private.review_work_charge(p_kind,p_id,p_decision,p_note);
 elsif p_kind='QUANTITY_CHECK' then
   result:=public.decide_quantity_check(p_id,case when p_decision='APPROVED' then 'APPROVED' else 'REJECTED' end,p_note);
 elsif p_kind='WAREHOUSE_RECEIPT' then
   select id into q from public.quantity_checks where stage='ARRIVAL' and reference_id=target and status='PENDING' for update;
   if q is null then raise exception 'The submitted receipt has no pending physical quantity evidence.'; end if;
   result:=public.decide_quantity_check(q,case when p_decision='APPROVED' then 'APPROVED' else 'REJECTED' end,p_note);
 elsif p_kind='PROCESSING_REQUEST' then
   if source->>'status'<>'SUBMITTED' then raise exception 'Only a submitted processing request can be reviewed.'; end if;
   if p_decision='APPROVED' then result:=public.approve_and_queue_processing_request(target);
   else
     update public.processing_requests set status=case when p_decision='RETURNED' then 'DRAFT' else 'REJECTED' end,approved_by=null where id=target;
     update public.approvals set status='REJECTED',decided_by=(select auth.uid()),decided_at=now(),decision_note=p_note
     where reference_id=target and request_type='PROCESSING_REQUEST' and status='PENDING';
   end if;
 elsif p_kind='DISPATCH_ORDER' then
   if source->>'status'<>'AWAITING_APPROVAL' then raise exception 'Only a submitted dispatch can be reviewed.'; end if;
   if p_decision='APPROVED' then result:=public.approve_dispatch(target);
   else update public.dispatch_orders set status='DRAFT',approved_by=null,correction_reason=p_note where id=target; end if;
 else
   if context->'related'->'approval_ticket'->>'status'<>'PENDING' then raise exception 'This approval is already decided.'; end if;
   if p_decision='APPROVED' and policy='PROCESSING_EXCEPTION'
     and jsonb_array_length(context->'documents')=0 and nullif(source->>'exception_evidence_path','') is null then
     raise exception 'Attach the processing exception evidence before approving it.';
   end if;
   result:=public.decide_approval(p_id,case when p_decision='APPROVED' then 'APPROVED' else 'REJECTED' end,p_note);
 end if;
 perform private.record_operation_event(p_kind,p_id,p_decision,context,p_note);
 return coalesce(result,'{}'::jsonb)||jsonb_build_object('decision',p_decision);
end; $$;

create or replace function public.list_operation_reviews()
returns jsonb language sql stable security definer set search_path='' as $$
 with tickets as (
   select 'QUANTITY_CHECK'::text as kind,q.id,q.stage as policy_kind,q.client_id,q.recorded_by as recorder,q.recorded_at as submitted_at,
     coalesce(r.receipt_number,o.order_number,d.dispatch_number,'Source unavailable') as title,
     coalesce(r.prepared_by,o.prepared_by,d.prepared_by) as preparer
   from public.quantity_checks q
   left join public.warehouse_receipts r on q.stage='ARRIVAL' and r.id=q.reference_id
   left join public.processing_orders o on q.stage in ('PROCESSING_INTAKE','PROCESSING_OUTPUT') and o.id=q.reference_id
   left join public.dispatch_orders d on q.stage='DISPATCH_EXIT' and d.id=q.reference_id
   where q.status='PENDING'
   union all select 'PROCESSING_REQUEST',r.id,'PROCESSING_REQUEST',r.client_id,r.created_by,r.created_at,r.request_number,r.created_by
     from public.processing_requests r where r.status='SUBMITTED'
   union all select 'DISPATCH_ORDER',d.id,'DISPATCH',d.client_id,d.prepared_by,d.created_at,d.dispatch_number,d.prepared_by
     from public.dispatch_orders d where d.status='AWAITING_APPROVAL'
   union all select 'LABOUR',l.id,'LABOUR',l.client_id,l.created_by,l.created_at,l.labour_number,l.created_by
     from public.labour_records l where l.approval_status='PENDING'
   union all select 'SERVICE',j.id,case when j.status='REQUESTED' then 'SERVICE_REQUEST' else 'SERVICE_COMPLETION' end,
     j.client_id,coalesce(j.completed_by,j.created_by),j.created_at,j.job_number,j.created_by
     from public.service_jobs j where j.status in ('REQUESTED','COMPLETION_SUBMITTED')
   union all select 'APPROVAL',a.id,a.request_type,coalesce(o.client_id,d.client_id),a.requested_by,a.requested_at,
     coalesce(o.order_number,d.dispatch_number,'Source unavailable'),a.requested_by
     from public.approvals a
     left join public.processing_orders o on o.id=a.reference_id
     left join public.dispatch_orders d on d.id=a.reference_id
     where a.status='PENDING' and a.request_type<>'PROCESSING_REQUEST'
 )
 select coalesce(jsonb_agg(jsonb_build_object('kind',t.kind,'id',t.id,'category',replace(t.policy_kind,'_',' '),
   'title',t.title,'client',coalesce(c.legal_name,'Source record unavailable'),'submittedAt',t.submitted_at,
   'recordedBy',recorder.full_name,'canReview',private.can_review_operation(t.policy_kind,t.preparer,t.recorder))
   order by t.submitted_at,t.id),'[]'::jsonb)
 from tickets t
 join public.profiles recorder on recorder.id=t.recorder
 join public.profiles viewer on viewer.id=(select auth.uid()) and viewer.active and viewer.organization_id=recorder.organization_id
 left join public.clients c on c.id=t.client_id and c.organization_id=viewer.organization_id
 join public.operation_review_policy policy on policy.kind=t.policy_kind and viewer.role=any(policy.reviewer_roles);
$$;
