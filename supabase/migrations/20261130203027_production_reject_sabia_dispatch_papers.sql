-- Processing expectations, per-input allowances, reject types and Sabia.
-- User confirmed 21% unprocessed, 2.5% washed/processed, 8% reject, 2026-11-30.
alter table public.processing_orders drop constraint processing_orders_allowance_percent_check;
alter table public.processing_orders add constraint processing_orders_allowance_percent_check check (allowance_percent between 0 and 100);
alter table public.processing_requests
  add column product text,
  add column expected_kg numeric(16,3) check (expected_kg > 0 and expected_kg <= requested_kg),
  add column expected_coffee_type text,
  add column expected_grade text;
alter table public.processing_outputs add column reject_type text;
alter table public.coffee_lots add column product text;
alter table public.processing_order_inputs
  add column allowance_basis text check (allowance_basis in ('UNPROCESSED','PROCESSED','REJECT')),
  add column allowance_percent numeric(6,3) check (allowance_percent between 0 and 100);

create function private.snapshot_input_allowance() returns trigger language plpgsql security definer set search_path='' as $$
declare lot public.coffee_lots;
begin
  select * into strict lot from public.coffee_lots where id=new.lot_id;
  new.allowance_basis:=case when lot.lot_category='CLIENT_REJECT' then 'REJECT'
    when lot.lot_category='ACCEPTED_PROCESSED' or lot.coffee_type='WASHED' then 'PROCESSED' else 'UNPROCESSED' end;
  new.allowance_percent:=case new.allowance_basis when 'REJECT' then 8 when 'PROCESSED' then 2.5 else 21 end;
  return new;
end; $$;
revoke all on function private.snapshot_input_allowance() from public,anon,authenticated;
create trigger processing_input_allowance before insert on public.processing_order_inputs
  for each row execute function private.snapshot_input_allowance();

create function private.record_reject_type() returns trigger language plpgsql set search_path='' as $$
begin
  if new.category='CLIENT_REJECT' then
    new.reject_type:=nullif(btrim(coalesce(new.reject_type,new.grade)), '');
    if new.reject_type is null then raise exception 'Choose the client reject type.'; end if;
  end if;
  return new;
end; $$;
revoke all on function private.record_reject_type() from public,anon,authenticated;
create trigger processing_output_reject_type before insert on public.processing_outputs
  for each row execute function private.record_reject_type();

