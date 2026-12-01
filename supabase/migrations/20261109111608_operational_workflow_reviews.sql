-- Operational review policy, immutable decision evidence and paper-form fields.
-- Historical stock, invoices and posted labour prices retain their recorded values.
create table public.operation_review_policy (
  kind text primary key,
  reviewer_roles text[] not null check (cardinality(reviewer_roles) > 0),
  updated_by uuid references public.profiles(id),
  updated_at timestamptz not null default now()
);
insert into public.operation_review_policy(kind,reviewer_roles) values
 ('ARRIVAL',array['system_admin','warehouse_manager']),
 ('PROCESSING_REQUEST',array['system_admin','warehouse_manager','processing_supervisor']),
 ('PROCESSING_INTAKE',array['system_admin','warehouse_manager','processing_supervisor']),
 ('PROCESSING_OUTPUT',array['system_admin','warehouse_manager','processing_supervisor']),
 ('DISPATCH',array['system_admin','warehouse_manager']),
 ('DISPATCH_EXIT',array['system_admin','warehouse_manager']),
 ('LABOUR',array['system_admin','warehouse_manager','finance_officer']),
 ('SERVICE_REQUEST',array['system_admin','warehouse_manager','processing_supervisor']),
 ('SERVICE_COMPLETION',array['system_admin','warehouse_manager','processing_supervisor']),
 ('CREDIT_RELEASE',array['system_admin','finance_officer']),
 ('PROCESSING_EXCEPTION',array['system_admin','warehouse_manager','processing_supervisor']),
 ('OWNERSHIP_TRANSFER',array['system_admin','warehouse_manager']),
 ('INVOICE_ADJUSTMENT',array['system_admin','finance_officer']);

create table public.operation_review_events (
 id uuid primary key default gen_random_uuid(),
 kind text not null,
 reference_id uuid not null,
 action text not null,
 actor_id uuid not null references public.profiles(id),
 organization_id uuid not null references public.organizations(id),
 note text,
 snapshot jsonb not null,
 occurred_at timestamptz not null default now()
);
create index operation_review_events_reference on public.operation_review_events(kind,reference_id,occurred_at);
alter table public.operation_review_policy enable row level security;
alter table public.operation_review_events enable row level security;
create policy operation_review_policy_read on public.operation_review_policy for select to authenticated using (true);
create policy operation_review_events_read on public.operation_review_events for select to authenticated
 using (organization_id=(select organization_id from public.profiles where id=(select auth.uid())));
revoke all on public.operation_review_policy,public.operation_review_events from public,anon,authenticated;
grant select on public.operation_review_policy,public.operation_review_events to authenticated;

create function private.assert_operation_client(p_client_id uuid)
returns void language plpgsql stable security definer set search_path='' as $$
begin
 if not exists(select 1 from public.clients c join public.profiles p on p.organization_id=c.organization_id
   where c.id=p_client_id and p.id=(select auth.uid()) and p.active) then
   raise exception 'This record is unavailable to your organization.';
 end if;
end; $$;
create function private.can_review_operation(p_kind text,p_preparer uuid,p_recorder uuid default null)
returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.profiles p join public.operation_review_policy r on r.kind=p_kind
 where p.id=(select auth.uid()) and p.active and p.role=any(r.reviewer_roles)
 and p.id is distinct from p_preparer and p.id is distinct from p_recorder);
$$;
create function private.record_operation_event(p_kind text,p_reference_id uuid,p_action text,p_snapshot jsonb,p_note text default null)
returns void language plpgsql security definer set search_path='' as $$
begin
 insert into public.operation_review_events(kind,reference_id,action,actor_id,organization_id,note,snapshot)
 select p_kind,p_reference_id,p_action,p.id,p.organization_id,nullif(btrim(p_note),''),p_snapshot
 from public.profiles p where p.id=(select auth.uid()) and p.active;
 if not found then raise exception 'An active staff account is required.'; end if;
end; $$;
revoke all on function private.assert_operation_client(uuid),private.can_review_operation(text,uuid,uuid),
 private.record_operation_event(text,uuid,text,jsonb,text) from public,anon,authenticated;

