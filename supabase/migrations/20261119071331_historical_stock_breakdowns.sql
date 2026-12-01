create function public.historical_coffee_stock_report(
  p_from date,p_to date,p_grade text default null,p_certification text default null,p_stage text default null
)
returns jsonb language plpgsql stable security invoker set search_path='' as $$
declare report jsonb;
begin
  if p_from is null or p_to is null or p_from>p_to then raise exception 'Select a valid stock date range.'; end if;
  if p_to-p_from>3660 then raise exception 'Select a stock period of ten years or less.'; end if;
  with attributes as (
    select l.id,l.lot_number,c.legal_name as client,
      coalesce(o.grade,r.grade,'Not recorded') as grade,
      case when l.lot_category='ARRIVAL' then 'ARRIVAL'
           when l.lot_category='CLIENT_REJECT' then 'REJECT' else 'PROCESSED' end as stage,
      case when l.certification_status='VERIFIED' and l.certification_valid_from<=p_to
        and l.certification_valid_to>=p_to then 'CERTIFIED'
        when l.certification_status='NOT_CERTIFIED' then 'NOT_CERTIFIED' else 'NOT_VERIFIED_FOR_DATE' end as certification
    from public.coffee_lots l join public.clients c on c.id=l.client_id
    left join public.warehouse_receipts r on r.id=l.receipt_id
    left join lateral (select output.grade from public.processing_outputs output
      where output.child_lot_id=l.id order by output.id limit 1) o on true
  ), ledger as (
    select m.lot_id,m.quantity_kg,m.bag_delta,
      case when m.movement_type='RECEIPT' then coalesce((r.arrival_at at time zone 'Africa/Addis_Ababa')::date,
        (m.occurred_at at time zone 'Africa/Addis_Ababa')::date)
      else (m.occurred_at at time zone 'Africa/Addis_Ababa')::date end as business_date
    from public.stock_movements m join public.coffee_lots l on l.id=m.lot_id
    left join public.warehouse_receipts r on r.id=l.receipt_id
  ), balances as (
    select a.id,a.lot_number,a.client,a.grade,a.stage,a.certification,
      coalesce(sum(m.quantity_kg) filter(where m.business_date<p_from),0) as opening_kg,
      coalesce(sum(m.bag_delta) filter(where m.business_date<p_from),0) as opening_bags,
      coalesce(sum(greatest(m.quantity_kg,0)) filter(where m.business_date>=p_from),0) as received_kg,
      coalesce(sum(greatest(m.bag_delta,0)) filter(where m.business_date>=p_from),0) as received_bags,
      coalesce(sum(greatest(-m.quantity_kg,0)) filter(where m.business_date>=p_from),0) as removed_kg,
      coalesce(sum(greatest(-m.bag_delta,0)) filter(where m.business_date>=p_from),0) as removed_bags,
      sum(m.quantity_kg) as closing_kg,sum(m.bag_delta) as closing_bags
    from attributes a join ledger m on m.lot_id=a.id and m.business_date<=p_to
    where (nullif(p_grade,'') is null or a.grade=p_grade)
      and (nullif(p_certification,'') is null or a.certification=p_certification)
      and (nullif(p_stage,'') is null or a.stage=p_stage)
    group by a.id,a.lot_number,a.client,a.grade,a.stage,a.certification
  )
  select jsonb_build_object(
    'openingKg',coalesce(sum(opening_kg),0),'openingBags',coalesce(sum(opening_bags),0),
    'receivedKg',coalesce(sum(received_kg),0),'receivedBags',coalesce(sum(received_bags),0),
    'removedKg',coalesce(sum(removed_kg),0),'removedBags',coalesce(sum(removed_bags),0),
    'closingKg',coalesce(sum(closing_kg),0),'closingBags',coalesce(sum(closing_bags),0),
    'rows',coalesce(jsonb_agg(to_jsonb(b) order by b.client,b.lot_number),'[]'::jsonb)
  ) into report from balances b;
  return report;
end;
$$;
revoke all on function public.historical_coffee_stock_report(date,date,text,text,text) from public,anon;
grant execute on function public.historical_coffee_stock_report(date,date,text,text,text) to authenticated;
