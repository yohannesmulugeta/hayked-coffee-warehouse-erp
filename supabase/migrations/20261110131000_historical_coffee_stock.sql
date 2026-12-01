create function public.historical_coffee_stock(p_from date, p_to date)
returns jsonb language plpgsql stable security invoker set search_path='' as $$
declare
  period_start timestamptz := p_from::timestamp at time zone 'Africa/Addis_Ababa';
  period_end timestamptz := (p_to + 1)::timestamp at time zone 'Africa/Addis_Ababa';
  totals jsonb;
begin
  if p_from is null or p_to is null or p_from > p_to then
    raise exception 'Select a valid stock date range.';
  end if;
  select jsonb_build_object(
    'openingKg', coalesce(sum(quantity_kg) filter (where occurred_at < period_start),0),
    'openingBags', coalesce(sum(bag_delta) filter (where occurred_at < period_start),0),
    'receivedKg', coalesce(sum(greatest(quantity_kg,0)) filter (where occurred_at >= period_start),0),
    'receivedBags', coalesce(sum(greatest(bag_delta,0)) filter (where occurred_at >= period_start),0),
    'removedKg', coalesce(sum(greatest(-quantity_kg,0)) filter (where occurred_at >= period_start),0),
    'removedBags', coalesce(sum(greatest(-bag_delta,0)) filter (where occurred_at >= period_start),0),
    'closingKg', coalesce(sum(quantity_kg),0),
    'closingBags', coalesce(sum(bag_delta),0)
  ) into totals
  from public.stock_movements
  where occurred_at < period_end;
  return totals;
end;
$$;
revoke all on function public.historical_coffee_stock(date,date) from public,anon;
grant execute on function public.historical_coffee_stock(date,date) to authenticated;