create function public.set_operation_review_policy(p_kind text,p_roles text[])
returns void language plpgsql security definer set search_path='' as $$
begin
 perform private.require_role('system_admin');
 if p_roles is null or cardinality(p_roles)=0 or exists(select 1 from unnest(p_roles) r
   where r not in ('system_admin','warehouse_manager','warehouse_officer','processing_supervisor','quality_manager','finance_officer')) then
   raise exception 'Choose at least one authorized staff role.';
 end if;
 update public.operation_review_policy set reviewer_roles=p_roles,updated_by=(select auth.uid()),updated_at=now() where kind=p_kind;
 if not found then raise exception 'Unknown review category.'; end if;
 perform private.record_audit('REVIEW_POLICY_UPDATED','REVIEW_POLICY',md5(p_kind)::uuid,jsonb_build_object('kind',p_kind,'roles',p_roles));
end; $$;
revoke all on function public.set_operation_review_policy(text,text[]) from public,anon;
grant execute on function public.set_operation_review_policy(text,text[]) to authenticated;

alter table public.warehouse_receipts
 add column if not exists trailer_plate text,
 add column if not exists paper_note_number text,
 add column if not exists arrival_purpose text,
 add column if not exists declared_bags integer check (declared_bags > 0),
 add column if not exists declared_weight_kg numeric(16,3) check (declared_weight_kg > 0),
 add column if not exists empty_bag_weight_kg numeric(16,3) not null default 0 check (empty_bag_weight_kg >= 0),
 add column if not exists vehicle_tare_weight_kg numeric(16,3) check (vehicle_tare_weight_kg >= 0),
 add column if not exists correction_reason text;
-- Existing tare stays the historical total deduction. New forms separately record its two components.
alter table public.dispatch_orders
 add column if not exists vehicle_plate text,
 add column if not exists trailer_plate text,
 add column if not exists driver_name text,
 add column if not exists gross_weight_kg numeric(16,3),
 add column if not exists vehicle_tare_weight_kg numeric(16,3),
 add column if not exists empty_bag_weight_kg numeric(16,3),
 add column if not exists correction_reason text;

create function public.save_receipt_details(p_receipt_id uuid,p_details jsonb)
returns void language plpgsql security definer set search_path='' as $$
declare r public.warehouse_receipts; w public.warehouses;
begin
 perform private.require_role('system_admin','warehouse_manager','warehouse_officer');
 select * into r from public.warehouse_receipts where id=p_receipt_id for update;
 if not found or r.status<>'DRAFT' then raise exception 'Only a saved draft receipt can be edited.'; end if;
 perform private.assert_operation_client(r.client_id);
 select * into w from public.warehouses where id=(p_details->>'warehouseId')::uuid and active;
 if not found or w.organization_id<>(select organization_id from public.profiles where id=(select auth.uid())) then
   raise exception 'Choose an active warehouse in your organization.';
 end if;
 if p_details->>'vehicleTareWeightKg' is null or p_details->>'emptyBagWeightKg' is null or p_details->>'vehicleTareWeightKg' in ('NaN','Infinity','-Infinity') or p_details->>'emptyBagWeightKg' in ('NaN','Infinity','-Infinity') or (p_details->>'vehicleTareWeightKg')::numeric < 0 or (p_details->>'emptyBagWeightKg')::numeric < 0
   or abs(r.tare_weight_kg-(p_details->>'vehicleTareWeightKg')::numeric-(p_details->>'emptyBagWeightKg')::numeric)>0.01 then
   raise exception 'The total tare must include both empty vehicle and empty bag weights.';
 end if;
 update public.warehouse_receipts set warehouse_id=w.id,
   trailer_plate=nullif(btrim(p_details->>'trailerPlate'),''),paper_note_number=nullif(btrim(p_details->>'paperNoteNumber'),''),
   arrival_purpose=nullif(btrim(p_details->>'arrivalPurpose'),''),declared_bags=(p_details->>'declaredBags')::integer,
   declared_weight_kg=(p_details->>'declaredWeightKg')::numeric,
   empty_bag_weight_kg=(p_details->>'emptyBagWeightKg')::numeric,
   vehicle_tare_weight_kg=(p_details->>'vehicleTareWeightKg')::numeric
 where id=p_receipt_id;
end; $$;
revoke all on function public.save_receipt_details(uuid,jsonb) from public,anon;
grant execute on function public.save_receipt_details(uuid,jsonb) to authenticated;