create or replace function public.save_processing_request(p_header jsonb,p_lines jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb; expected numeric; input_kg numeric;
begin
  perform private.assert_operation_client((p_header->>'clientId')::uuid);
  -- create_processing_request retains the installed request-creation authorization.
  expected:=(p_header->>'expectedKg')::numeric;
  select sum((value->>'requestedKg')::numeric) into input_kg from jsonb_array_elements(p_lines);
  if expected is null or expected<=0 or expected>input_kg or expected::text in ('NaN','Infinity','-Infinity')
    or nullif(btrim(p_header->>'product'),'') is null
    or nullif(btrim(p_header->>'expectedCoffeeType'),'') is null
    or nullif(btrim(p_header->>'expectedGrade'),'') is null then
    raise exception 'Product, positive expected kg within input kg, expected coffee type and grade are required.';
  end if;
  result:=public.create_processing_request(p_header,p_lines);
  update public.processing_requests set product=btrim(p_header->>'product'),expected_kg=expected,
    expected_coffee_type=btrim(p_header->>'expectedCoffeeType'),expected_grade=btrim(p_header->>'expectedGrade')
  where id=(result->>'id')::uuid;
  perform private.record_operation_event('PROCESSING_REQUEST',(result->>'id')::uuid,'DRAFT_SAVED',public.operation_record_context('PROCESSING_REQUEST',(result->>'id')::uuid));
  return result;
end; $$;
revoke all on function public.save_processing_request(jsonb,jsonb) from public,anon;
grant execute on function public.save_processing_request(jsonb,jsonb) to authenticated;

create or replace function public.complete_processing_order_v2(
  p_order_id uuid,
  p_output_lines jsonb,
  p_loss_reason text default null,
  p_loss_evidence text default null,
  p_exception_approved boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_processing public.processing_orders;
  v_parent_lot public.coffee_lots;
  v_child_lot public.coffee_lots;
  v_output public.processing_outputs;
  v_hayked_client_id uuid;
  v_line jsonb;
  v_line_number integer := 0;
  v_input_count integer;
  v_output_kg numeric := 0;
  v_accepted_kg numeric := 0;
  v_reject_kg numeric := 0;
  v_byproduct_kg numeric := 0;
  v_rework_kg numeric := 0;
  v_loss_kg numeric := 0;
  v_allowance_kg numeric;
  v_allowed_kg numeric;
  v_completion_number text;
  v_category text;
  v_owner_type text;
  v_lot_category text;
  v_requires_exception boolean;
begin
  perform private.require_role('system_admin','warehouse_manager','warehouse_officer','processing_supervisor','quality_manager','finance_officer');
  select * into v_processing from public.processing_orders where id = p_order_id for update;
  if not found then raise exception 'Processing order not found.'; end if;
  if v_processing.status = 'POSTED' then
    return jsonb_build_object('id', p_order_id, 'status', 'POSTED', 'completion_number', v_processing.completion_number, 'duplicate', true);
  end if;
  if v_processing.status <> 'IN_PROCESS' then raise exception 'Only an active order can be completed.'; end if;
  if v_processing.prepared_by = (select auth.uid()) then raise exception 'The order preparer cannot approve completion.'; end if;
  if jsonb_typeof(p_output_lines) <> 'array' or jsonb_array_length(p_output_lines) = 0 then raise exception 'At least one processing output line is required.'; end if;

  for v_line in select value from jsonb_array_elements(p_output_lines)
  loop
    v_category := v_line ->> 'category';
    if v_category not in ('ACCEPTED_CLIENT_COFFEE', 'CLIENT_REJECT', 'HAYKED_BYPRODUCT', 'REWORK', 'PROCESS_LOSS') then raise exception 'Unsupported processing output category.'; end if;
    if nullif(v_line ->> 'quantityKg', '') is null or (v_line ->> 'quantityKg')::numeric <= 0 or v_line ->> 'quantityKg' in ('NaN','Infinity','-Infinity') then raise exception 'Every processing output quantity must be positive.'; end if;
    if v_category = 'PROCESS_LOSS' then
      if nullif(btrim(coalesce(v_line ->> 'reason', p_loss_reason)), '') is null then raise exception 'Process loss requires a reason.'; end if;
    else
      if coalesce((v_line ->> 'bagCount')::integer, 0) <= 0
        or nullif(btrim(v_line ->> 'warehouseSection'), '') is null
        or nullif(btrim(v_line ->> 'weighingReference'), '') is null then
        raise exception 'Every physical output requires positive bags, a warehouse section, and a weighing reference.';
      end if;
      if coalesce(nullif(v_line ->> 'coffeeType', ''), 'INVALID') not in ('WASHED', 'UNWASHED_UG') then raise exception 'Every physical output requires a valid coffee type.'; end if;
    end if;
    v_output_kg := v_output_kg + (v_line ->> 'quantityKg')::numeric;
    v_accepted_kg := v_accepted_kg + case when v_category = 'ACCEPTED_CLIENT_COFFEE' then (v_line ->> 'quantityKg')::numeric else 0 end;
    v_reject_kg := v_reject_kg + case when v_category = 'CLIENT_REJECT' then (v_line ->> 'quantityKg')::numeric else 0 end;
    v_byproduct_kg := v_byproduct_kg + case when v_category = 'HAYKED_BYPRODUCT' then (v_line ->> 'quantityKg')::numeric else 0 end;
    v_rework_kg := v_rework_kg + case when v_category = 'REWORK' then (v_line ->> 'quantityKg')::numeric else 0 end;
    v_loss_kg := v_loss_kg + case when v_category = 'PROCESS_LOSS' then (v_line ->> 'quantityKg')::numeric else 0 end;
  end loop;

  if abs(v_processing.input_kg - v_output_kg) > 0.01 then raise exception 'Processing outputs must reconcile to input within 0.01 kg.'; end if;
  -- Stored input rates take precedence. Older open orders use the confirmed rules.
  select round(sum(i.input_kg * coalesce(i.allowance_percent,
    case when l.lot_category='CLIENT_REJECT' then 8
      when l.lot_category='ACCEPTED_PROCESSED' or l.coffee_type='WASHED' then 2.5 else 21 end) / 100),3)
  into v_allowed_kg from public.processing_order_inputs i join public.coffee_lots l on l.id=i.lot_id
  where i.order_id=p_order_id;
  if v_allowed_kg is null then raise exception 'Processing source inputs are required to calculate allowance.'; end if;
  v_allowance_kg := v_byproduct_kg + v_loss_kg;
  v_requires_exception := v_allowance_kg > v_allowed_kg;
  if v_processing.input_kg > 0 then
    update public.processing_orders set allowance_percent=round(v_allowed_kg/v_processing.input_kg*100,3) where id=p_order_id;
  end if;
  if v_requires_exception and (
    not p_exception_approved or nullif(btrim(p_loss_evidence), '') is null
    or not exists (
      select 1 from public.approvals where request_type = 'PROCESSING_EXCEPTION'
        and reference_id = p_order_id and status = 'APPROVED' and requested_by <> decided_by
    )
  ) then raise exception 'Above-rule completion requires an approved independent PROCESSING_EXCEPTION record and evidence.'; end if;

  select count(*) into v_input_count from public.processing_order_inputs where order_id = p_order_id;
  select lot.* into v_parent_lot
  from public.processing_order_inputs input
  join public.coffee_lots lot on lot.id = input.lot_id
  where input.order_id = p_order_id order by input.created_at limit 1;
  if not found then raise exception 'Processing source lots not found.'; end if;
  select id into v_hayked_client_id from public.clients where code = 'CL-HAYKED' and active order by created_at limit 1;
  if v_byproduct_kg > 0 and v_hayked_client_id is null then raise exception 'Hayked internal ownership client is not configured.'; end if;

  v_completion_number := public.next_erp_number('PROCESSING_COMPLETION', 'GEL', extract(year from current_date)::integer);
  for v_line in select value from jsonb_array_elements(p_output_lines)
  loop
    v_line_number := v_line_number + 1;
    v_category := v_line ->> 'category';
    v_owner_type := case when v_category = 'HAYKED_BYPRODUCT' then 'HAYKED' when v_category = 'PROCESS_LOSS' then 'NONE' else 'CLIENT' end;
    v_lot_category := case when v_category = 'ACCEPTED_CLIENT_COFFEE' then 'ACCEPTED_PROCESSED' when v_category = 'CLIENT_REJECT' then 'CLIENT_REJECT' when v_category = 'HAYKED_BYPRODUCT' then 'HAYKED_BYPRODUCT' else 'OTHER' end;
    v_child_lot := null;
    if v_category <> 'PROCESS_LOSS' then
      insert into public.coffee_lots (
        lot_number, warehouse_id, client_id, receipt_id, parent_lot_id, source_processing_order_id,
        coffee_type, ownership_type, lot_category, bag_count, quantity_kg, section, status
      ) values (
        v_completion_number || '-O' || lpad(v_line_number::text, 2, '0'), v_parent_lot.warehouse_id,
        case when v_owner_type = 'HAYKED' then v_hayked_client_id else v_processing.client_id end,
        case when v_input_count = 1 then v_parent_lot.receipt_id else null end,
        case when v_input_count = 1 then v_parent_lot.id else null end,
        p_order_id, v_line ->> 'coffeeType', v_owner_type, v_lot_category,
        (v_line ->> 'bagCount')::integer, (v_line ->> 'quantityKg')::numeric,
        btrim(v_line ->> 'warehouseSection'), 'PROCESSED'
      ) returning * into v_child_lot;
      insert into public.stock_movements (
        lot_id, warehouse_id, client_id, movement_type, quantity_kg, bag_delta,
        reference_type, reference_id, reason, posted_by
      ) values (
        v_child_lot.id, v_child_lot.warehouse_id, v_child_lot.client_id, 'PROCESS_OUTPUT',
        v_child_lot.quantity_kg, v_child_lot.bag_count, 'PROCESSING_ORDER', p_order_id,
        replace(v_category, '_', ' '), (select auth.uid())
      );
    end if;

    insert into public.processing_outputs (
      order_id, line_number, category, owner_type, coffee_type, grade, preparation,
      bag_count, bag_weight_kg, quantity_kg, warehouse_section, certifications,
      weighing_reference, evidence_path, reason, child_lot_id
    ) values (
      p_order_id, v_line_number, v_category, v_owner_type,
      case when v_category = 'PROCESS_LOSS' then null else v_line ->> 'coffeeType' end,
      nullif(btrim(v_line ->> 'grade'), ''), nullif(btrim(v_line ->> 'preparation'), ''),
      case when v_category = 'PROCESS_LOSS' then 0 else (v_line ->> 'bagCount')::integer end,
      case when v_category = 'PROCESS_LOSS' then null else nullif(v_line ->> 'bagWeightKg', '')::numeric end,
      (v_line ->> 'quantityKg')::numeric,
      case when v_category = 'PROCESS_LOSS' then null else btrim(v_line ->> 'warehouseSection') end,
      array(select jsonb_array_elements_text(coalesce(v_line -> 'certifications', '[]'::jsonb))),
      nullif(btrim(v_line ->> 'weighingReference'), ''), nullif(btrim(v_line ->> 'evidencePath'), ''),
      case when v_category = 'PROCESS_LOSS' then coalesce(nullif(btrim(v_line ->> 'reason'), ''), p_loss_reason) else nullif(btrim(v_line ->> 'reason'), '') end,
      v_child_lot.id
    ) returning * into v_output;

    insert into public.processing_output_sources (output_id, input_id)
    select v_output.id, input.id from public.processing_order_inputs input where input.order_id = p_order_id;
  end loop;

  update public.coffee_lots set product=(select r.product from public.processing_requests r where r.id=v_processing.request_id)
  where source_processing_order_id=p_order_id and lot_category='ACCEPTED_PROCESSED';
  update public.coffee_lots
  set status = case when quantity_kg <= 0.01 then 'CLOSED' when lot_category = 'ARRIVAL' then 'ARRIVAL_IN_STORAGE' else 'PROCESSED' end
  where id in (select lot_id from public.processing_order_inputs where order_id = p_order_id);
  update public.processing_orders set
    completion_number = v_completion_number, accepted_client_kg = v_accepted_kg + v_rework_kg,
    client_reject_kg = v_reject_kg, hayked_byproduct_kg = v_byproduct_kg,
    process_loss_kg = v_loss_kg, exception_evidence_path = nullif(btrim(p_loss_evidence), ''),
    status = 'POSTED', approved_by = (select auth.uid()), completed_at = now()
  where id = p_order_id;
  perform private.record_audit('PROCESSING_COMPLETED', 'PROCESSING_ORDER', p_order_id,
    jsonb_build_object('completion_number', v_completion_number, 'output_kg', v_output_kg, 'output_lines', v_line_number, 'input_lots', v_input_count, 'allowed_kg', v_allowed_kg));
  return jsonb_build_object('id', p_order_id, 'status', 'POSTED', 'completion_number', v_completion_number, 'output_lines', v_line_number, 'input_lots', v_input_count);
end;
$$;

alter table public.coffee_transform_jobs drop constraint coffee_transform_jobs_job_type_check;
alter table public.coffee_transform_jobs add constraint coffee_transform_jobs_job_type_check check (job_type in ('REBAG','BLEND','SABIA'));

create or replace function public.submit_coffee_transform(
  p_job_type text, p_client_id uuid, p_sources jsonb, p_output_bags integer,
  p_output_kg numeric, p_output_section text, p_evidence_reference text, p_instruction text
) returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_line jsonb;
  v_lot public.coffee_lots;
  v_type text;
  v_category text;
  v_warehouse_id uuid;
  v_count integer := 0;
  v_bags integer := 0;
  v_kg numeric := 0;
  v_seen uuid[] := array[]::uuid[];
  v_job_id uuid;
begin
  perform private.require_role('system_admin', 'warehouse_manager', 'processing_supervisor');
  if p_job_type not in ('REBAG', 'BLEND', 'SABIA') then raise exception 'Choose rebagging or blending.'; end if;
  if jsonb_typeof(p_sources) <> 'array' or jsonb_array_length(p_sources) = 0 then
    raise exception 'Select at least one source lot.';
  end if;
  if p_output_kg is null or p_output_kg <= 0 or p_output_bags is null or p_output_bags <= 0
    or length(btrim(coalesce(p_output_section, ''))) < 2
    or length(btrim(coalesce(p_evidence_reference, ''))) < 3
    or length(btrim(coalesce(p_instruction, ''))) < 5 then
    raise exception 'Output quantity, section, measurement evidence, and instruction are required.';
  end if;
  if p_output_kg <> round(p_output_kg, 3) then
    raise exception 'Weights must be recorded to no more than three decimal places.';
  end if;
  perform 1 from public.coffee_lots
    where id in (select (line ->> 'lotId')::uuid from jsonb_array_elements(p_sources) line)
    order by id for update;
  for v_line in select value from jsonb_array_elements(p_sources) loop
    v_count := v_count + 1;
    if (v_line ->> 'lotId')::uuid = any(v_seen) then raise exception 'A source lot can only appear once.'; end if;
    v_seen := array_append(v_seen, (v_line ->> 'lotId')::uuid);
    select * into v_lot from public.coffee_lots where id = (v_line ->> 'lotId')::uuid;
    if not found or v_lot.client_id <> p_client_id or v_lot.ownership_type <> 'CLIENT'
      or v_lot.lot_category not in ('ARRIVAL', 'ACCEPTED_PROCESSED', 'CLIENT_REJECT')
      or v_lot.status not in ('ARRIVAL_IN_STORAGE', 'PROCESSED', 'AWAITING_DISPATCH') then
      raise exception 'Every source must be an available client lot of a supported category.';
    end if;
    if p_job_type='SABIA' and v_lot.lot_category<>'CLIENT_REJECT' then raise exception 'Sabia inputs must be client rejects only.'; end if;
    perform private.assert_lot_reconciled(v_lot.id);
    if v_type is null then
      v_type := v_lot.coffee_type;
      v_category := v_lot.lot_category;
      v_warehouse_id := v_lot.warehouse_id;
    elsif v_type <> v_lot.coffee_type or v_category <> v_lot.lot_category
      or v_warehouse_id <> v_lot.warehouse_id then
      raise exception 'Blending requires the same client, warehouse, coffee type, and stock category.';
    end if;
    if coalesce((v_line ->> 'bags')::integer, 0) <= 0 or coalesce((v_line ->> 'kg')::numeric, 0) <= 0 then
      raise exception 'Every source needs positive bags and kilograms.';
    end if;
    if (v_line ->> 'kg')::numeric <> round((v_line ->> 'kg')::numeric, 3) then
      raise exception 'Weights must be recorded to no more than three decimal places.';
    end if;
    if (v_line ->> 'bags')::integer > v_lot.bag_count -
      (select coalesce(sum(reserved_bags), 0) from public.stock_reservations where lot_id = v_lot.id and status = 'ACTIVE')
      or (v_line ->> 'kg')::numeric > v_lot.quantity_kg -
      (select coalesce(sum(reserved_kg), 0) from public.stock_reservations where lot_id = v_lot.id and status = 'ACTIVE') then
      raise exception 'Transformation exceeds available unreserved stock.';
    end if;
    if ((v_line ->> 'bags')::integer = v_lot.bag_count) <>
       ((v_line ->> 'kg')::numeric = v_lot.quantity_kg) then
      raise exception 'A source lot cannot be left with bags but no coffee, or coffee but no bags.';
    end if;
    v_bags := v_bags + (v_line ->> 'bags')::integer;
    v_kg := v_kg + (v_line ->> 'kg')::numeric;
  end loop;
  if (p_job_type = 'REBAG' and v_count <> 1) or (p_job_type = 'BLEND' and v_count < 2) then
    raise exception 'Rebagging needs one source; blending needs at least two.';
  end if;
  if v_kg <> p_output_kg then
    raise exception 'A special job cannot hide a weight difference. Investigate it before submitting.';
  end if;
  insert into public.coffee_transform_jobs (job_type, client_id, coffee_type, lot_category,
    input_kg, input_bags, output_kg, output_bags, output_section,
    evidence_reference, instruction, recorded_by)
  values (p_job_type, p_client_id, v_type, v_category, v_kg, v_bags, p_output_kg,
    p_output_bags, btrim(p_output_section), btrim(p_evidence_reference),
    btrim(p_instruction), (select auth.uid())) returning id into v_job_id;
  insert into public.coffee_transform_sources (job_id, lot_id, input_bags, input_kg)
  select v_job_id, (line ->> 'lotId')::uuid, (line ->> 'bags')::integer, (line ->> 'kg')::numeric
  from jsonb_array_elements(p_sources) line;
  perform private.record_audit('COFFEE_TRANSFORM_SUBMITTED', 'COFFEE_TRANSFORM', v_job_id,
    jsonb_build_object('type', p_job_type, 'input_kg', v_kg, 'output_kg', p_output_kg, 'source_count', v_count));
  return v_job_id;
end;
$$;
create or replace function public.decide_coffee_transform(p_job_id uuid, p_decision text, p_note text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_job public.coffee_transform_jobs;
  v_source public.coffee_transform_sources;
  v_lot public.coffee_lots;
  v_first public.coffee_lots;
  v_output_id uuid;
  v_count integer := 0;
begin
  perform private.require_role('system_admin','warehouse_manager','warehouse_officer','processing_supervisor','quality_manager','finance_officer');
  if p_decision not in ('APPROVED', 'REJECTED') or length(btrim(coalesce(p_note, ''))) < 5 then
    raise exception 'A decision and explanatory note are required.';
  end if;
  select * into v_job from public.coffee_transform_jobs where id = p_job_id for update;
  if not found or v_job.status <> 'PENDING' then raise exception 'Only a pending job can be decided.'; end if;
  if v_job.recorded_by = (select auth.uid()) then raise exception 'The recorder cannot approve the same job.'; end if;
  if p_decision = 'APPROVED' then
    perform 1 from public.coffee_lots where id in
      (select lot_id from public.coffee_transform_sources where job_id = p_job_id) order by id for update;
    for v_source in select * from public.coffee_transform_sources where job_id = p_job_id order by lot_id loop
      select * into v_lot from public.coffee_lots where id = v_source.lot_id;
      if v_job.job_type='SABIA' and v_lot.lot_category<>'CLIENT_REJECT' then raise exception 'Sabia inputs must remain client rejects.'; end if;
      perform private.assert_lot_reconciled(v_lot.id);
      if v_lot.client_id <> v_job.client_id or v_lot.ownership_type <> 'CLIENT'
        or v_lot.coffee_type <> v_job.coffee_type
        or v_lot.lot_category <> v_job.lot_category
        or v_lot.status not in ('ARRIVAL_IN_STORAGE', 'PROCESSED', 'AWAITING_DISPATCH')
        or v_source.input_bags > v_lot.bag_count -
          (select coalesce(sum(reserved_bags), 0) from public.stock_reservations where lot_id = v_lot.id and status = 'ACTIVE')
        or v_source.input_kg > v_lot.quantity_kg -
          (select coalesce(sum(reserved_kg), 0) from public.stock_reservations where lot_id = v_lot.id and status = 'ACTIVE') then
        raise exception 'A source lot changed or no longer has enough unreserved stock.';
      end if;
      if v_count > 0 and v_lot.warehouse_id <> v_first.warehouse_id then
        raise exception 'All sources must remain in the same warehouse.';
      end if;
      if (v_source.input_bags = v_lot.bag_count) <> (v_source.input_kg = v_lot.quantity_kg) then
        raise exception 'The source would be left with bags but no coffee, or coffee but no bags.';
      end if;
      if v_count = 0 then v_first := v_lot; end if;
      v_count := v_count + 1;
      insert into public.stock_movements (lot_id, warehouse_id, client_id, movement_type,
        quantity_kg, bag_delta, reference_type, reference_id, reason, posted_by)
      values (v_lot.id, v_lot.warehouse_id, v_lot.client_id, (case when v_job.job_type='SABIA' then 'BLEND' else v_job.job_type end) || '_OUT',
        -v_source.input_kg, -v_source.input_bags, 'COFFEE_TRANSFORM', p_job_id,
        v_job.instruction, (select auth.uid()));
      update public.coffee_lots set quantity_kg = quantity_kg - v_source.input_kg,
        bag_count = bag_count - v_source.input_bags,
        status = case when quantity_kg - v_source.input_kg = 0 then 'CLOSED' else status end
      where id = v_lot.id;
    end loop;
    if (v_job.job_type = 'REBAG' and v_count <> 1) or (v_job.job_type = 'BLEND' and v_count < 2) then
      raise exception 'The source count changed.';
    end if;
    insert into public.coffee_lots (lot_number, warehouse_id, client_id, receipt_id, parent_lot_id,
      coffee_type, ownership_type, lot_category, bag_count, quantity_kg, section, status)
    values ('TRF-' || p_job_id::text, v_first.warehouse_id, v_job.client_id,
      case when v_count = 1 then v_first.receipt_id else null end,
      case when v_count = 1 then v_first.id else null end,
      v_job.coffee_type, 'CLIENT', case when v_job.job_type='SABIA' then 'ACCEPTED_PROCESSED' else v_job.lot_category end, v_job.output_bags,
      v_job.output_kg, v_job.output_section,
      case when v_job.lot_category = 'ARRIVAL' then 'ARRIVAL_IN_STORAGE' else 'PROCESSED' end)
    returning id into v_output_id;
    if v_job.job_type='SABIA' then update public.coffee_lots set product='Sabia' where id=v_output_id; end if;
    insert into public.stock_movements (lot_id, warehouse_id, client_id, movement_type,
      quantity_kg, bag_delta, reference_type, reference_id, reason, posted_by)
    values (v_output_id, v_first.warehouse_id, v_job.client_id, (case when v_job.job_type='SABIA' then 'BLEND' else v_job.job_type end) || '_IN',
      v_job.output_kg, v_job.output_bags, 'COFFEE_TRANSFORM', p_job_id,
      v_job.instruction, (select auth.uid()));
  end if;
  update public.coffee_transform_jobs set status = case when p_decision = 'APPROVED' then 'POSTED' else 'REJECTED' end,
    output_lot_id = v_output_id, approved_by = (select auth.uid()),
    decision_note = btrim(p_note), decided_at = now() where id = p_job_id;
  perform private.record_audit('COFFEE_TRANSFORM_' || p_decision, 'COFFEE_TRANSFORM', p_job_id,
    jsonb_build_object('output_lot_id', v_output_id, 'note', btrim(p_note)));
  return jsonb_build_object('id', p_job_id, 'status', p_decision, 'output_lot_id', v_output_id);
end;
$$;
notify pgrst,'reload schema';

-- Sabia remains reject-only when it is requested through the processing form,
-- including corrections and approval of a previously saved draft.
create function private.validate_sabia_request() returns trigger language plpgsql security definer set search_path='' as $$
begin
  if lower(btrim(coalesce(new.product,'')))='sabia' and exists (
    select 1 from public.processing_request_lines i join public.coffee_lots l on l.id=i.lot_id
    where i.request_id=new.id and (l.lot_category<>'CLIENT_REJECT' or l.client_id<>new.client_id or l.ownership_type<>'CLIENT')
  ) then raise exception 'Sabia inputs must be client rejects only.'; end if;
  return new;
end; $$;
revoke all on function private.validate_sabia_request() from public,anon,authenticated;
create trigger processing_request_sabia_guard before update on public.processing_requests
  for each row execute function private.validate_sabia_request();

-- Both normal dispatch and ECX transfers have a delivery note and an exit permit.
alter table public.dispatch_orders add column gate_exit_number text unique;
alter table public.ecs_transfers
  add column gate_exit_number text unique,
  add column gate_exit_status text not null default 'LEGACY' check (gate_exit_status in ('LEGACY','PENDING','VERIFIED')),
  add column gate_exit_verified_by uuid references public.profiles(id),
  add column gate_exit_verified_at timestamptz,
  add column gate_exit_evidence text,
  add column gross_weight_kg numeric(16,3),
  add column vehicle_tare_weight_kg numeric(16,3),
  add column empty_bag_weight_kg numeric(16,3);
alter table public.ecs_transfers alter column gate_exit_status set default 'PENDING';

create function private.number_dispatch_exit() returns trigger language plpgsql security definer set search_path='' as $$
begin
  if new.status='POSTED' and old.status<>'POSTED' then
    new.gate_exit_number:=public.next_erp_number('GATE_EXIT','GEL',extract(year from current_date)::integer);
  end if;
  return new;
end; $$;
revoke all on function private.number_dispatch_exit() from public,anon,authenticated;
create trigger dispatch_exit_paper before update on public.dispatch_orders
  for each row execute function private.number_dispatch_exit();

create function public.verify_ecx_exit(p_transfer_id uuid,p_gross_kg numeric,p_vehicle_tare_kg numeric,p_empty_bag_kg numeric,p_bags integer,p_evidence text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare transfer public.ecs_transfers; net numeric;
begin
  perform private.require_role('system_admin','warehouse_manager');
  select * into strict transfer from public.ecs_transfers where id=p_transfer_id for update;
  perform private.assert_operation_client(transfer.client_id);
  if transfer.gate_exit_status='VERIFIED' then return jsonb_build_object('id',transfer.id,'gate_exit_number',transfer.gate_exit_number,'duplicate',true); end if;
  if transfer.status<>'IN_TRANSIT' or transfer.gate_exit_status<>'PENDING' then raise exception 'Only a pending ECX departure can be verified.'; end if;
  if transfer.prepared_by=(select auth.uid()) then raise exception 'A different manager must verify the ECX exit.'; end if;
  if p_gross_kg is null or p_vehicle_tare_kg is null or p_empty_bag_kg is null
    or p_gross_kg<=0 or p_vehicle_tare_kg<0 or p_empty_bag_kg<0
    or p_gross_kg::text in ('NaN','Infinity','-Infinity') or p_vehicle_tare_kg::text in ('NaN','Infinity','-Infinity')
    or p_empty_bag_kg::text in ('NaN','Infinity','-Infinity') or p_bags is null or p_bags<=0
    or length(btrim(coalesce(p_evidence,'')))<3 then raise exception 'Record valid measured weights, bags and exit evidence.'; end if;
  net:=round(p_gross_kg-p_vehicle_tare_kg-p_empty_bag_kg,3);
  if net<=0 or abs(net-transfer.sent_kg)>0.01 or transfer.sent_bags is null or p_bags<>transfer.sent_bags then
    raise exception 'Exit bags and net weight must match the posted departure. Resolve differences before release.';
  end if;
  update public.ecs_transfers set gate_exit_status='VERIFIED',gate_exit_verified_by=(select auth.uid()),
    gate_exit_verified_at=now(),gate_exit_evidence=btrim(p_evidence),gross_weight_kg=p_gross_kg,
    vehicle_tare_weight_kg=p_vehicle_tare_kg,empty_bag_weight_kg=p_empty_bag_kg,
    gate_exit_number=public.next_erp_number('GATE_EXIT','GEL',extract(year from current_date)::integer)
  where id=p_transfer_id returning * into transfer;
  perform private.record_audit('ECX_EXIT_VERIFIED','ECS_TRANSFER',p_transfer_id,
    jsonb_build_object('gate_exit_number',transfer.gate_exit_number,'net_kg',net,'bags',p_bags,'evidence',p_evidence));
  return jsonb_build_object('id',transfer.id,'gate_exit_number',transfer.gate_exit_number);
end; $$;
revoke all on function public.verify_ecx_exit(uuid,numeric,numeric,numeric,integer,text) from public,anon;
grant execute on function public.verify_ecx_exit(uuid,numeric,numeric,numeric,integer,text) to authenticated;

create function private.ecx_receipt_requires_exit() returns trigger language plpgsql set search_path='' as $$
begin
  if new.status='RECEIVED' and old.status='IN_TRANSIT' and old.gate_exit_status='PENDING' then
    raise exception 'Verify the ECX gate exit before recording destination receipt.';
  end if;
  return new;
end; $$;
revoke all on function private.ecx_receipt_requires_exit() from public,anon,authenticated;
create trigger ecx_receipt_exit_guard before update on public.ecs_transfers
  for each row execute function private.ecx_receipt_requires_exit();
notify pgrst,'reload schema';

create or replace function public.operation_record_context(p_kind text,p_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare
 table_name text; source jsonb; related jsonb:='{}'; client uuid; preparer uuid; recorder uuid;
 refs jsonb; docs jsonb; history jsonb; policy_kind text; title text; actor_role text;
 target_id uuid:=p_id; requested_kind text:=p_kind; pending_check jsonb;
begin
 select role into actor_role from public.profiles where id=(select auth.uid()) and active;
 if actor_role is null then raise exception 'Sign in with an active staff account.'; end if;
 if p_kind='QUANTITY_CHECK' then
   select to_jsonb(q) into pending_check from public.quantity_checks q where id=p_id;
   if pending_check is null then raise exception 'The quantity check is unavailable.'; end if;
   policy_kind:=pending_check->>'stage'; target_id:=(pending_check->>'reference_id')::uuid;
   p_kind:=case policy_kind when 'ARRIVAL' then 'WAREHOUSE_RECEIPT' when 'DISPATCH_EXIT' then 'DISPATCH_ORDER' else 'PROCESSING_ORDER' end;
   related:=related||jsonb_build_object('quantity_check',pending_check);
 elsif p_kind='APPROVAL' then
   select to_jsonb(a) into pending_check from public.approvals a where id=p_id;
   if pending_check is null then raise exception 'The approval ticket is unavailable.'; end if;
   policy_kind:=pending_check->>'request_type'; target_id:=(pending_check->>'reference_id')::uuid;
   p_kind:=case policy_kind when 'CREDIT_RELEASE' then 'DISPATCH_ORDER' when 'PROCESSING_REQUEST' then 'PROCESSING_REQUEST' else 'PROCESSING_ORDER' end;
   related:=related||jsonb_build_object('approval_ticket',pending_check);
 end if;
 table_name:=case p_kind
   when 'WAREHOUSE_RECEIPT' then 'warehouse_receipts' when 'PROCESSING_REQUEST' then 'processing_requests'
   when 'PROCESSING_ORDER' then 'processing_orders' when 'DISPATCH_ORDER' then 'dispatch_orders' when 'ECX_TRANSFER' then 'ecs_transfers'
   when 'LOT' then 'coffee_lots' when 'LABOUR' then 'labour_records' when 'SERVICE' then 'service_jobs'
   when 'INVOICE' then 'invoices' when 'PAYMENT' then 'payments' when 'INVOICE_ADJUSTMENT' then 'invoice_adjustments'
   when 'OWNERSHIP_TRANSFER' then 'ownership_transfer_requests' when 'CREDIT_OVERRIDE' then 'credit_overrides' when 'TRANSFORM_JOB' then 'coffee_transform_jobs' when 'STORAGE_RENT' then 'storage_billing_runs' else null end;
 if table_name is null or to_regclass('public.'||table_name) is null then raise exception 'This record type is unavailable.'; end if;
 execute format('select to_jsonb(r) from public.%I r where r.id=$1',table_name) into source using target_id;
 if source is null then raise exception 'The source record could not be loaded. Approval is unavailable.'; end if;
 if p_kind='CREDIT_OVERRIDE' then source:=source||jsonb_build_object('client_id',(select d.client_id from public.dispatch_orders d where id=(source->>'dispatch_id')::uuid)); end if;
 client:=coalesce((source->>'client_id')::uuid,(source->>'source_client_id')::uuid);
 perform private.assert_operation_client(client);
 if p_kind in ('INVOICE','PAYMENT','INVOICE_ADJUSTMENT','STORAGE_RENT') and actor_role not in ('system_admin','warehouse_manager','finance_officer','auditor') then
   raise exception 'Your role cannot review financial records.';
 end if;
 preparer:=coalesce((source->>'prepared_by')::uuid,(source->>'created_by')::uuid,(source->>'recorded_by')::uuid,(source->>'requested_by')::uuid);
 recorder:=coalesce((pending_check->>'recorded_by')::uuid,(source->>'completed_by')::uuid);
 policy_kind:=coalesce(policy_kind,case p_kind when 'WAREHOUSE_RECEIPT' then 'ARRIVAL'
   when 'DISPATCH_ORDER' then 'DISPATCH' when 'CREDIT_OVERRIDE' then 'CREDIT_RELEASE' when 'SERVICE' then
     case when source->>'status'='COMPLETION_SUBMITTED' then 'SERVICE_COMPLETION' else 'SERVICE_REQUEST' end
   else p_kind end);
 if p_kind='CREDIT_OVERRIDE' then
   related:=related||jsonb_build_object('dispatch',(select to_jsonb(d) from public.dispatch_orders d where id=(source->>'dispatch_id')::uuid));
 elsif p_kind='TRANSFORM_JOB' then
   related:=related||jsonb_build_object('sources',coalesce((select jsonb_agg(to_jsonb(s)) from public.coffee_transform_sources s where job_id=target_id),'[]'::jsonb));
 elsif p_kind='PROCESSING_REQUEST' then
   related:=related||jsonb_build_object('requested_inputs',coalesce((select jsonb_agg(to_jsonb(l) order by l.line_number)
     from public.processing_request_lines l where l.request_id=target_id),'[]'::jsonb));
 elsif p_kind='PROCESSING_ORDER' then
   related:=related||jsonb_build_object(
     'request', (select to_jsonb(r) from public.processing_requests r where r.id=(source->>'request_id')::uuid),
     'inputs',coalesce((select jsonb_agg(to_jsonb(i) order by i.created_at,i.id) from public.processing_order_inputs i where i.order_id=target_id),'[]'::jsonb),
     'intakes',coalesce((select jsonb_agg(to_jsonb(i) order by i.intake_at) from public.processing_intakes i where i.order_id=target_id),'[]'::jsonb),
     'outputs',coalesce((select jsonb_agg(to_jsonb(o) order by o.line_number) from public.processing_outputs o where o.order_id=target_id),'[]'::jsonb),
     'output_sources',coalesce((select jsonb_agg(to_jsonb(s)) from public.processing_output_sources s join public.processing_outputs o on o.id=s.output_id where o.order_id=target_id),'[]'::jsonb));
 elsif p_kind='DISPATCH_ORDER' then
   related:=related||jsonb_build_object('dispatch_lines',coalesce((select jsonb_agg(to_jsonb(l) order by l.line_number)
     from public.dispatch_lines l where l.dispatch_id=target_id),'[]'::jsonb),
     'credit_reviews',coalesce((select jsonb_agg(to_jsonb(c)) from public.credit_overrides c where c.dispatch_id=target_id),'[]'::jsonb));
 elsif p_kind='ECX_TRANSFER' then
   related:=related||jsonb_build_object('destination',(select to_jsonb(w) from public.warehouses w where id=(source->>'destination_warehouse_id')::uuid));
 elsif p_kind='LOT' then
   source:=source||jsonb_build_object('grade',coalesce((select o.grade from public.processing_outputs o where o.child_lot_id=target_id limit 1),(select r.grade from public.warehouse_receipts r where r.id=(source->>'receipt_id')::uuid)), 'origin',(select r.origin from public.warehouse_receipts r where r.id=(source->>'receipt_id')::uuid));
   related:=related||jsonb_build_object('stock_movements',coalesce((select jsonb_agg(to_jsonb(m) order by m.occurred_at,m.id)
     from public.stock_movements m where m.lot_id=target_id),'[]'::jsonb));
 elsif p_kind='STORAGE_RENT' then
   related:=related||jsonb_build_object('saved_daily_calculation',coalesce((select jsonb_agg(to_jsonb(d) order by d.charge_date) from public.storage_billing_run_days d where run_id=target_id),'[]'::jsonb));
 elsif p_kind='LABOUR' and actor_role in ('system_admin','finance_officer','auditor') then
   related:=related||jsonb_build_object('worker_payments',coalesce((select jsonb_agg(to_jsonb(p) order by p.created_at) from public.labour_payments p where p.labour_id=target_id),'[]'::jsonb));
 elsif p_kind='INVOICE_ADJUSTMENT' then
   related:=related||jsonb_build_object('original_invoice',(select to_jsonb(i) from public.invoices i where id=(source->>'invoice_id')::uuid));
 elsif p_kind='SERVICE' then
   related:=related||jsonb_build_object('catalogue_entry',(select to_jsonb(c) from public.service_catalogue c where code=source->>'catalogue_code'),
     'recorded_client_charge',(select to_jsonb(m) from public.manual_service_records m where id=(source->>'manual_service_id')::uuid));
 elsif p_kind='INVOICE' then
   related:=related||jsonb_build_object('payments',coalesce((select jsonb_agg(to_jsonb(p) order by p.paid_at,p.id)
     from public.payments p where p.invoice_id=target_id),'[]'::jsonb));
 end if;
 if p_kind in ('PROCESSING_REQUEST','PROCESSING_ORDER','DISPATCH_ORDER','ECX_TRANSFER') then
   related:=related||jsonb_build_object('paper_lots',coalesce((select jsonb_agg(to_jsonb(l)||jsonb_build_object(
     'grade',coalesce((select o.grade from public.processing_outputs o where o.child_lot_id=l.id order by o.id limit 1),(select r.grade from public.warehouse_receipts r where r.id=l.receipt_id)),
     'origin',(select r.origin from public.warehouse_receipts r where r.id=l.receipt_id)))
     from public.coffee_lots l where l.id=(source->>'lot_id')::uuid
       or l.id in (select d.lot_id from public.dispatch_lines d where p_kind='DISPATCH_ORDER' and d.dispatch_id=target_id)
       or l.id in (select i.lot_id from public.processing_request_lines i where p_kind='PROCESSING_REQUEST' and i.request_id=target_id)
       or l.id in (select i.lot_id from public.processing_order_inputs i where p_kind='PROCESSING_ORDER' and i.order_id=target_id)), '[]'::jsonb),
     'representative',(select to_jsonb(r) from public.authorized_representatives r where r.id=(source->>'representative_id')::uuid));
 end if;
 if p_kind in ('WAREHOUSE_RECEIPT','PROCESSING_ORDER','DISPATCH_ORDER') then
   related:=related||jsonb_build_object('quantity_check_history',coalesce((select jsonb_agg(to_jsonb(q) order by q.recorded_at,q.id)
     from public.quantity_checks q where q.reference_id=target_id),'[]'::jsonb));
 end if;
 select coalesce(jsonb_agg(to_jsonb(d) order by d.created_at,d.id),'[]'::jsonb) into docs from public.documents d
 where d.reference_id in (p_id,target_id,(source->>'request_id')::uuid,(source->>'dispatch_id')::uuid) and d.status<>'DELETED';
 select coalesce(jsonb_agg(to_jsonb(e) order by e.occurred_at,e.id),'[]'::jsonb) into history from public.operation_review_events e
 where e.reference_id in (p_id,target_id) and e.organization_id=(select organization_id from public.profiles where id=(select auth.uid()));
 select coalesce(jsonb_object_agg(id,label),'{}'::jsonb) into refs from (
   select p.id,p.full_name as label from public.profiles p where p.organization_id=(select organization_id from public.profiles where id=(select auth.uid()))
   union all select c.id,c.legal_name from public.clients c where c.organization_id=(select organization_id from public.profiles where id=(select auth.uid()))
   union all select w.id,w.name from public.warehouses w where w.organization_id=(select organization_id from public.profiles where id=(select auth.uid()))
   union all select l.id,l.lot_number from public.coffee_lots l join public.clients c on c.id=l.client_id where c.organization_id=(select organization_id from public.profiles where id=(select auth.uid()))
   union all select r.id,r.receipt_number from public.warehouse_receipts r where r.client_id=client
   union all select o.id,o.order_number from public.processing_orders o where o.client_id=client
   union all select r.id,r.request_number from public.processing_requests r where r.client_id=client
   union all select d.id,d.dispatch_number from public.dispatch_orders d where d.client_id=client
   union all select i.id,i.invoice_number from public.invoices i where i.client_id=client
 ) labels;
 title:=coalesce(source->>'receipt_number',source->>'request_number',source->>'order_number',source->>'dispatch_number',
   source->>'lot_number',source->>'labour_number',source->>'job_number',source->>'invoice_number',source->>'payment_number',source->>'transfer_number',source->>'credit_note_number',source->>'run_number',source->>'evidence_reference');
 return jsonb_build_object('kind',requested_kind,'recordKind',p_kind,'id',p_id,'sourceId',target_id,'title',title,
   'source',source,'related',related,'references',refs,'documents',docs,'history',history,
   'canCorrect',coalesce((source->>'created_by')::uuid,(source->>'prepared_by')::uuid)=(select auth.uid()),
   'canReview',private.can_review_operation(policy_kind,preparer,recorder),
   'policyKind',policy_kind,'reviewerRoles',(select reviewer_roles from public.operation_review_policy where kind=policy_kind),
   'version',md5(jsonb_build_object('source',source,'related',related,'documents',docs)::text));
end; $$;
notify pgrst,'reload schema';


-- Keep the numbering allocator's existing role and organization checks.
do $migration$
declare definition text:=pg_get_functiondef('public.next_erp_number(text,text,integer)'::regprocedure);
begin
  if strpos(definition,'''ECX_CHECK'', ''ARREARS'')')=0 then raise exception 'Review the document allocator before adding gate exits.'; end if;
  definition:=replace(definition,'''ECX_CHECK'', ''ARREARS'')','''ECX_CHECK'', ''ARREARS'', ''GATE_EXIT'')');
  definition:=replace(definition,'when ''ARREARS'' then ''ARR''','when ''ARREARS'' then ''ARR'' when ''GATE_EXIT'' then ''EXIT''');
  execute definition;
end; $migration$;

create function private.sync_order_input_allowance() returns trigger language plpgsql security definer set search_path='' as $$
begin
  update public.processing_orders set allowance_percent=(
    select round(sum(i.input_kg*coalesce(i.allowance_percent,case when l.lot_category='CLIENT_REJECT' then 8 when l.lot_category='ACCEPTED_PROCESSED' or l.coffee_type='WASHED' then 2.5 else 21 end))/nullif(sum(i.input_kg),0),3)
    from public.processing_order_inputs i join public.coffee_lots l on l.id=i.lot_id where i.order_id=new.order_id
  ) where id=new.order_id and status in ('QUEUED','BLOCKED');
  return new;
end; $$;
revoke all on function private.sync_order_input_allowance() from public,anon,authenticated;
create trigger sync_processing_allowance after insert or update of input_kg on public.processing_order_inputs
  for each row execute function private.sync_order_input_allowance();

create or replace function public.correct_operation_draft(p_kind text,p_id uuid,p_fields jsonb)
returns void language plpgsql security definer set search_path='' as $$
declare source jsonb; client uuid; line jsonb; row_id uuid; lot uuid; kg numeric; bags integer;
 reserved_kg numeric; reserved_bags integer; available_kg numeric; available_bags integer; expected_lines integer;
begin
 if length(btrim(coalesce(p_fields->>'reason','')))<5 then raise exception 'Explain the correction.'; end if;
 if p_kind='PROCESSING_REQUEST' then
   select to_jsonb(r) into source from public.processing_requests r where id=p_id for update;
   if source->>'status'<>'DRAFT' then raise exception 'Only draft processing requests can be corrected.'; end if;
 elsif p_kind='DISPATCH_ORDER' then
   select to_jsonb(d) into source from public.dispatch_orders d where id=p_id for update;
   if source->>'status'<>'DRAFT' then raise exception 'Return the dispatch to draft before editing.'; end if;
 elsif p_kind='PROCESSING_ORDER' then
   select to_jsonb(o) into source from public.processing_orders o where id=p_id for update;
   if source->>'status'<>'QUEUED' or not exists(
     select 1 from public.quantity_checks q where q.id=(select id from public.quantity_checks where reference_id=p_id and stage='PROCESSING_INTAKE' order by recorded_at desc,id desc limit 1)
       and q.status='REJECTED' and (q.expected_kg<>q.measured_kg or q.expected_bags<>q.measured_bags)
   ) then raise exception 'A mismatched intake must be returned for correction before revising its planned quantities.'; end if;
 elsif p_kind='LABOUR' then
   select to_jsonb(l) into source from public.labour_records l where id=p_id for update;
   if source->>'approval_status'<>'RETURNED' then raise exception 'Only returned labor can be corrected.'; end if;
 elsif p_kind='OWNERSHIP_TRANSFER' then
   select to_jsonb(r) into source from public.ownership_transfer_requests r where id=p_id for update;
   if source->>'status'<>'RETURNED' then raise exception 'Only returned ownership requests can be corrected.'; end if;
 else raise exception 'This record has its own correction form.'; end if;
 if source is null then raise exception 'Source record unavailable.'; end if;
 client:=coalesce((source->>'client_id')::uuid,(source->>'source_client_id')::uuid);
 perform private.assert_operation_client(client);
 if coalesce((source->>'created_by')::uuid,(source->>'prepared_by')::uuid)<>(select auth.uid()) then raise exception 'The original recorder must correct this record.'; end if;
 perform private.record_operation_event(p_kind,p_id,'BEFORE_CORRECTION',public.operation_record_context(p_kind,p_id),p_fields->>'reason');
 if p_kind in ('PROCESSING_REQUEST','DISPATCH_ORDER','PROCESSING_ORDER') then
   if p_kind='PROCESSING_REQUEST' then select count(*) into expected_lines from public.processing_request_lines where request_id=p_id;
   elsif p_kind='PROCESSING_ORDER' then select count(*) into expected_lines from public.processing_order_inputs where order_id=p_id;
   else select count(*) into expected_lines from public.dispatch_lines where dispatch_id=p_id; end if;
   if jsonb_typeof(p_fields->'lines')<>'array' or jsonb_array_length(p_fields->'lines')<>expected_lines
     or (select count(distinct l->>'id') from jsonb_array_elements(p_fields->'lines') l)<>expected_lines then raise exception 'Correct every original input line once.'; end if;
   -- Lock lots in a consistent order before checking availability.
   if p_kind='PROCESSING_REQUEST' then
     perform 1 from public.coffee_lots where id in(select lot_id from public.processing_request_lines where request_id=p_id) order by id for update;
   elsif p_kind='PROCESSING_ORDER' then
     perform 1 from public.coffee_lots where id in(select lot_id from public.processing_order_inputs where order_id=p_id) order by id for update;
   else perform 1 from public.coffee_lots where id in(select lot_id from public.dispatch_lines where dispatch_id=p_id) order by id for update; end if;
   for line in select value from jsonb_array_elements(p_fields->'lines') loop
     row_id:=(line->>'id')::uuid;kg:=(line->>'kg')::numeric;bags:=(line->>'bags')::integer;lot:=null;
     if p_kind='PROCESSING_REQUEST' then select lot_id into lot from public.processing_request_lines where id=row_id and request_id=p_id;
     elsif p_kind='PROCESSING_ORDER' then select lot_id into lot from public.processing_order_inputs where id=row_id and order_id=p_id;
     else select lot_id into lot from public.dispatch_lines where id=row_id and dispatch_id=p_id; end if;
     if lot is null or kg is null or kg<=0 or kg::text in ('NaN','Infinity','-Infinity') or bags is null or bags<=0 then raise exception 'Enter positive bags and weight for each source line.'; end if;
     select quantity_kg,bag_count into available_kg,available_bags from public.coffee_lots where id=lot and client_id=client;
     select coalesce(sum(reservation.reserved_kg),0),coalesce(sum(reservation.reserved_bags),0) into reserved_kg,reserved_bags from public.stock_reservations reservation
       where reservation.lot_id=lot and reservation.status='ACTIVE' and (p_kind<>'DISPATCH_ORDER' or dispatch_id is distinct from p_id)
       and (p_kind<>'PROCESSING_ORDER' or processing_order_id is distinct from p_id);
     if available_kg is null or kg>available_kg-reserved_kg or bags>available_bags-reserved_bags then raise exception 'Corrected quantities exceed unreserved stock.'; end if;
     if p_kind='PROCESSING_REQUEST' then
       update public.processing_request_lines set requested_kg=kg,requested_bags=bags where id=row_id;
     elsif p_kind='PROCESSING_ORDER' then
       update public.processing_order_inputs set input_kg=kg,input_bags=bags where id=row_id;
       update public.stock_reservations set reserved_kg=kg,reserved_bags=bags where processing_order_id=p_id and lot_id=lot and status='ACTIVE';
     else
       update public.dispatch_lines set quantity_kg=kg,bag_count=bags where id=row_id;
       update public.stock_reservations set reserved_kg=kg,reserved_bags=bags where dispatch_id=p_id and lot_id=lot and status='ACTIVE';
     end if;
   end loop;
   if p_kind='PROCESSING_REQUEST' then
     if p_fields ? 'expectedKg' and (
       (p_fields->>'expectedKg')::numeric is null or (p_fields->>'expectedKg')::numeric<=0
       or (p_fields->>'expectedKg')::numeric::text in ('NaN','Infinity','-Infinity')
       or nullif(btrim(p_fields->>'product'),'') is null or nullif(btrim(p_fields->>'expectedCoffeeType'),'') is null
       or nullif(btrim(p_fields->>'expectedGrade'),'') is null) then raise exception 'Valid expected production, product, coffee type and grade are required.'; end if;
     update public.processing_requests set notes=nullif(btrim(p_fields->>'notes'),''),
       product=coalesce(nullif(btrim(p_fields->>'product'),''),product),
       expected_kg=coalesce((p_fields->>'expectedKg')::numeric,expected_kg),
       expected_coffee_type=coalesce(nullif(btrim(p_fields->>'expectedCoffeeType'),''),expected_coffee_type),
       expected_grade=coalesce(nullif(btrim(p_fields->>'expectedGrade'),''),expected_grade),
       requested_kg=(select sum(requested_kg) from public.processing_request_lines where request_id=p_id),
       requested_bags=(select sum(requested_bags) from public.processing_request_lines where request_id=p_id) where id=p_id;
   elsif p_kind='PROCESSING_ORDER' then
     update public.processing_orders set input_kg=(select sum(input_kg) from public.processing_order_inputs where order_id=p_id) where id=p_id;
   else
     update public.dispatch_orders set quantity_kg=(select sum(quantity_kg) from public.dispatch_lines where dispatch_id=p_id),
       bag_count=(select sum(bag_count) from public.dispatch_lines where dispatch_id=p_id),notes=nullif(btrim(p_fields->>'notes'),'') where id=p_id;
   end if;
 elsif p_kind='LABOUR' then
   kg:=(p_fields->>'quantity')::numeric;
   if kg is null or kg<=0 or kg::text in ('NaN','Infinity','-Infinity') or length(btrim(coalesce(p_fields->>'activity','')))<2
     or (p_fields->>'cost')::numeric is null or (p_fields->>'cost')::numeric<0 or (p_fields->>'cost')::numeric::text in ('NaN','Infinity','-Infinity') then raise exception 'Enter a valid activity, quantity and worker cost.'; end if;
   update public.labour_records set activity=btrim(p_fields->>'activity'),quantity=kg,internal_cost_etb=round((p_fields->>'cost')::numeric,2),
     client_charge_etb=round((p_fields->>'cost')::numeric,2)+charge_addition_etb,note=p_fields->>'notes',approval_status='PENDING' where id=p_id;
 else
   update public.ownership_transfer_requests set signed_instruction_path=btrim(p_fields->>'evidence'),status='PENDING' where id=p_id;
 end if;
 perform private.record_operation_event(p_kind,p_id,'CORRECTED',public.operation_record_context(p_kind,p_id),p_fields->>'reason');
end; $$;
notify pgrst,'reload schema';
