-- Reconcile the document counter with existing GEL document numbers.
with issued as (
  select split_part(document_number, '-', 3)::integer as calendar_year,
         max(split_part(document_number, '-', 4)::bigint) as last_value
  from public.documents
  where document_number ~ '^DOC-GEL-[0-9]{4}-[0-9]+$'
  group by 1
)
insert into public.number_sequences (
  scope_key, organization_id, warehouse_id, document_type, calendar_year, last_value
)
select w.organization_id || '|' || w.id || '|DOCUMENT|' || i.calendar_year,
       w.organization_id, w.id, 'DOCUMENT', i.calendar_year, i.last_value
from public.warehouses w cross join issued i
where w.code = 'GEL' and w.active
on conflict (scope_key) do update
set last_value = excluded.last_value, updated_at = now()
where public.number_sequences.last_value < excluded.last_value;