create function public.submit_receipt_for_review(p_receipt_id uuid)
returns void language plpgsql security definer set search_path='' as $$
declare r public.warehouse_receipts;
begin
 select * into r from public.warehouse_receipts where id=p_receipt_id for update;
 if not found or r.status<>'DRAFT' then raise exception 'Only a draft receipt can be submitted.'; end if;
 perform private.assert_operation_client(r.client_id);
 if r.prepared_by<>(select auth.uid()) then raise exception 'The original recorder must submit this receipt.'; end if;
 if r.declared_bags is null or r.declared_bags<=0 or r.declared_weight_kg is null or r.declared_weight_kg<=0 or r.declared_weight_kg::text in ('NaN','Infinity','-Infinity') or nullif(btrim(r.weighbridge_reference),'') is null then
   raise exception 'Record delivery-document quantities and the weighing evidence before submission.';
 end if;
 if (r.declared_bags<>r.bag_count or abs(r.declared_weight_kg-r.net_weight_kg)>0.01)
   and length(btrim(coalesce(r.correction_reason,'')))<5 then
   raise exception 'Explain the difference between declared and received quantities before submission.';
 end if;
 perform public.transition_grn(r.id,'SUBMITTED');
 perform public.submit_quantity_check('ARRIVAL',r.id,r.declared_weight_kg,r.declared_bags,
   r.net_weight_kg,r.bag_count,r.weighbridge_reference,r.correction_reason,'{}');
 perform private.record_operation_event('WAREHOUSE_RECEIPT',r.id,'SUBMITTED',public.operation_record_context('WAREHOUSE_RECEIPT',r.id));
end; $$;
revoke all on function public.submit_receipt_for_review(uuid) from public,anon;
grant execute on function public.submit_receipt_for_review(uuid) to authenticated;

create function public.save_dispatch_transport(p_dispatch_id uuid,p_details jsonb)
returns void language plpgsql security definer set search_path='' as $$
declare d public.dispatch_orders;
begin
 perform private.require_role('system_admin','warehouse_manager','warehouse_officer');
 select * into d from public.dispatch_orders where id=p_dispatch_id for update;
 if not found or d.status not in ('DRAFT','APPROVED') then raise exception 'Transport can be recorded on a draft or approved dispatch.'; end if;
 perform private.assert_operation_client(d.client_id);
 if exists(select 1 from public.quantity_checks where stage='DISPATCH_EXIT' and reference_id=d.id and status in ('PENDING','APPROVED')) then
   raise exception 'Return the exit check for correction before changing the transport details.';
 end if;
 if p_details->>'grossWeightKg' is null or p_details->>'vehicleTareWeightKg' is null or p_details->>'emptyBagWeightKg' is null or p_details->>'grossWeightKg' in ('NaN','Infinity','-Infinity') or p_details->>'vehicleTareWeightKg' in ('NaN','Infinity','-Infinity') or p_details->>'emptyBagWeightKg' in ('NaN','Infinity','-Infinity') or (p_details->>'grossWeightKg')::numeric <= 0 or (p_details->>'vehicleTareWeightKg')::numeric < 0
   or (p_details->>'emptyBagWeightKg')::numeric < 0 then raise exception 'Record valid gross, vehicle and empty-bag weights.'; end if;
 update public.dispatch_orders set vehicle_plate=nullif(btrim(p_details->>'truckPlate'),''),
   trailer_plate=nullif(btrim(p_details->>'trailerPlate'),''),driver_name=nullif(btrim(p_details->>'driverName'),''),
   gross_weight_kg=(p_details->>'grossWeightKg')::numeric,
   vehicle_tare_weight_kg=(p_details->>'vehicleTareWeightKg')::numeric,
   empty_bag_weight_kg=(p_details->>'emptyBagWeightKg')::numeric where id=d.id;
end; $$;
revoke all on function public.save_dispatch_transport(uuid,jsonb) from public,anon;
grant execute on function public.save_dispatch_transport(uuid,jsonb) to authenticated;

