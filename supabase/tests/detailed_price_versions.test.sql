begin;
do $test$
declare actor uuid; reviewer uuid; source_id uuid; draft uuid; legacy uuid; bands jsonb; invalid_bands jsonb; result text;
begin
 select id into actor from public.profiles where active and role='system_admin' order by id limit 1;
 select id into reviewer from public.profiles where active and role in ('system_admin','finance_officer','warehouse_manager') and id<>actor order by id limit 1;
 if actor is null or reviewer is null then raise exception 'Two authorized staff profiles are required.'; end if;
 select id into source_id from public.tariff_versions where active order by effective_from,id limit 1;
 select jsonb_agg(jsonb_build_object('category',category,'age_start_days',age_start_days,'age_end_days',age_end_days,
   'daily_rate_per_unit',daily_rate_per_unit,'certified',certified,'source_clause',source_clause,'source_pdf_page',source_pdf_page)
   order by category,certified,age_start_days) into bands from public.tariff_line_items where tariff_version_id=source_id;
 perform set_config('request.jwt.claim.sub',actor::text,true);
 perform set_config('role','authenticated',true);
 -- Full source copy preserves every free band and source reference.
 draft:=public.create_billing_price_version(source_id,'TEST-DETAIL-FULL',(now() at time zone 'Africa/Addis_Ababa')::date,bands,
   '[{"service_code":"LABOUR","description":"Test handling","unit_label":"bag","unit_price":12}]',0);
 if (select count(*) from public.tariff_line_items where tariff_version_id=draft)<>jsonb_array_length(bands) then raise exception 'A source band was lost'; end if;
 if not exists(select 1 from public.tariff_line_items where tariff_version_id=draft and daily_rate_per_unit=0 and source_clause is not null) then raise exception 'Free periods or source references were lost'; end if;
 if exists(select 1 from public.tariff_versions where id=draft and active) then raise exception 'Draft prices were activated'; end if;
 -- Legacy callers still copy source details without changing signed prices.
 legacy:=public.create_billing_price_version(source_id,'TEST-DETAIL-LEGACY',(now() at time zone 'Africa/Addis_Ababa')::date,'{}','[]',null);
 if (select count(*) from public.tariff_line_items where tariff_version_id=legacy)<>jsonb_array_length(bands) then raise exception 'Legacy payload lost bands'; end if;
 invalid_bands:='[{"category":"NO_PROCESSING","age_start_days":1,"age_end_days":10,"daily_rate_per_unit":0,"certified":false},{"category":"NO_PROCESSING","age_start_days":10,"age_end_days":null,"daily_rate_per_unit":5,"certified":false}]';
 begin
   perform public.create_billing_price_version(source_id,'TEST-INVALID-OVERLAP',current_date,invalid_bands,'[]',null);
   raise exception 'Overlap accepted';
 exception when others then if sqlerrm not like '%without gaps or overlaps%' then raise; end if; end;
 begin
   perform public.create_billing_price_version(source_id,'TEST-INVALID-TAX',current_date,bands,'[]',1.5);
   raise exception 'Invalid tax accepted';
 exception when others then if sqlerrm not like '%tax must be between%' then raise; end if; end;
 begin
   perform public.create_billing_price_version(source_id,'TEST-INVALID-SERVICE',current_date,bands,'[{"service_code":"LABOUR","description":"A","unit_label":"bag","unit_price":1},{"service_code":"LABOUR","description":"B","unit_label":" BAG ","unit_price":2}]',null);
   raise exception 'Ambiguous service accepted';
 exception when others then if sqlerrm not like '%service/charging unit%' then raise; end if; end;
 result:=public.verify_tariff_version(draft);
 if result<>'PARTIALLY_VERIFIED' then raise exception 'First review failed'; end if;
 begin
   perform public.verify_tariff_version(draft);
   raise exception 'Self second review accepted';
 exception when others then if sqlerrm not like '%second employee%' then raise; end if; end;
 perform set_config('request.jwt.claim.sub',reviewer::text,true);
 result:=public.verify_tariff_version(draft);
 if result<>'FULLY_VERIFIED' then raise exception 'Second review failed'; end if;
 if not exists(select 1 from public.service_rate_catalog where tariff_version_id=draft and service_code='LABOUR' and unit_label='bag' and unit_price=12) then raise exception 'Verified services did not activate'; end if;
 raise notice 'PASS detailed prices: complete bands, legacy compatibility, validation, two-person verification and service activation';
end $test$;
rollback;
