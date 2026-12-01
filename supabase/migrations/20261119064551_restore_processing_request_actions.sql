-- Match the released workflow where ECX is optional at approval and intake.
drop trigger if exists processing_orders_require_ecx_before_start on public.processing_orders;

-- Completion numbers issued before the allocator was introduced must be reserved.
with documents(document_type,document_number) as (
  select 'PROCESSING_COMPLETION',completion_number from public.processing_orders
  union all select 'PROCESSING_INTAKE',intake_number from public.processing_intakes
  union all select 'DISPATCH',dispatch_number from public.dispatch_orders
  union all select 'INVOICE',invoice_number from public.invoices
  union all select 'PAYMENT',payment_number from public.payments
  union all select 'LABOUR',labour_number from public.labour_records
), issued as (
  select document_type,split_part(document_number,'-',3)::integer as calendar_year,
         max(split_part(document_number,'-',4)::bigint) as last_value
  from documents
  where document_number ~ '^[A-Z]+-GEL-[0-9]{4}-[0-9]+$'
  group by 1,2
)
insert into public.number_sequences (
  scope_key,organization_id,warehouse_id,document_type,calendar_year,last_value
)
select w.organization_id || '|' || w.id || '|' || i.document_type || '|' || i.calendar_year,
       w.organization_id,w.id,i.document_type,i.calendar_year,i.last_value
from public.warehouses w cross join issued i
where w.code='GEL' and w.active
on conflict (scope_key) do update
set last_value=greatest(public.number_sequences.last_value,excluded.last_value),updated_at=now();

create or replace function public.submit_processing_request(request_id uuid)
returns jsonb language sql security invoker set search_path='' as $$
  select public.transition_processing_request(request_id,'SUBMITTED');
$$;

create or replace function public.reject_processing_request(request_id uuid)
returns jsonb language sql security invoker set search_path='' as $$
  select public.transition_processing_request(request_id,'REJECTED');
$$;

create or replace function public.queue_approved_processing_request(request_id uuid)
returns jsonb language sql security invoker set search_path='' as $$
  select public.queue_processing_request(request_id);
$$;

revoke all on function public.submit_processing_request(uuid),
  public.reject_processing_request(uuid), public.queue_approved_processing_request(uuid) from public,anon;
grant execute on function public.submit_processing_request(uuid),
  public.reject_processing_request(uuid), public.queue_approved_processing_request(uuid) to authenticated;
notify pgrst,'reload schema';
