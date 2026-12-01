-- Ownership changes do not represent a physical warehouse movement or an ECX transfer.
create table public.ownership_transfer_requests (
 id uuid primary key default gen_random_uuid(),transfer_number text not null unique,
 source_lot_id uuid not null references public.coffee_lots(id),
 source_client_id uuid not null references public.clients(id),
 destination_client_id uuid not null references public.clients(id),
 quantity_kg numeric(16,3) not null check(quantity_kg>0),bag_count integer not null check(bag_count>0),
 signed_instruction_path text not null check(length(btrim(signed_instruction_path))>2),
 source_confirmed boolean not null check(source_confirmed),destination_confirmed boolean not null check(destination_confirmed),
 status text not null check(status in ('PENDING','POSTED','RETURNED','REJECTED')),
 prepared_by uuid not null references public.profiles(id),approved_by uuid references public.profiles(id),
 posted_transfer_id uuid unique references public.ownership_transfers(id),review_note text,
 created_at timestamptz not null default now(),check(source_client_id<>destination_client_id)
);
alter table public.ownership_transfer_requests enable row level security;
create policy ownership_requests_read on public.ownership_transfer_requests for select to authenticated using(exists(
 select 1 from public.clients c join public.profiles p on p.organization_id=c.organization_id where c.id=source_client_id and p.id=(select auth.uid()) and p.active));