create function private.check_dispatch_exit_weights()
returns trigger language plpgsql security definer set search_path='' as $$
declare d public.dispatch_orders;
begin
 if new.stage='DISPATCH_EXIT' then
   select * into d from public.dispatch_orders where id=new.reference_id;
   if nullif(btrim(d.vehicle_plate),'') is null or d.gross_weight_kg is null or d.vehicle_tare_weight_kg is null
     or d.empty_bag_weight_kg is null or abs(d.gross_weight_kg-d.vehicle_tare_weight_kg-d.empty_bag_weight_kg-new.measured_kg)>0.01 then
     raise exception 'Save the truck and weighing breakdown, matching the actual exit net weight, before review.';
   end if;
 end if;
 return new;
end; $$;
revoke all on function private.check_dispatch_exit_weights() from public,anon,authenticated;
create trigger dispatch_exit_weight_evidence before insert on public.quantity_checks
 for each row execute function private.check_dispatch_exit_weights();

-- A depleted batch remains in history and can still be found by number.
create function private.close_depleted_batch()
returns trigger language plpgsql set search_path='' as $$
begin
 if new.quantity_kg=0 and new.bag_count=0 and new.status not in ('REVERSED','DISPATCHED','CLOSED') then new.status:='CLOSED'; end if;
 return new;
end; $$;
revoke all on function private.close_depleted_batch() from public,anon,authenticated;
create trigger close_depleted_batch before update of quantity_kg,bag_count,status on public.coffee_lots
 for each row execute function private.close_depleted_batch();

create function public.operation_record_context(p_kind text,p_id uuid)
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
   when 'OWNERSHIP_TRANSFER' then 'ownership_transfer_requests' else null end;
 if table_name is null or to_regclass('public.'||table_name) is null then raise exception 'This record type is unavailable.'; end if;
 execute format('select to_jsonb(r) from public.%I r where r.id=$1',table_name) into source using target_id;
 if source is null then raise exception 'The source record could not be loaded. Approval is unavailable.'; end if;
 client:=coalesce((source->>'client_id')::uuid,(source->>'source_client_id')::uuid);
 perform private.assert_operation_client(client);
 if p_kind in ('INVOICE','PAYMENT','INVOICE_ADJUSTMENT') and actor_role not in ('system_admin','warehouse_manager','finance_officer','auditor') then
   raise exception 'Your role cannot review financial records.';
 end if;
 preparer:=coalesce((source->>'prepared_by')::uuid,(source->>'created_by')::uuid,(source->>'recorded_by')::uuid);
 recorder:=coalesce((pending_check->>'recorded_by')::uuid,(source->>'completed_by')::uuid);
 policy_kind:=coalesce(policy_kind,case p_kind when 'WAREHOUSE_RECEIPT' then 'ARRIVAL'
   when 'DISPATCH_ORDER' then 'DISPATCH' when 'SERVICE' then
     case when source->>'status'='COMPLETION_SUBMITTED' then 'SERVICE_COMPLETION' else 'SERVICE_REQUEST' end
   else p_kind end);
 if p_kind='PROCESSING_REQUEST' then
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
 elsif p_kind='INVOICE' then
   related:=related||jsonb_build_object('payments',coalesce((select jsonb_agg(to_jsonb(p) order by p.paid_at,p.id)
     from public.payments p where p.invoice_id=target_id),'[]'::jsonb));
 end if;
 if p_kind in ('WAREHOUSE_RECEIPT','PROCESSING_ORDER','DISPATCH_ORDER') then
   related:=related||jsonb_build_object('quantity_check_history',coalesce((select jsonb_agg(to_jsonb(q) order by q.recorded_at,q.id)
     from public.quantity_checks q where q.reference_id=target_id),'[]'::jsonb));
 end if;
 select coalesce(jsonb_agg(to_jsonb(d) order by d.created_at,d.id),'[]'::jsonb) into docs from public.documents d
 where d.reference_id in (p_id,target_id,(source->>'request_id')::uuid) and d.status<>'DELETED';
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
   source->>'lot_number',source->>'labour_number',source->>'job_number',source->>'invoice_number',source->>'payment_number',source->>'transfer_number',source->>'credit_note_number');
 return jsonb_build_object('kind',requested_kind,'recordKind',p_kind,'id',p_id,'sourceId',target_id,'title',title,
   'source',source,'related',related,'references',refs,'documents',docs,'history',history,
   'canReview',private.can_review_operation(policy_kind,preparer,recorder),
   'policyKind',policy_kind,'reviewerRoles',(select reviewer_roles from public.operation_review_policy where kind=policy_kind),
   'version',md5(jsonb_build_object('source',source,'related',related,'documents',docs)::text));
