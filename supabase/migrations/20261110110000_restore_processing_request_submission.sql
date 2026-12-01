-- Seed the allocator from issued request numbers so legacy requests keep their IDs.
with issued as (
  select split_part(request_number, '-', 3)::integer as calendar_year,
         max(split_part(request_number, '-', 4)::bigint) as last_value
  from public.processing_requests
  where request_number ~ '^PR-GEL-[0-9]{4}-[0-9]+$'
  group by 1
)
insert into public.number_sequences (
  scope_key, organization_id, warehouse_id, document_type, calendar_year, last_value
)
select w.organization_id || '|' || w.id || '|PROCESSING_REQUEST|' || i.calendar_year,
       w.organization_id, w.id, 'PROCESSING_REQUEST', i.calendar_year, i.last_value
from public.warehouses w cross join issued i
where w.code = 'GEL' and w.active
on conflict (scope_key) do update
set last_value = excluded.last_value, updated_at = now()
where public.number_sequences.last_value < excluded.last_value;

-- Restore the atomic create-and-submit endpoint used by the processing form.
create or replace function public.create_and_submit_processing_request(p_header jsonb, p_lines jsonb)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_request jsonb;
begin
  v_request := public.create_processing_request(p_header, p_lines);
  perform public.transition_processing_request((v_request ->> 'id')::uuid, 'SUBMITTED');
  return v_request || jsonb_build_object('status', 'SUBMITTED');
end;
$$;

revoke all on function public.create_and_submit_processing_request(jsonb, jsonb) from public, anon;
grant execute on function public.create_and_submit_processing_request(jsonb, jsonb) to authenticated;
notify pgrst, 'reload schema';
