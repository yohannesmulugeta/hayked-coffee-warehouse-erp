-- Original invoice lines and totals remain unchanged. Approved credits have their own documents.
alter table public.invoices add column credit_etb numeric(16,2) not null default 0 check(credit_etb>=0 and credit_etb<=total_etb);
create table public.invoice_adjustments (
 id uuid primary key default gen_random_uuid(),credit_note_number text not null unique,
 invoice_id uuid not null references public.invoices(id),client_id uuid not null references public.clients(id),
 amount_etb numeric(16,2) not null check(amount_etb>0),reason text not null check(length(btrim(reason))>=5),
 evidence_reference text not null check(length(btrim(evidence_reference))>=3),
 status text not null check(status in ('PENDING','APPROVED','RETURNED','REJECTED')),
 prepared_by uuid not null references public.profiles(id),approved_by uuid references public.profiles(id),
 approved_at timestamptz,review_note text,created_at timestamptz not null default now()
);
alter table public.invoice_adjustments enable row level security;
create policy invoice_adjustments_read on public.invoice_adjustments for select to authenticated using(exists(
 select 1 from public.clients c join public.profiles p on p.organization_id=c.organization_id
 where c.id=client_id and p.id=(select auth.uid()) and p.active and p.role in ('system_admin','warehouse_manager','finance_officer','auditor')));
revoke all on public.invoice_adjustments from public,anon,authenticated;
grant select on public.invoice_adjustments to authenticated;

create or replace function private.prevent_final_record_mutation()
returns trigger language plpgsql set search_path='' as $$
declare credit_total numeric; paid_total numeric; balance numeric; expected_status text;
begin
 if tg_table_name='invoices' and tg_op='UPDATE' and old.status in ('ISSUED','PARTIALLY_PAID','PAID') then
   if (to_jsonb(new)-array['status','credit_etb','total_etb']) is distinct from (to_jsonb(old)-array['status','credit_etb','total_etb']) then
     raise exception 'Issued invoice lines and totals are immutable. Create a separate credit note.';
   end if;
   select coalesce(sum(amount_etb),0) into credit_total from public.invoice_adjustments where invoice_id=old.id and status='APPROVED';
   select coalesce(sum(case when direction='PAYMENT' then amount_etb else -amount_etb end),0) into paid_total from public.payments where invoice_id=old.id;
   balance:=old.total_etb-credit_total-paid_total;
   expected_status:=case when balance=0 then 'PAID' when paid_total>0 then 'PARTIALLY_PAID' else 'ISSUED' end;
   if new.credit_etb<>credit_total or balance<0 or new.status<>expected_status then raise exception 'Invoice balance must match approved credits and recorded payments.'; end if;
   return new;
 end if;
 if old.status in ('POSTED','ISSUED','PARTIALLY_PAID','PAID','VOID','SUPERSEDED') then raise exception 'Finalized % records are immutable; create a new version or compensating entry',tg_table_name; end if;
 if tg_op='DELETE' then return old; end if;
 return new;
end; $$;

create function public.request_invoice_credit(p_invoice_id uuid,p_amount numeric,p_reason text,p_evidence text)
returns uuid language plpgsql security definer set search_path='' as $$
declare i public.invoices; result uuid; paid numeric;
begin
 perform private.require_role('system_admin','finance_officer');
 select * into i from public.invoices where id=p_invoice_id for update;
 if not found or i.status not in ('ISSUED','PARTIALLY_PAID') then raise exception 'Choose an open issued invoice.'; end if;
 perform private.assert_operation_client(i.client_id);
 select coalesce(sum(case when direction='PAYMENT' then amount_etb else -amount_etb end),0) into paid from public.payments where invoice_id=i.id;
 if p_amount is null or p_amount<=0 or p_amount::text in ('NaN','Infinity','-Infinity') or round(p_amount,2)>i.total_etb-i.credit_etb-paid then raise exception 'Credit exceeds the open invoice balance. Paid invoices require a separate refund review.'; end if;
 insert into public.invoice_adjustments(credit_note_number,invoice_id,client_id,amount_etb,reason,evidence_reference,status,prepared_by)
 values(replace(public.next_erp_number('DOCUMENT'),'DOC-','CRN-'),i.id,i.client_id,round(p_amount,2),btrim(p_reason),btrim(p_evidence),'PENDING',(select auth.uid())) returning id into result;
 perform private.record_operation_event('INVOICE_ADJUSTMENT',result,'SUBMITTED',public.operation_record_context('INVOICE_ADJUSTMENT',result));
 return result;
