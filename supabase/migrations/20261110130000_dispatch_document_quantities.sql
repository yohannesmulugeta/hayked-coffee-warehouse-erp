create or replace function public.submit_dispatch_exit(
  p_dispatch_id uuid, p_transport jsonb, p_bags integer, p_evidence text, p_difference_reason text default null
)
returns uuid language plpgsql security definer set search_path='' as $$
declare
  kg numeric;
  document_kg numeric := (p_transport->>'documentKg')::numeric;
  document_bags integer := (p_transport->>'documentBags')::integer;
  check_id uuid;
  evidence jsonb := '{}'::jsonb;
begin
  if p_transport ? 'documentKg' or p_transport ? 'documentBags' then
    if document_kg is null or document_kg <= 0 or document_kg::text in ('NaN','Infinity','-Infinity')
       or document_bags is null or document_bags <= 0 then
      raise exception 'Enter positive dispatch document bags and weight.';
    end if;
    evidence := jsonb_build_object('dispatch_document_bags',document_bags,'dispatch_document_kg',document_kg);
  end if;
  perform public.save_dispatch_transport(p_dispatch_id,p_transport);
  kg := (p_transport->>'grossWeightKg')::numeric-(p_transport->>'vehicleTareWeightKg')::numeric-(p_transport->>'emptyBagWeightKg')::numeric;
  check_id := public.submit_quantity_check('DISPATCH_EXIT',p_dispatch_id,null,null,kg,p_bags,p_evidence,p_difference_reason,evidence);
  perform private.record_operation_event('QUANTITY_CHECK',check_id,'SUBMITTED',public.operation_record_context('QUANTITY_CHECK',check_id));
  return check_id;
end;
$$;
revoke all on function public.submit_dispatch_exit(uuid,jsonb,integer,text,text) from public,anon;
grant execute on function public.submit_dispatch_exit(uuid,jsonb,integer,text,text) to authenticated;
