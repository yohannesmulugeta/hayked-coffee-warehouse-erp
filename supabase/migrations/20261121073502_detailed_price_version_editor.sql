-- Keep the existing RPC signature for older clients; arrays carry complete bands.
create or replace function public.create_billing_price_version(
 p_source_id uuid,p_code text,p_effective_from date,p_storage_prices jsonb,p_services jsonb,p_tax_rate numeric default null
) returns uuid language plpgsql security definer set search_path='' as $$
declare
 v_id uuid; v_source public.tariff_versions; v_bands jsonb; v_line record;
 v_category text; v_previous_end integer; v_first boolean;
begin
 perform private.require_role('system_admin','finance_officer');
 if nullif(btrim(p_code),'') is null or length(btrim(p_code))>120
   or p_effective_from is null or p_effective_from < (now() at time zone 'Africa/Addis_Ababa')::date then
   raise exception 'Enter a version name and an effective date of today or later.';
 end if;
 if p_tax_rate is not null and (p_tax_rate::text in ('NaN','Infinity','-Infinity') or p_tax_rate<0 or p_tax_rate>1) then
   raise exception 'Invoice tax must be between 0 and 100 percent, or left unconfigured.';
 end if;
 if p_storage_prices is null or jsonb_typeof(p_storage_prices) not in ('object','array')
   or p_services is null or jsonb_typeof(p_services)<>'array' then raise exception 'Invalid price list.'; end if;
 select * into v_source from public.tariff_versions where id=p_source_id and active for share;
 if not found then raise exception 'Choose an active price version to copy.'; end if;
 if jsonb_typeof(p_storage_prices)='object' then
   -- Legacy payload: override prices only, preserving every other source detail.
   if exists(select 1 from jsonb_object_keys(p_storage_prices) as k(key)
     where not exists(select 1 from public.tariff_line_items where tariff_version_id=p_source_id and id::text=k.key)) then
     raise exception 'A storage price does not belong to the selected source version.';
   end if;
   select jsonb_agg(jsonb_build_object('category',category,'age_start_days',age_start_days,'age_end_days',age_end_days,
     'daily_rate_per_unit',coalesce((p_storage_prices->>id::text)::numeric,daily_rate_per_unit),
     'certified',certified,'source_clause',source_clause,'source_pdf_page',source_pdf_page)) into v_bands
   from public.tariff_line_items where tariff_version_id=p_source_id;
 else v_bands:=p_storage_prices;
 end if;
 if v_bands is null or jsonb_array_length(v_bands)=0 or jsonb_array_length(v_bands)>200 or jsonb_array_length(p_services)>1000 then
   raise exception 'Provide 1 to 200 storage bands and at most 1000 service prices.';
 end if;
 for v_line in select * from jsonb_to_recordset(v_bands) as x(category text,age_start_days numeric,age_end_days numeric,daily_rate_per_unit numeric,certified boolean,source_pdf_page numeric)
 loop
   if v_line.category is null or v_line.category not in ('NO_PROCESSING','WAITING_PROCESSING','PROCESSED_EXPORT','GRADE_IMPROVEMENT','REJECT','EMPTY_BAGS')
     or v_line.age_start_days is null or v_line.age_start_days::text in ('NaN','Infinity','-Infinity')
     or v_line.age_start_days<1 or v_line.age_start_days>2147483646 or trunc(v_line.age_start_days)<>v_line.age_start_days
     or (v_line.age_end_days is not null and (v_line.age_end_days::text in ('NaN','Infinity','-Infinity')
       or v_line.age_end_days<v_line.age_start_days or v_line.age_end_days>2147483646 or trunc(v_line.age_end_days)<>v_line.age_end_days))
     or v_line.daily_rate_per_unit is null or v_line.daily_rate_per_unit::text in ('NaN','Infinity','-Infinity') or v_line.daily_rate_per_unit<0
     or v_line.certified is null
     or (v_line.source_pdf_page is not null and (v_line.source_pdf_page::text in ('NaN','Infinity','-Infinity')
       or v_line.source_pdf_page<1 or v_line.source_pdf_page>32767 or trunc(v_line.source_pdf_page)<>v_line.source_pdf_page)) then
     raise exception 'Each storage band needs a category, valid whole-number days, a nonnegative rate and a valid source page.';
   end if;
 end loop;
 for v_category in select distinct x.category from jsonb_to_recordset(v_bands) as x(category text)
 loop
   v_first:=true; v_previous_end:=0;
   for v_line in select * from jsonb_to_recordset(v_bands) as x(category text,age_start_days integer,age_end_days integer,certified boolean)
     where category=v_category and not certified order by age_start_days
   loop
     if v_previous_end is null or v_line.age_start_days<>v_previous_end+1 then
       raise exception '%: standard bands must cover every day from day 1 without gaps or overlaps.',v_category;
     end if;
     v_first:=false; v_previous_end:=v_line.age_end_days;
   end loop;
   if v_first or v_previous_end is not null then raise exception '%: standard bands must cover day 1 onward.',v_category; end if;
   v_first:=true; v_previous_end:=0;
   for v_line in select * from jsonb_to_recordset(v_bands) as x(category text,age_start_days integer,age_end_days integer,certified boolean)
     where category=v_category and certified order by age_start_days
   loop
     if not v_first and (v_previous_end is null or v_line.age_start_days<=v_previous_end) then
       raise exception '%: certified overrides must not overlap.',v_category;
     end if;
     v_first:=false; v_previous_end:=v_line.age_end_days;
   end loop;
 end loop;
 for v_line in select * from jsonb_to_recordset(p_services) as x(service_code text,description text,unit_label text,unit_price numeric)
 loop
   if v_line.service_code is null or v_line.service_code not in ('PROCESSING','HULLING','CLEANING','TRANSPORT','OTHER','LABOUR','LOADING','UNLOADING','WEIGHING','BAG_PRINTING','PACKING','VACUUM_PACKING','CONTAINER_HANDLING','GENERATOR','CERTIFICATION')
     or nullif(btrim(v_line.description),'') is null or nullif(btrim(v_line.unit_label),'') is null
     or v_line.unit_price is null or v_line.unit_price<0 or v_line.unit_price::text in ('NaN','Infinity','-Infinity') then
     raise exception 'Each service needs its code, description, charging unit and finite nonnegative price.';
   end if;
 end loop;
 if exists(select 1 from jsonb_to_recordset(p_services) as x(service_code text,unit_label text)
   group by service_code,lower(btrim(unit_label)) having count(*)>1) then
   raise exception 'A service/charging unit can appear only once. Distinct grade or task variants require a separate approved rate mapping.';
 end if;
 insert into public.tariff_versions(version_code,effective_from,active,description,invoice_tax_rate,service_rate_draft)
 values(btrim(p_code),p_effective_from,false,'Prices available from '||p_effective_from,p_tax_rate,
   coalesce((select jsonb_agg(jsonb_build_object('service_code',service_code,'description',btrim(description),'unit_label',btrim(unit_label),'unit_price',unit_price))
     from jsonb_to_recordset(p_services) as x(service_code text,description text,unit_label text,unit_price numeric)),'[]'::jsonb)) returning id into v_id;
 insert into public.tariff_line_items(tariff_version_id,category,age_start_days,age_end_days,daily_rate_per_unit,certified,source_clause,source_pdf_page)
 select v_id,category,age_start_days,age_end_days,daily_rate_per_unit,certified,nullif(btrim(source_clause),''),source_pdf_page
 from jsonb_to_recordset(v_bands) as x(category text,age_start_days integer,age_end_days integer,daily_rate_per_unit numeric,certified boolean,source_clause text,source_pdf_page smallint);
 perform private.record_audit('PRICE_VERSION_DRAFT','TARIFF',v_id,jsonb_build_object('source',p_source_id,'code',p_code,'storage_bands',jsonb_array_length(v_bands),'service_prices',jsonb_array_length(p_services)));
 return v_id;
end; $$;
revoke all on function public.create_billing_price_version(uuid,text,date,jsonb,jsonb,numeric) from public,anon;
grant execute on function public.create_billing_price_version(uuid,text,date,jsonb,jsonb,numeric) to authenticated;