revoke all on public.ownership_transfer_requests from public,anon,authenticated;
grant select on public.ownership_transfer_requests to authenticated;
create or replace function private.post_reviewed_ownership_transfer(
  p_source_lot_id uuid,
  p_destination_client_id uuid,
  p_quantity_kg numeric,
  p_signed_instruction_path text,
  p_hayked_approved_by uuid,
  p_bag_count integer
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := (select auth.uid());
  v_source_lot public.coffee_lots;
  v_transfer_id uuid;
  v_transfer_number text;
  v_child_lot_id uuid;
  v_bags integer;
  v_reserved_kg numeric;
  v_reserved_bags integer;
  v_child_status text;
begin

  if p_hayked_approved_by is distinct from (select auth.uid()) then raise exception 'The actual reviewer must approve this transfer.'; end if;
  if nullif(btrim(p_signed_instruction_path), '') is null then raise exception 'Signed ownership instruction is required.'; end if;
  if not exists (select 1 from public.clients where id = p_destination_client_id and active) then raise exception 'Active destination client not found.'; end if;
  select * into v_source_lot from public.coffee_lots where id = p_source_lot_id for update;
  if not found then raise exception 'Source coffee lot not found.'; end if;
  if v_source_lot.client_id = p_destination_client_id then raise exception 'Source and destination clients must be different.'; end if;
  if v_source_lot.ownership_type <> 'CLIENT' or v_source_lot.status in ('CLOSED', 'DISPATCHED', 'REVERSED', 'IN_TRANSIT') then
    raise exception 'Only available client-owned stock can be transferred.';
  end if;
  if p_quantity_kg <= 0 or p_quantity_kg > v_source_lot.quantity_kg or v_source_lot.bag_count <= 0 then
    raise exception 'Transfer quantity must be positive and within source stock.';
  end if;
  select coalesce(sum(reserved_kg), 0), coalesce(sum(reserved_bags), 0)
  into v_reserved_kg, v_reserved_bags
  from public.stock_reservations where lot_id = p_source_lot_id and status = 'ACTIVE';
  v_bags:=p_bag_count;
  if v_bags is null or v_bags<=0 or v_bags>v_source_lot.bag_count then raise exception 'Enter the actual bags transferred.'; end if;
  if (p_quantity_kg=v_source_lot.quantity_kg)<>(v_bags=v_source_lot.bag_count) then raise exception 'The remaining bags and weight must both be positive or both zero.'; end if;
  if p_quantity_kg > v_source_lot.quantity_kg - v_reserved_kg or v_bags > v_source_lot.bag_count - v_reserved_bags then
    raise exception 'Ownership transfer exceeds unreserved source stock.';
  end if;
  v_transfer_number := replace(public.next_erp_number('DOCUMENT', 'GEL', extract(year from current_date)::integer),'DOC-','OWN-');
  v_child_status := case when v_source_lot.lot_category = 'ARRIVAL' then 'ARRIVAL_IN_STORAGE' else 'PROCESSED' end;
  insert into public.coffee_lots (
    lot_number, receipt_id, parent_lot_id, client_id, warehouse_id, coffee_type,
    ownership_type, lot_category, bag_count, quantity_kg, section, status
  ) values (
    v_transfer_number || '-LOT', v_source_lot.receipt_id, v_source_lot.id,
    p_destination_client_id, v_source_lot.warehouse_id, v_source_lot.coffee_type,
    'CLIENT', v_source_lot.lot_category, v_bags, p_quantity_kg, v_source_lot.section, v_child_status
  ) returning id into v_child_lot_id;
  insert into public.ownership_transfers (
    transfer_number, source_lot_id, child_lot_id, source_client_id, destination_client_id,
    quantity_kg, signed_instruction_path, source_approved_at, destination_accepted_at,
    hayked_approved_by, status, posted_at
  ) values (
    v_transfer_number, p_source_lot_id, v_child_lot_id, v_source_lot.client_id,
    p_destination_client_id, p_quantity_kg, btrim(p_signed_instruction_path), now(), now(),
    p_hayked_approved_by, 'POSTED', now()
  ) returning id into v_transfer_id;
  insert into public.stock_movements (
    lot_id, warehouse_id, client_id, movement_type, quantity_kg, bag_delta,
    reference_type, reference_id, reason, posted_by
  ) values
    (p_source_lot_id, v_source_lot.warehouse_id, v_source_lot.client_id,
      'OWNERSHIP_OUT', -p_quantity_kg, -v_bags, 'OWNERSHIP_TRANSFER', v_transfer_id,
      'Ownership transferred out', v_user_id),
    (v_child_lot_id, v_source_lot.warehouse_id, p_destination_client_id,
      'OWNERSHIP_IN', p_quantity_kg, v_bags, 'OWNERSHIP_TRANSFER', v_transfer_id,
      'Ownership transferred in', v_user_id);
  update public.coffee_lots
  set quantity_kg = quantity_kg - p_quantity_kg,
      bag_count = bag_count - v_bags,
      status = case when quantity_kg - p_quantity_kg <= 0.01 then 'CLOSED' else status end
  where id = p_source_lot_id;
  perform private.record_audit('OWNERSHIP_TRANSFER_POSTED', 'OWNERSHIP_TRANSFER', v_transfer_id,
    jsonb_build_object('source_lot_id', p_source_lot_id, 'child_lot_id', v_child_lot_id, 'quantity_kg', p_quantity_kg));
  return v_transfer_id;
end;
$$;
revoke all on function private.post_reviewed_ownership_transfer(uuid,uuid,numeric,text,uuid,integer) from public,anon,authenticated;
revoke execute on function public.post_ownership_transfer(uuid,uuid,numeric,text,uuid) from authenticated;

create function public.request_ownership_transfer(p_source_lot_id uuid,p_destination_client_id uuid,p_quantity_kg numeric,p_bag_count integer,p_signed_instruction_path text,p_source_confirmed boolean,p_destination_confirmed boolean)
returns uuid language plpgsql security definer set search_path='' as $$
declare l public.coffee_lots; request_id uuid; reserved_kg numeric; reserved_bags integer;
begin
 perform private.require_role('system_admin','warehouse_manager','warehouse_officer');
 select * into l from public.coffee_lots where id=p_source_lot_id for update;
 if not found then raise exception 'Source batch unavailable.'; end if;
 perform private.assert_operation_client(l.client_id);
 perform private.assert_operation_client(p_destination_client_id);
 if not coalesce(p_source_confirmed,false) or not coalesce(p_destination_confirmed,false) then raise exception 'Record both parties confirmations.'; end if;
 if l.client_id=p_destination_client_id or l.ownership_type<>'CLIENT' or l.status in ('CLOSED','DISPATCHED','REVERSED','IN_TRANSIT') then raise exception 'Select eligible stock and a different client.'; end if;
 select coalesce(sum(reservation.reserved_kg),0),coalesce(sum(reservation.reserved_bags),0) into reserved_kg,reserved_bags from public.stock_reservations reservation where reservation.lot_id=l.id and reservation.status='ACTIVE';
 if p_quantity_kg is null or p_quantity_kg<=0 or p_quantity_kg::text in ('NaN','Infinity','-Infinity') or p_quantity_kg>l.quantity_kg-reserved_kg or p_bag_count is null or p_bag_count<=0 or p_bag_count>l.bag_count-reserved_bags then raise exception 'Transfer exceeds available bags or weight.'; end if;
 insert into public.ownership_transfer_requests(transfer_number,source_lot_id,source_client_id,destination_client_id,quantity_kg,bag_count,signed_instruction_path,source_confirmed,destination_confirmed,status,prepared_by)
 values(replace(public.next_erp_number('DOCUMENT'),'DOC-','OTR-'),l.id,l.client_id,p_destination_client_id,p_quantity_kg,p_bag_count,btrim(p_signed_instruction_path),true,true,'PENDING',(select auth.uid())) returning id into request_id;
 perform private.record_operation_event('OWNERSHIP_TRANSFER',request_id,'SUBMITTED',public.operation_record_context('OWNERSHIP_TRANSFER',request_id));
 return request_id;
end; $$;
revoke all on function public.request_ownership_transfer(uuid,uuid,numeric,integer,text,boolean,boolean) from public,anon;
grant execute on function public.request_ownership_transfer(uuid,uuid,numeric,integer,text,boolean,boolean) to authenticated;

create function private.review_ownership_request(p_id uuid,p_decision text,p_note text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare r public.ownership_transfer_requests; posted uuid;
begin
 select * into r from public.ownership_transfer_requests where id=p_id for update;
 if not found or r.status<>'PENDING' then raise exception 'Only a pending ownership request can be reviewed.'; end if;
 perform private.assert_operation_client(r.source_client_id);
 perform private.assert_operation_client(r.destination_client_id);
 if not private.can_review_operation('OWNERSHIP_TRANSFER',r.prepared_by) then raise exception 'An authorized independent reviewer is required.'; end if;
 if p_decision='APPROVED' then
   posted:=private.post_reviewed_ownership_transfer(r.source_lot_id,r.destination_client_id,r.quantity_kg,r.signed_instruction_path,(select auth.uid()),r.bag_count);
 end if;
 update public.ownership_transfer_requests set status=case when p_decision='APPROVED' then 'POSTED' else p_decision end,
   posted_transfer_id=posted,approved_by=case when p_decision='APPROVED' then (select auth.uid()) end,review_note=p_note where id=r.id;
 return jsonb_build_object('posted_transfer_id',posted);
end; $$;
revoke all on function private.review_ownership_request(uuid,text,text) from public,anon,authenticated;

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
 elsif p_kind='OWNERSHIP_TRANSFER' then perform 1 from public.ownership_transfer_requests where id=p_id for update;
 elsif p_kind='LABOUR' then perform 1 from public.labour_records where id=p_id for update;
 elsif p_kind='SERVICE' then perform 1 from public.service_jobs where id=p_id for update;
 else raise exception 'Use the applicable service or financial review action.'; end if;
 context:=public.operation_record_context(p_kind,p_id);source:=context->'source';target:=(context->>'sourceId')::uuid;policy:=context->>'policyKind';
 if context->>'version' is distinct from p_version then raise exception 'This record changed while you reviewed it. Reload and check the latest version.'; end if;
 if not (context->>'canReview')::boolean then raise exception 'An authorized independent reviewer is required.'; end if;
 if p_kind='OWNERSHIP_TRANSFER' then
   result:=private.review_ownership_request(p_id,p_decision,p_note);
 elsif p_kind in ('LABOUR','SERVICE') then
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
notify pgrst,'reload schema';
