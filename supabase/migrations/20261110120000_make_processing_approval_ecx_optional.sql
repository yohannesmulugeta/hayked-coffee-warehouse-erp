-- Align approval with the released optional ECX workflow while preserving
-- the live transition's role checks, audit entries, and independent approval.
do $migration$
declare
  v_definition text := pg_get_functiondef('public.transition_processing_request(uuid,text)'::regprocedure);
  v_gate text := $gate$    if target_status = 'APPROVED' and not exists (
      select 1 from public.ecx_checks check_record
      where check_record.processing_request_id = request_id
        and check_record.result in ('PASSED', 'NOT_REQUIRED')
    ) then
      raise exception 'Complete the ECX check, or mark it not required, before approval.';
    end if;
$gate$;
begin
  if strpos(v_definition, v_gate) > 0 then
    execute replace(v_definition, v_gate, '');
  elsif strpos(v_definition, 'before approval.') > 0 and strpos(v_definition, 'ecx_checks') > 0 then
    raise exception 'Unexpected processing approval ECX rule. Inspect the live transition before changing it.';
  end if;
end;
$migration$;
