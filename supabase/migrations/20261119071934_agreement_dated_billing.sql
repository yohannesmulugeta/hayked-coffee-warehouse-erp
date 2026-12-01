create or replace function private.storage_billing_daily_rows_v2(
  p_client_id uuid,
  p_lot_id uuid,
  p_category text,
  p_period_start date,
  p_period_end date,
  p_certified boolean,
  p_tariff_version text
)
returns table (
  charge_date date,
  opening_bags numeric,
  movement_bags numeric,
  closing_bags numeric,
  opening_kg numeric,
  movement_kg numeric,
  closing_kg numeric,
  age_day integer,
  rate_etb numeric,
  billable_units numeric,
  amount_etb numeric,
  billing_basis text,
  bag_weight_kg numeric,
  movement_references text[]
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_received_date date;
  v_agreement public.agreements;
  v_rent public.storage_rent_records;
  v_row record;
  v_tariff_id uuid;
  v_certified boolean;
  v_bag_weight_kg numeric;
  v_billing_basis text;
begin
  if p_category = 'EMPTY_BAGS' then
    raise exception 'Use the separate empty-bag custody ledger for Article 16 storage. Coffee-lot bags are not a valid billing source.';
  end if;
  if p_period_start is null or p_period_end is null or p_period_end < p_period_start then
    raise exception 'Choose a valid storage billing date range.';
  end if;

  select agreement.* into v_agreement
  from public.coffee_lots lot
  join public.warehouse_receipts receipt on receipt.id = lot.receipt_id
  join public.agreements agreement on agreement.id = receipt.agreement_id
  where lot.id = p_lot_id and lot.client_id = p_client_id;
  if not found then raise exception 'The lot needs its original receiving agreement.'; end if;
  select * into v_rent from public.storage_rent_records
  where lot_id = p_lot_id and status = 'ACTIVE';
  if p_tariff_version is distinct from coalesce(v_rent.tariff_version, v_agreement.tariff_version)
    and p_tariff_version is distinct from (private.agreement_terms_on(v_agreement.id,p_period_start)).tariff_version then
    raise exception 'Use the tariff attached to this lot agreement: %.', coalesce(v_rent.tariff_version, v_agreement.tariff_version);
  end if;
  if v_rent.id is not null and p_category <> v_rent.storage_category then
    raise exception 'Use the recorded rent category for this lot.';
  end if;
  select coalesce(v_rent.category_start_on,
    case when lot.parent_lot_id is not null then (lot.created_at at time zone 'Africa/Addis_Ababa')::date
      else (receipt.arrival_at at time zone 'Africa/Addis_Ababa')::date end)
  into v_received_date
  from public.coffee_lots lot join public.warehouse_receipts receipt on receipt.id = lot.receipt_id
  where lot.id = p_lot_id;
  if p_period_start < v_received_date then
    raise exception 'Storage billing cannot start before this storage stage began.';
  end if;
  v_bag_weight_kg := coalesce(v_rent.bag_weight_kg, v_agreement.default_bag_weight_kg);
  if v_bag_weight_kg is null or v_bag_weight_kg <= 0 then
    raise exception 'A positive agreement bag weight is required for storage rent.';
  end if;
  v_certified := private.lot_is_certified_for_period(p_lot_id, p_period_start, p_period_end);
  v_billing_basis := 'EQUIVALENT_BAG_FROM_KG';

  if exists (
    select 1 from generate_series(p_period_start,p_period_end,interval '1 day') d(day)
    left join lateral private.agreement_terms_on(v_agreement.id,d.day::date) terms on true
    left join public.tariff_versions tariff on tariff.version_code=terms.tariff_version and tariff.active
    where terms.id is null or tariff.id is null or not exists (
      select 1 from public.tariff_line_items rate where rate.tariff_version_id=tariff.id
        and rate.category=p_category
        and (rate.certified=private.lot_is_certified_for_period(p_lot_id,d.day::date,d.day::date)
          or (private.lot_is_certified_for_period(p_lot_id,d.day::date,d.day::date) and not rate.certified))
        and d.day::date-v_received_date+1>=rate.age_start_days
        and (rate.age_end_days is null or d.day::date-v_received_date+1<=rate.age_end_days)
    )
  ) then raise exception 'An agreement price version or storage rate is missing for part of this period.'; end if;

  for v_row in
  with days as (
    select day::date as charge_date from generate_series(p_period_start, p_period_end, interval '1 day') day
  ), ledger as (
    select movement.*,
      case when movement.movement_type = 'RECEIPT'
        then (receipt.arrival_at at time zone 'Africa/Addis_Ababa')::date
        else (movement.occurred_at at time zone 'Africa/Addis_Ababa')::date end as business_date
    from public.stock_movements movement
    join public.coffee_lots lot on lot.id = movement.lot_id
    left join public.warehouse_receipts receipt on receipt.id = lot.receipt_id
    where movement.lot_id = p_lot_id
  ), balances as (
    select days.charge_date,
      coalesce(sum(m.bag_delta) filter (where m.business_date < days.charge_date),0)::numeric as opening_bags,
      coalesce(sum(m.bag_delta) filter (where m.business_date = days.charge_date),0)::numeric as movement_bags,
      coalesce(sum(m.bag_delta),0)::numeric as closing_bags,
      coalesce(sum(m.quantity_kg) filter (where m.business_date < days.charge_date),0)::numeric as opening_kg,
      coalesce(sum(m.quantity_kg) filter (where m.business_date = days.charge_date),0)::numeric as movement_kg,
      coalesce(sum(m.quantity_kg),0)::numeric as closing_kg,
      coalesce(array_agg(distinct m.reference_type || ':' || left(m.reference_id::text,8))
        filter (where m.business_date = days.charge_date), '{}')::text[] as refs
    from days left join ledger m on m.business_date <= days.charge_date
    group by days.charge_date
  )
  select b.*, (b.charge_date - v_received_date + 1)::integer as age,
    rate.daily_rate_per_unit as rate,
    b.closing_kg / terms.bag_weight_kg as units, terms.bag_weight_kg as applied_bag_weight
  from balances b
  join lateral private.agreement_terms_on(v_agreement.id,b.charge_date) terms on true
  join public.tariff_versions tariff on tariff.version_code=terms.tariff_version and tariff.active
  join lateral (
    select line.daily_rate_per_unit from public.tariff_line_items line
    where line.tariff_version_id = tariff.id and line.category = p_category
      and (line.certified = private.lot_is_certified_for_period(p_lot_id,b.charge_date,b.charge_date) or (private.lot_is_certified_for_period(p_lot_id,b.charge_date,b.charge_date) and not line.certified))
      and b.charge_date - v_received_date + 1 >= line.age_start_days
      and (line.age_end_days is null or b.charge_date - v_received_date + 1 <= line.age_end_days)
    order by line.certified desc, line.age_start_days desc limit 1
  ) rate on true order by b.charge_date
  loop
    if v_row.closing_kg < 0 or v_row.closing_bags < 0 then
      raise exception 'Stock does not reconcile on %. Review receiving and movement dates before billing.', v_row.charge_date;
    end if;
    charge_date := v_row.charge_date;
    opening_bags := v_row.opening_bags; movement_bags := v_row.movement_bags; closing_bags := v_row.closing_bags;
    opening_kg := v_row.opening_kg; movement_kg := v_row.movement_kg; closing_kg := v_row.closing_kg;
    age_day := v_row.age; rate_etb := v_row.rate; billable_units := v_row.units;
    amount_etb := round(v_row.units * v_row.rate,2);
    billing_basis := v_billing_basis; bag_weight_kg := v_row.applied_bag_weight; movement_references := v_row.refs;
    return next;
  end loop;
end;
$$;

-- Keep the existing single-period writer as an internal helper. The public
-- entry point posts one run per approved price version in a single transaction.
alter function public.calculate_and_save_storage_billing_v2(uuid,uuid,text,date,date,boolean,text) set schema private;
alter function private.calculate_and_save_storage_billing_v2(uuid,uuid,text,date,date,boolean,text) rename to post_storage_price_segment;
revoke all on function private.post_storage_price_segment(uuid,uuid,text,date,date,boolean,text) from public,anon,authenticated;

create function public.calculate_and_save_storage_billing_v2(
  p_client_id uuid,p_lot_id uuid,p_category text,p_period_start date,p_period_end date,
  p_certified boolean default false,p_tariff_version text default 'TARIFF-2026-V1'
)
returns uuid language plpgsql security definer set search_path='' as $$
declare agreement_id uuid; first_run uuid; next_run uuid; segment record; rent_id uuid;
begin
  perform private.require_role('system_admin','warehouse_manager','finance_officer');
  perform private.assert_operation_client(p_client_id);
  perform 1 from public.coffee_lots where id=p_lot_id and client_id=p_client_id for update;
  if not found then raise exception 'Choose a lot belonging to this client.'; end if;
  if p_period_start is null or p_period_end is null or p_period_start>p_period_end
    or p_period_end>=(now() at time zone 'Africa/Addis_Ababa')::date then
    raise exception 'Choose completed storage days through yesterday.';
  end if;
  select r.agreement_id into agreement_id from public.coffee_lots l
    join public.warehouse_receipts r on r.id=l.receipt_id where l.id=p_lot_id;
  perform 1 from public.agreements a where a.family_id=(select family_id from public.agreements where id=agreement_id)
    order by a.id for share;
  select id into rent_id from public.storage_rent_records where lot_id=p_lot_id and status='ACTIVE';
  if not exists(select 1 from public.agreements a where a.id=agreement_id and
    (a.tariff_version=p_tariff_version or p_tariff_version=(private.agreement_terms_on(a.id,p_period_start)).tariff_version)) then
    raise exception 'Use the agreement price reference for this lot.';
  end if;
  if exists(select 1 from public.storage_billing_runs where lot_id=p_lot_id and period_start<=p_period_end and period_end>=p_period_start) then
    raise exception 'Some selected storage days have already been billed.';
  end if;
  for segment in
    with days as (
      select d.day::date as day,terms.id as version_id,terms.tariff_version,
        d.day::date-row_number() over(partition by terms.id order by d.day)::integer as island
      from generate_series(p_period_start,p_period_end,interval '1 day') d(day)
      join lateral private.agreement_terms_on(agreement_id,d.day::date) terms on true
    ) select min(day) as first_day,max(day) as last_day,version_id,tariff_version
      from days group by version_id,tariff_version,island order by min(day)
  loop
    next_run:=private.post_storage_price_segment(p_client_id,p_lot_id,p_category,segment.first_day,segment.last_day,p_certified,segment.tariff_version);
    first_run:=coalesce(first_run,next_run);
    update public.storage_billing_runs set storage_rent_record_id=rent_id where id=next_run;
  end loop;
  if first_run is null then raise exception 'Agreement terms are missing for this storage period.'; end if;
  return first_run;
end;
$$;

revoke all on function public.post_storage_rent_billing(uuid,date,text) from public,anon;
grant execute on function public.post_storage_rent_billing(uuid,date,text) to authenticated;
revoke all on function public.calculate_and_save_storage_billing_v2(uuid,uuid,text,date,date,boolean,text) from public,anon;
grant execute on function public.calculate_and_save_storage_billing_v2(uuid,uuid,text,date,date,boolean,text) to authenticated;

alter table public.storage_billing_run_days
  add column agreement_version_id uuid references public.agreement_versions(id),
  add column applied_tariff_version text;
create index storage_days_agreement_version_idx on public.storage_billing_run_days(agreement_version_id);

create function private.bind_storage_daily_agreement()
returns trigger language plpgsql security definer set search_path='' as $$
declare agreement_id uuid; terms public.agreement_versions;
begin
  select receipt.agreement_id into agreement_id from public.storage_billing_runs run
    join public.coffee_lots lot on lot.id=run.lot_id
    join public.warehouse_receipts receipt on receipt.id=lot.receipt_id where run.id=new.run_id;
  terms:=private.agreement_terms_on(agreement_id,new.charge_date);
  if terms.id is null then raise exception 'Agreement terms are missing for the saved storage day.'; end if;
  new.agreement_version_id:=terms.id;
  new.applied_tariff_version:=terms.tariff_version;
  return new;
end;
$$;
revoke all on function private.bind_storage_daily_agreement() from public,anon,authenticated;
create trigger storage_daily_agreement before insert on public.storage_billing_run_days
for each row execute function private.bind_storage_daily_agreement();

create or replace function public.post_storage_rent_billing(p_rent_record_id uuid,p_period_end date,p_tariff_version text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare rent public.storage_rent_records; first_day date; first_run uuid; run_ids jsonb;
begin
  perform private.require_role('system_admin','warehouse_manager','finance_officer');
  select * into rent from public.storage_rent_records where id=p_rent_record_id and status='ACTIVE' for update;
  if not found then raise exception 'Active warehouse rent record not found.'; end if;
  perform private.assert_operation_client(rent.client_id);
  first_day:=coalesce(rent.billed_through_on+1,rent.charge_start_on);
  first_run:=public.calculate_and_save_storage_billing_v2(rent.client_id,rent.lot_id,rent.storage_category,first_day,p_period_end,false,p_tariff_version);
  select jsonb_agg(id order by period_start) into run_ids from public.storage_billing_runs
    where lot_id=rent.lot_id and period_start>=first_day and period_end<=p_period_end;
  update public.storage_rent_records set billed_through_on=p_period_end,updated_at=now() where id=rent.id;
  perform private.record_audit('STORAGE_RENT_BILLED','STORAGE_RENT',rent.id,
    jsonb_build_object('run_ids',run_ids,'period_start',first_day,'period_end',p_period_end));
  return jsonb_build_object('rent_record_id',rent.id,'storage_billing_run_id',first_run,'run_ids',run_ids,
    'period_start',first_day,'period_end',p_period_end);
end;
$$;

-- One-time services use the terms applicable on the service date, including
-- services linked to processing orders under an older receiving agreement.
do $migration$
declare definition text; target regprocedure;
  marker text:=$marker$if v_agreement.id is null then raise exception 'Choose a service date covered by the client agreement.'; end if;$marker$;
begin
  foreach target in array array[
    'public.post_manual_service_record(uuid,text,date,text,numeric,text,numeric,uuid,uuid,text,text)'::regprocedure,
    'private.materialize_service_job(uuid,text,date,text,numeric,text,numeric,uuid,uuid,text,text)'::regprocedure
  ] loop
    definition:=pg_get_functiondef(target);
    definition:=replace(definition,
      'profile.role=any((select reviewer_roles from public.operation_review_policy where kind=''SERVICE_COMPLETION''))',
      'profile.role=any(array(select unnest(reviewer_roles) from public.operation_review_policy where kind=''SERVICE_COMPLETION''))');
    if strpos(definition,marker)=0 then raise exception 'Inspect the service agreement selection before updating dated pricing.'; end if;
    execute replace(definition,marker,marker||E'\n  v_agreement.tariff_version:=(private.agreement_terms_on(v_agreement.id,p_service_date)).tariff_version;');
  end loop;
end;
$migration$;

create or replace function private.default_agreement_prices()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  if nullif(btrim(new.tariff_version),'') is null then
    select version_code into new.tariff_version from public.tariff_versions
      where active and effective_from<=new.effective_from order by effective_from desc,created_at desc limit 1;
  end if;
  if not exists(select 1 from public.tariff_versions where version_code=new.tariff_version and active and effective_from<=new.effective_from) then
    raise exception 'Choose an active price version covering the agreement start.';
  end if;
  return new;
end;
$$;