end; $$;
revoke all on function public.request_invoice_credit(uuid,numeric,text,text) from public,anon;
grant execute on function public.request_invoice_credit(uuid,numeric,text,text) to authenticated;

create function private.review_invoice_credit(p_id uuid,p_decision text,p_note text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare c public.invoice_adjustments; i public.invoices; paid numeric;
begin
 select * into c from public.invoice_adjustments where id=p_id for update;
 if not found or c.status<>'PENDING' then raise exception 'Only pending credit notes can be reviewed.'; end if;
 perform private.assert_operation_client(c.client_id);
 if not private.can_review_operation('INVOICE_ADJUSTMENT',c.prepared_by) then raise exception 'Independent Finance approval is required.'; end if;
 select * into i from public.invoices where id=c.invoice_id for update;
 if p_decision='APPROVED' then
   if i.status not in ('ISSUED','PARTIALLY_PAID') then raise exception 'The invoice is no longer open.'; end if;
   select coalesce(sum(case when direction='PAYMENT' then amount_etb else -amount_etb end),0) into paid from public.payments where invoice_id=i.id;
   if c.amount_etb>i.total_etb-i.credit_etb-paid then raise exception 'The remaining balance changed. Review the credit amount.'; end if;
   update public.invoice_adjustments set status='APPROVED',approved_by=(select auth.uid()),approved_at=now(),review_note=p_note where id=c.id;
   update public.invoices set credit_etb=credit_etb+c.amount_etb,status=case when total_etb-credit_etb-c.amount_etb-paid=0 then 'PAID' else status end where id=i.id;
 else update public.invoice_adjustments set status=p_decision,review_note=p_note where id=c.id; end if;
 return jsonb_build_object('invoice_id',i.id,'decision',p_decision);
end; $$;
revoke all on function private.review_invoice_credit(uuid,text,text) from public,anon,authenticated;

-- Both payment entry points and arrears calculations use the same net payable balance.
do $migration$
declare f record; definition text;
begin
 for f in select p.oid from pg_proc p join pg_namespace n on n.oid=p.pronamespace
   where n.nspname in ('public','private') and p.proname in ('record_invoice_payment','record_invoice_payment_v2','create_arrears_case','sync_arrears_after_payment')
 loop
   definition:=pg_get_functiondef(f.oid);
   definition:=replace(definition,'v_invoice.total_etb','(v_invoice.total_etb-v_invoice.credit_etb)');
   definition:=replace(definition,'v_paid_total = total_etb','v_paid_total = total_etb-credit_etb');
   definition:=replace(definition,'v_paid_total=total_etb','v_paid_total=total_etb-credit_etb');
   execute definition;
 end loop;
end $migration$;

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
 elsif p_kind='INVOICE_ADJUSTMENT' then perform 1 from public.invoice_adjustments where id=p_id for update;
 elsif p_kind='OWNERSHIP_TRANSFER' then perform 1 from public.ownership_transfer_requests where id=p_id for update;
 elsif p_kind='LABOUR' then perform 1 from public.labour_records where id=p_id for update;
 elsif p_kind='SERVICE' then perform 1 from public.service_jobs where id=p_id for update;
 else raise exception 'Use the applicable service or financial review action.'; end if;
 context:=public.operation_record_context(p_kind,p_id);source:=context->'source';target:=(context->>'sourceId')::uuid;policy:=context->>'policyKind';
 if context->>'version' is distinct from p_version then raise exception 'This record changed while you reviewed it. Reload and check the latest version.'; end if;
 if not (context->>'canReview')::boolean then raise exception 'An authorized independent reviewer is required.'; end if;
 if p_kind='INVOICE_ADJUSTMENT' then
   result:=private.review_invoice_credit(p_id,p_decision,p_note);
 elsif p_kind='OWNERSHIP_TRANSFER' then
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
