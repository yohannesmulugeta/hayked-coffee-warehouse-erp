alter table public.warehouse_receipts add column processing_method text
  check (processing_method in ('Washed','Unwashed','Semi-washed','Anaerobic','Fermented'));

-- The method describes the coffee. coffee_type continues to select the recorded
-- calculation rule, allowing staff to choose the rule for newer methods.
do $migration$
declare
  definition text := pg_get_functiondef('public.save_receipt_workflow(jsonb)'::regprocedure);
  update_start text := 'update public.warehouse_receipts set correction_reason=';
  replacement text := $sql$update public.warehouse_receipts set
   processing_method=coalesce(nullif(p_receipt->>'processingMethod',''),
     case when p_receipt->>'coffeeType'='Washed' then 'Washed' else 'Unwashed' end),
   correction_reason=$sql$;
begin
  if strpos(definition, update_start) = 0 then
    raise exception 'Unexpected receipt save function. Review its implementation before installing processing methods.';
  end if;
  execute replace(definition, update_start, replacement);
end;
$migration$;