end; $$;
revoke all on function public.operation_record_context(text,uuid) from public,anon;
grant execute on function public.operation_record_context(text,uuid) to authenticated;

create function public.review_operation(p_kind text,p_id uuid,p_decision text,p_note text,p_version text)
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
 else raise exception 'Use the applicable service or financial review action.'; end if;
 context:=public.operation_record_context(p_kind,p_id);source:=context->'source';target:=(context->>'sourceId')::uuid;policy:=context->>'policyKind';
 if context->>'version' is distinct from p_version then raise exception 'This record changed while you reviewed it. Reload and check the latest version.'; end if;
 if not (context->>'canReview')::boolean then raise exception 'An authorized independent reviewer is required.'; end if;
 if p_kind='QUANTITY_CHECK' then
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
revoke all on function public.review_operation(text,uuid,text,text,text) from public,anon;
grant execute on function public.review_operation(text,uuid,text,text,text) to authenticated;

notify pgrst,'reload schema';


create or replace function public.transition_grn(
  receipt_id uuid,
  target_status text,
  lot_number text default null,
  reversal_reason text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  receipt public.warehouse_receipts;
  lot public.coffee_lots;
  original_movement public.stock_movements;
begin
  perform private.require_role('system_admin', 'warehouse_manager', 'warehouse_officer', 'finance_officer', 'processing_supervisor', 'quality_manager');
  select * into receipt from public.warehouse_receipts where id = receipt_id for update;
  if not found then raise exception 'Warehouse receipt not found'; end if;
  perform private.assert_operation_client(receipt.client_id);
  if target_status in ('SUBMITTED','POSTED') and not private.has_role('system_admin','warehouse_manager','warehouse_officer')
    and not private.can_review_operation('ARRIVAL',receipt.prepared_by) then raise exception 'Your role cannot submit or post this receipt.'; end if;

  if receipt.status = 'DRAFT' and target_status = 'SUBMITTED' then
    update public.warehouse_receipts set status = 'SUBMITTED' where id = receipt_id;
  elsif receipt.status = 'SUBMITTED' and target_status = 'APPROVED' then
    if not private.can_review_operation('ARRIVAL',receipt.prepared_by) then raise exception 'An authorized independent reviewer is required.'; end if;
    if receipt.prepared_by = (select auth.uid()) then raise exception 'The preparer cannot approve the same GRN'; end if;
    update public.warehouse_receipts set status = 'APPROVED', approved_by = (select auth.uid()) where id = receipt_id;
  elsif receipt.status = 'APPROVED' and target_status = 'POSTED' then
    if nullif(btrim(lot_number), '') is null then raise exception 'Lot number is required for posting'; end if;

    -- Explicit assignment of 'ARRIVAL' category upon GRN posting
    insert into public.coffee_lots (
      lot_number, warehouse_id, client_id, receipt_id, coffee_type, ownership_type, lot_category, bag_count, quantity_kg, section, status
    ) values (
      lot_number, receipt.warehouse_id, receipt.client_id, receipt.id, receipt.coffee_type, 'CLIENT', 'ARRIVAL',
      receipt.bag_count, receipt.net_weight_kg, receipt.section, 'ARRIVAL_IN_STORAGE'
    ) returning * into lot;

    insert into public.stock_movements (
      lot_id, warehouse_id, client_id, movement_type, quantity_kg, bag_delta,
      reference_type, reference_id, reason, posted_by
    ) values (
      lot.id, receipt.warehouse_id, receipt.client_id, 'RECEIPT', receipt.net_weight_kg,
      receipt.bag_count, 'WAREHOUSE_RECEIPT', receipt.id, 'GRN posted', (select auth.uid())
    );
    update public.warehouse_receipts set status = 'POSTED', posted_at = now() where id = receipt_id;
  elsif receipt.status = 'POSTED' and target_status = 'REVERSED' then
    perform private.require_role('system_admin', 'warehouse_manager');
    if nullif(btrim(reversal_reason), '') is null then raise exception 'A reversal reason is required'; end if;
    select l.* into lot from public.coffee_lots l where l.receipt_id = receipt.id for update;
    select m.* into original_movement from public.stock_movements m
      where m.reference_type = 'WAREHOUSE_RECEIPT' and m.reference_id = receipt.id and m.movement_type = 'RECEIPT';
    if lot.id is null or original_movement.id is null then raise exception 'Posted GRN ledger records are missing'; end if;
    if (select count(*) from public.stock_movements m where m.lot_id = lot.id) <> 1 then
      raise exception 'This GRN has downstream stock activity and cannot be reversed directly';
    end if;
    insert into public.stock_movements (
      lot_id, warehouse_id, client_id, movement_type, quantity_kg, bag_delta,
      reference_type, reference_id, reverses_movement_id, reason, posted_by
    ) values (
      lot.id, lot.warehouse_id, lot.client_id, 'REVERSAL', -original_movement.quantity_kg,
      -original_movement.bag_delta, 'WAREHOUSE_RECEIPT', receipt.id, original_movement.id,
      reversal_reason, (select auth.uid())
    );
    update public.coffee_lots set bag_count = 0, quantity_kg = 0, status = 'REVERSED' where id = lot.id;
    update public.warehouse_receipts set status = 'REVERSED' where id = receipt.id;
  else
    raise exception 'Invalid status transition from % to %', receipt.status, target_status;
  end if;

  perform private.record_audit('GRN_TRANSITION', 'WAREHOUSE_RECEIPT', receipt.id,
    jsonb_build_object('target_status', target_status, 'lot_number', lot_number));
  return jsonb_build_object('id', receipt.id, 'status', target_status, 'lot_number', lot_number);
end;
$$;



create or replace function public.decide_quantity_check(p_check_id uuid, p_decision text, p_note text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_check public.quantity_checks;
  v_result jsonb;
  v_preparer uuid;
  v_client uuid;
begin
  if p_decision not in ('APPROVED', 'REJECTED') then raise exception 'Decision must be approved or rejected.'; end if;
  if length(btrim(coalesce(p_note, ''))) < 5 then raise exception 'A decision note is required.'; end if;
  select * into v_check from public.quantity_checks where id = p_check_id for update;
  if not found or v_check.status <> 'PENDING' then raise exception 'Only a pending check can be decided.'; end if;
  if v_check.recorded_by = (select auth.uid()) then raise exception 'Another staff member must verify this check.'; end if;
  if v_check.stage='ARRIVAL' then
    select prepared_by,client_id into v_preparer,v_client from public.warehouse_receipts where id=v_check.reference_id for update;
  elsif v_check.stage='DISPATCH_EXIT' then
    select prepared_by,client_id into v_preparer,v_client from public.dispatch_orders where id=v_check.reference_id for update;
  else
    select prepared_by,client_id into v_preparer,v_client from public.processing_orders where id=v_check.reference_id for update;
  end if;
  perform private.assert_operation_client(v_client);
  if not private.can_review_operation(v_check.stage,v_preparer,v_check.recorded_by) then
    raise exception 'An authorized reviewer independent of the preparer and measurement recorder is required.';
  end if;
  update public.quantity_checks set status = p_decision, verified_by = (select auth.uid()),
    verified_at = now(), decision_note = btrim(p_note) where id = p_check_id;
  perform private.record_audit('QUANTITY_CHECK_' || p_decision, v_check.stage, v_check.reference_id,
    jsonb_build_object('check_id', p_check_id, 'note', btrim(p_note)));
  if p_decision = 'APPROVED' then
    if v_check.stage = 'ARRIVAL' then
      v_result := public.transition_grn(v_check.reference_id, 'APPROVED', null, null);
      v_result := public.transition_grn(v_check.reference_id, 'POSTED', (select replace(receipt_number,'GRN-','BATCH-') from public.warehouse_receipts where id=v_check.reference_id), null);
    elsif v_check.stage = 'PROCESSING_INTAKE'
      and v_check.expected_kg = v_check.measured_kg
      and v_check.expected_bags = v_check.measured_bags then
      v_result := public.start_processing_order_with_intake(v_check.reference_id, v_check.payload);
    elsif v_check.stage = 'PROCESSING_OUTPUT' then
      v_result := public.complete_processing_order_v2(
        v_check.reference_id, v_check.payload -> 'lines',
        v_check.payload ->> 'lossReason', v_check.evidence_reference,
        coalesce((v_check.payload ->> 'exceptionApproved')::boolean, false)
      );
    elsif v_check.stage = 'DISPATCH_EXIT'
      and v_check.expected_kg = v_check.measured_kg
      and v_check.expected_bags = v_check.measured_bags then
      v_result := public.post_dispatch_v2(v_check.reference_id);
    end if;
  end if;
  if p_decision='REJECTED' and v_check.stage='ARRIVAL' then
    update public.warehouse_receipts set status='DRAFT',approved_by=null,correction_reason=p_note where id=v_check.reference_id;
  end if;
  if p_decision='REJECTED' and v_check.stage='DISPATCH_EXIT' then
    update public.dispatch_orders set correction_reason=p_note where id=v_check.reference_id;
  end if;
  return jsonb_build_object('id', p_check_id, 'status', p_decision,
    'operation', coalesce(v_result, '{}'::jsonb));
end;
$$;


create function private.guard_operation_approver()
returns trigger language plpgsql security definer set search_path='' as $$
declare prep uuid;
begin
 prep:=coalesce((to_jsonb(new)->>'prepared_by')::uuid,(to_jsonb(new)->>'created_by')::uuid);
 if new.approved_by is not null and new.approved_by is distinct from old.approved_by then
   if new.approved_by<>(select auth.uid()) or not private.can_review_operation(tg_argv[0],prep) then
     raise exception 'The authorized approver must review and approve independently using their own account.';
   end if;
 end if;
 return new;
end; $$;
revoke all on function private.guard_operation_approver() from public,anon,authenticated;
create trigger receipt_independent_policy before update of approved_by on public.warehouse_receipts for each row execute function private.guard_operation_approver('ARRIVAL');
create trigger processing_request_independent_policy before update of approved_by on public.processing_requests for each row execute function private.guard_operation_approver('PROCESSING_REQUEST');
create trigger dispatch_independent_policy before update of approved_by on public.dispatch_orders for each row execute function private.guard_operation_approver('DISPATCH');

create function public.save_receipt_workflow(p_receipt jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare r public.warehouse_receipts; w public.warehouses; rid uuid;
begin
 perform private.require_role('system_admin','warehouse_manager','warehouse_officer');
 perform set_config('TimeZone','Africa/Addis_Ababa',true);
 perform private.assert_operation_client((p_receipt->>'clientDatabaseId')::uuid);
 select * into w from public.warehouses where id=(p_receipt->>'warehouseDatabaseId')::uuid and active
   and organization_id=(select organization_id from public.profiles where id=(select auth.uid()));
 if not found then raise exception 'Choose an active warehouse.'; end if;
 rid:=nullif(p_receipt->>'databaseId','')::uuid;
 if rid is null then
   insert into public.warehouse_receipts(receipt_number,warehouse_id,client_id,agreement_id,representative_id,
     arrival_at,coffee_type,bag_count,net_weight_kg,vehicle_plate,prepared_by)
   values(public.next_erp_number('GRN',w.code,extract(year from (p_receipt->>'receivedAt')::timestamptz)::integer),
     w.id,(p_receipt->>'clientDatabaseId')::uuid,(p_receipt->>'agreementDatabaseId')::uuid,
     (p_receipt->>'representativeDatabaseId')::uuid,(p_receipt->>'receivedAt')::timestamptz,
     case when p_receipt->>'coffeeType'='Washed' then 'WASHED' else 'UNWASHED_UG' end,
     (p_receipt->>'bags')::integer,(p_receipt->>'netWeightKg')::numeric,p_receipt->>'truckPlate',(select auth.uid())) returning * into r;
 else
   select * into r from public.warehouse_receipts where id=rid for update;
   if not found or r.status<>'DRAFT' then raise exception 'Only a draft receipt can be edited.'; end if;
   perform private.assert_operation_client(r.client_id);
   if r.prepared_by<>(select auth.uid()) and not private.has_role('system_admin','warehouse_manager') then
     raise exception 'The original preparer or warehouse manager must correct this draft.';
   end if;
 end if;
 perform public.update_grn_draft(receipt_id=>r.id,client_id=>(p_receipt->>'clientDatabaseId')::uuid,
   agreement_id=>(p_receipt->>'agreementDatabaseId')::uuid,representative_id=>(p_receipt->>'representativeDatabaseId')::uuid,
   arrival_at=>(p_receipt->>'receivedAt')::timestamptz,
   coffee_type=>case when p_receipt->>'coffeeType'='Washed' then 'WASHED' else 'UNWASHED_UG' end,
   bag_count=>(p_receipt->>'bags')::integer,net_weight_kg=>(p_receipt->>'netWeightKg')::numeric,
   vehicle_plate=>p_receipt->>'truckPlate',section=>p_receipt->>'section',driver_name=>p_receipt->>'driverName',
   seal_number=>p_receipt->>'sealNumber',weighbridge_reference=>p_receipt->>'weighbridgeRef',origin=>p_receipt->>'origin',
   grade=>p_receipt->>'grade',crop_year=>(p_receipt->>'cropYear')::integer,bag_weight_kg=>(p_receipt->>'bagWeightKg')::numeric,
   gross_weight_kg=>(p_receipt->>'grossWeightKg')::numeric,tare_weight_kg=>(p_receipt->>'tareWeightKg')::numeric,
   moisture_percent=>(p_receipt->>'moisturePercent')::numeric,wet_coffee=>(p_receipt->>'wetCoffee')::boolean);
 perform public.save_receipt_details(r.id,jsonb_build_object('warehouseId',w.id,'trailerPlate',p_receipt->>'trailerPlate',
   'paperNoteNumber',p_receipt->>'paperNoteNumber','arrivalPurpose',p_receipt->>'arrivalPurpose',
   'declaredBags',p_receipt->>'declaredBags','declaredWeightKg',p_receipt->>'declaredWeightKg',
   'emptyBagWeightKg',p_receipt->>'emptyBagWeightKg','vehicleTareWeightKg',p_receipt->>'vehicleTareWeightKg'));
 update public.warehouse_receipts set correction_reason=nullif(btrim(p_receipt->>'correctionReason'),''),
   certification_status=coalesce(p_receipt->>'certificationStatus','NOT_RECORDED'),
   certification_schemes=array(select jsonb_array_elements_text(coalesce(p_receipt->'certificationSchemes','[]'::jsonb))),
   certificate_number=nullif(btrim(p_receipt->>'certificateNumber'),''),certification_issuer=nullif(btrim(p_receipt->>'certificationIssuer'),''),
   certification_valid_from=nullif(p_receipt->>'certificationValidFrom','')::date,
   certification_valid_to=nullif(p_receipt->>'certificationValidTo','')::date where id=r.id;
 perform private.record_operation_event('WAREHOUSE_RECEIPT',r.id,'DRAFT_SAVED',public.operation_record_context('WAREHOUSE_RECEIPT',r.id));
 return jsonb_build_object('id',r.id,'receipt_number',r.receipt_number,'status','DRAFT');
end; $$;
revoke all on function public.save_receipt_workflow(jsonb) from public,anon;
grant execute on function public.save_receipt_workflow(jsonb) to authenticated;

create function public.list_operation_reviews()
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
revoke all on function public.list_operation_reviews() from public,anon;
grant execute on function public.list_operation_reviews() to authenticated;

create function public.submit_dispatch_exit(p_dispatch_id uuid,p_transport jsonb,p_bags integer,p_evidence text,p_difference_reason text default null)
returns uuid language plpgsql security definer set search_path='' as $$
declare kg numeric; check_id uuid;
begin
 perform public.save_dispatch_transport(p_dispatch_id,p_transport);
 kg:=(p_transport->>'grossWeightKg')::numeric-(p_transport->>'vehicleTareWeightKg')::numeric-(p_transport->>'emptyBagWeightKg')::numeric;
 check_id:=public.submit_quantity_check('DISPATCH_EXIT',p_dispatch_id,null,null,kg,p_bags,p_evidence,p_difference_reason,'{}');
 perform private.record_operation_event('QUANTITY_CHECK',check_id,'SUBMITTED',public.operation_record_context('QUANTITY_CHECK',check_id));
 return check_id;
end; $$;
revoke all on function public.submit_dispatch_exit(uuid,jsonb,integer,text,text) from public,anon;
grant execute on function public.submit_dispatch_exit(uuid,jsonb,integer,text,text) to authenticated;
