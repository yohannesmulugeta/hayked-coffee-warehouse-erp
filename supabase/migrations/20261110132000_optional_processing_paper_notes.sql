alter table public.processing_requests alter column request_note_number drop not null;

do $migration$
declare
  definition text := pg_get_functiondef('public.create_processing_request(jsonb,jsonb)'::regprocedure);
  required_note text := $rule$  if nullif(btrim(p_header ->> 'noteNumber'), '') is null then raise exception 'External paper note number is required.'; end if;$rule$;
  insert_value text := $value$v_request_number, btrim(p_header ->> 'noteNumber'),$value$;
begin
  if strpos(definition, required_note) = 0 or strpos(definition, insert_value) = 0 then
    raise exception 'Unexpected processing request definition. Review paper note handling before applying this migration.';
  end if;
  execute replace(replace(definition, required_note, ''), insert_value,
    $value$v_request_number, nullif(btrim(p_header ->> 'noteNumber'), ''),$value$);
end;
$migration$;
