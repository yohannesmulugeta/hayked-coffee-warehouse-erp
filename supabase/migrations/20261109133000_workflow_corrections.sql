insert into public.operation_review_policy(kind,reviewer_roles) values ('TRANSFORM_JOB',array['system_admin','warehouse_manager']);
-- Correction preserves the source number and every prior submitted/decided version.
create function public.save_processing_request(p_header jsonb,p_lines jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb;
begin
 perform private.assert_operation_client((p_header->>'clientId')::uuid);
 result:=public.create_processing_request(p_header,p_lines);
 perform private.record_operation_event('PROCESSING_REQUEST',(result->>'id')::uuid,'DRAFT_SAVED',public.operation_record_context('PROCESSING_REQUEST',(result->>'id')::uuid));
 return result;
end; $$;
revoke all on function public.save_processing_request(jsonb,jsonb) from public,anon;
grant execute on function public.save_processing_request(jsonb,jsonb) to authenticated;

create function public.correct_operation_draft(p_kind text,p_id uuid,p_fields jsonb)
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
     update public.processing_requests set notes=nullif(btrim(p_fields->>'notes'),''),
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
revoke all on function public.correct_operation_draft(text,uuid,jsonb) from public,anon;
grant execute on function public.correct_operation_draft(text,uuid,jsonb) to authenticated;

-- Never mark a mismatched load or machine intake as approved without applying a resolved revision.
do $migration$
declare definition text;
begin
 definition:=pg_get_functiondef('public.decide_quantity_check(uuid,text,text)'::regprocedure);
 definition:=replace(definition,'  update public.quantity_checks set status = p_decision',
 $guard$  if p_decision='APPROVED' and v_check.stage in ('PROCESSING_INTAKE','DISPATCH_EXIT')
   and (v_check.expected_kg<>v_check.measured_kg or v_check.expected_bags<>v_check.measured_bags) then
   raise exception 'Quantity difference remains on hold. Return it for correction and resolve the planned quantity before approval.';
  end if;
  update public.quantity_checks set status = p_decision$guard$);
 execute definition;
end $migration$;

notify pgrst,'reload schema';

-- Accept configured reviewer roles in posting helpers; actual decisions remain policy-checked.
do $migration$
declare f record; definition text;
begin
 for f in select p.oid from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public'
   and p.proname in ('approve_dispatch','approve_and_queue_processing_request','transition_processing_request','queue_processing_request','start_processing_order_with_intake','complete_processing_order_v2','post_dispatch_v2','next_erp_number','decide_coffee_transform') loop
   definition:=pg_get_functiondef(f.oid);
   definition:=regexp_replace(definition,'perform private.require_role\([^;]*\);',
     'perform private.require_role(''system_admin'',''warehouse_manager'',''warehouse_officer'',''processing_supervisor'',''quality_manager'',''finance_officer'');','g');
   definition:=replace(definition,
     'status = case when quantity_kg - v_input.input_kg <= 0.01 then ''CLOSED'' else ''IN_PROCESS'' end',
     'status = case when quantity_kg-v_input.input_kg=0 and bag_count-v_input.input_bags=0 then ''CLOSED'' when lot_category=''ARRIVAL'' then ''ARRIVAL_IN_STORAGE'' else ''PROCESSED'' end');
   if definition like '%v_request.status = ''SUBMITTED'' and target_status in%' then
     definition:=replace(definition,'  if v_request.status = ''DRAFT''',
       $guard$  perform private.assert_operation_client(v_request.client_id);
  if target_status in ('APPROVED','REJECTED') and not private.can_review_operation('PROCESSING_REQUEST',v_request.created_by) then raise exception 'Independent authorized request approval is required.'; end if;
  if target_status='SUBMITTED' and v_request.created_by<>(select auth.uid()) then raise exception 'The original recorder must submit this request.'; end if;
  if v_request.status = 'DRAFT'$guard$);
   end if;
   execute definition;
 end loop;
end $migration$;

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
   when 'PROCESSING_ORDER' then 'processing_orders' when 'DISPATCH_ORDER' then 'dispatch_orders'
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
 elsif p_kind='TRANSFORM_JOB' then perform 1 from public.coffee_transform_jobs where id=p_id for update;
 elsif p_kind='CREDIT_OVERRIDE' then perform 1 from public.credit_overrides where id=p_id for update;
 elsif p_kind='INVOICE_ADJUSTMENT' then perform 1 from public.invoice_adjustments where id=p_id for update;
 elsif p_kind='OWNERSHIP_TRANSFER' then perform 1 from public.ownership_transfer_requests where id=p_id for update;
 elsif p_kind='LABOUR' then perform 1 from public.labour_records where id=p_id for update;
 elsif p_kind='SERVICE' then perform 1 from public.service_jobs where id=p_id for update;
 else raise exception 'Use the applicable service or financial review action.'; end if;
 context:=public.operation_record_context(p_kind,p_id);source:=context->'source';target:=(context->>'sourceId')::uuid;policy:=context->>'policyKind';
 if context->>'version' is distinct from p_version then raise exception 'This record changed while you reviewed it. Reload and check the latest version.'; end if;
 if not (context->>'canReview')::boolean then raise exception 'An authorized independent reviewer is required.'; end if;
 if p_kind='TRANSFORM_JOB' then
   result:=public.decide_coffee_transform(p_id,case when p_decision='APPROVED' then 'APPROVED' else 'REJECTED' end,p_note);
 elsif p_kind='CREDIT_OVERRIDE' then
   result:=public.decide_credit_override(p_id,case when p_decision='APPROVED' then 'APPROVED' else 'REJECTED' end);
 elsif p_kind='INVOICE_ADJUSTMENT' then
   result:=private.review_invoice_credit(p_id,p_decision,p_note);
 elsif p_kind='OWNERSHIP_TRANSFER' then
   result:=private.review_ownership_request(p_id,p_decision,p_note);
 elsif p_kind in ('LABOUR','SERVICE') then
   result:=private.review_work_charge(p_kind,p_id,p_decision,p_note);
 elsif p_kind='QUANTITY_CHECK' then
   result:=public.decide_quantity_check(p_id,case when p_decision='APPROVED' then 'APPROVED' else 'REJECTED' end,p_note);
   if policy='DISPATCH_EXIT' and p_decision='RETURNED' and exists(
     select 1 from public.quantity_checks q where q.id=p_id
     and (q.expected_kg<>q.measured_kg or q.expected_bags<>q.measured_bags)) then
     update public.dispatch_orders set status='DRAFT',approved_by=null,correction_reason=p_note where id=target;
   end if;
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
   union all select 'TRANSFORM_JOB',j.id,'TRANSFORM_JOB',j.client_id,j.recorded_by,j.created_at,j.evidence_reference,j.recorded_by from public.coffee_transform_jobs j where j.status='PENDING'
   union all select 'CREDIT_OVERRIDE',c.id,'CREDIT_RELEASE',d.client_id,c.requested_by,c.created_at,d.dispatch_number,c.requested_by from public.credit_overrides c join public.dispatch_orders d on d.id=c.dispatch_id where c.status='PENDING'
   union all select 'INVOICE_ADJUSTMENT',r.id,'INVOICE_ADJUSTMENT',r.client_id,r.prepared_by,r.created_at,r.credit_note_number,r.prepared_by from public.invoice_adjustments r where r.status='PENDING'
   union all select 'OWNERSHIP_TRANSFER',r.id,'OWNERSHIP_TRANSFER',r.source_client_id,r.prepared_by,r.created_at,r.transfer_number,r.prepared_by from public.ownership_transfer_requests r where r.status='PENDING'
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

create or replace function public.decide_credit_override(p_credit_id uuid,p_decision text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare credit public.credit_overrides; client uuid;
begin
 select * into credit from public.credit_overrides where id=p_credit_id for update;
 if not found or credit.status<>'PENDING' then raise exception 'Only pending credit clearance can be reviewed.'; end if;
 select client_id into client from public.dispatch_orders where id=credit.dispatch_id;
 perform private.assert_operation_client(client);
 if p_decision not in ('APPROVED','REJECTED') or not private.can_review_operation('CREDIT_RELEASE',credit.requested_by) then raise exception 'An authorized independent Finance reviewer is required.'; end if;
 update public.credit_overrides set status=p_decision,decided_by=(select auth.uid()),decided_at=now() where id=credit.id;
 update public.dispatch_orders set credit_approved=p_decision='APPROVED' where id=credit.dispatch_id;
 return jsonb_build_object('id',credit.id,'status',p_decision);
end; $$;
-- Decisions must retain a full source snapshot, version and review note.
revoke execute on function public.decide_quantity_check(uuid,text,text),public.approve_dispatch(uuid),
 public.approve_and_queue_processing_request(uuid),public.decide_approval(uuid,text,text),public.decide_credit_override(uuid,text)
 from authenticated;
