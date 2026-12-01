-- Reconcile the order counter with existing GEL order numbers.
with issued as (
  select split_part(order_number, '-', 3)::integer as calendar_year,
         max(split_part(order_number, '-', 4)::bigint) as last_value
  from public.processing_orders
  where order_number ~ '^PO-GEL-[0-9]{4}-[0-9]+$'
  group by 1
)
insert into public.number_sequences (
  scope_key, organization_id, warehouse_id, document_type, calendar_year, last_value
)
select w.organization_id || '|' || w.id || '|PROCESSING_ORDER|' || i.calendar_year,
       w.organization_id, w.id, 'PROCESSING_ORDER', i.calendar_year, i.last_value
from public.warehouses w cross join issued i
where w.code = 'GEL' and w.active
on conflict (scope_key) do update
set last_value = excluded.last_value, updated_at = now()
where public.number_sequences.last_value < excluded.last_value;

-- Keep approval, queueing, and stock reservation in one transaction.
create or replace function public.approve_and_queue_processing_request(request_id uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_result jsonb;
begin
  perform public.transition_processing_request(request_id, 'APPROVED');
  v_result := public.queue_processing_request(request_id);
  return v_result || jsonb_build_object('request_status', 'APPROVED');
end;
$$;

revoke all on function public.approve_and_queue_processing_request(uuid) from public, anon;
grant execute on function public.approve_and_queue_processing_request(uuid) to authenticated;
notify pgrst, 'reload schema';
