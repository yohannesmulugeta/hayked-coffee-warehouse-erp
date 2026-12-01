-- Integration regression checks. Run after the new migrations inside a transaction.
begin;
do $test$
declare
  actor uuid; reviewer uuid; org uuid; warehouse uuid; client uuid; agreement uuid;
  representative uuid; amendment uuid; renewed uuid; expired uuid; expired_rep uuid;
  tariff_a uuid; tariff_b uuid; receipt uuid; lot uuid; quantity_check uuid; rent uuid;
  saved jsonb; context jsonb; posted jsonb; quote jsonb; report jsonb;
  today date:=(now() at time zone 'Africa/Addis_Ababa')::date;
  received date:=today-30; switch_day date:=today-15; amount numeric;
  amendment_number text; signed_number text; version_id uuid;
begin
  select id,organization_id into actor,org from public.profiles where active and role='system_admin' order by id limit 1;
  select id into reviewer from public.profiles where active and role in ('system_admin','warehouse_manager') and organization_id=org and id<>actor limit 1;
  select id into warehouse from public.warehouses where active and organization_id=org and code='GEL';
  if reviewer is null or warehouse is null then raise exception 'Two managers and a GEL warehouse are required for rollback tests.'; end if;
  perform set_config('request.jwt.claim.sub',actor::text,true);

  insert into public.tariff_versions(version_code,effective_from,active,verified_by_1,verified_by_2,invoice_tax_rate)
  values('TEST-AGREEMENT-A','2020-01-01',true,actor,reviewer,0.15) returning id into tariff_a;
  insert into public.tariff_versions(version_code,effective_from,active,verified_by_1,verified_by_2,invoice_tax_rate)
  values('TEST-AGREEMENT-B','2020-01-01',true,actor,reviewer,0.15) returning id into tariff_b;
  insert into public.tariff_line_items(tariff_version_id,category,age_start_days,daily_rate_per_unit,certified)
  values(tariff_a,'NO_PROCESSING',1,1,false),(tariff_b,'NO_PROCESSING',1,2,false);
  insert into public.service_rate_catalog(tariff_version_id,service_code,description,unit_label,unit_price,effective_from,verified_by_1,verified_by_2)
  values(tariff_a,'OTHER','Test service','bags',1,'2020-01-01',actor,reviewer),
    (tariff_b,'OTHER','Test amended service','bags',2,'2020-01-01',actor,reviewer);
  insert into public.clients(organization_id,code,legal_name,active,created_by)
  values(org,'AUTO-TST','Test Agreement Company',true,actor) returning id into client;
  insert into public.agreements(client_id,agreement_number,effective_from,effective_to,status,tariff_version,default_bag_weight_kg,created_by)
  values(client,'AUTO',received-10,today+365,'ACTIVE','TEST-AGREEMENT-A',60,actor) returning id into agreement;
  if not exists(select 1 from public.agreements where id=agreement and agreement_number ~ '^AGR-TST-[0-9]{4}-[0-9]{3,}$') then
    raise exception 'Agreement numbering failed';
  end if;

  perform set_config('role','authenticated',true);
  representative:=public.save_agreement_representative(null,client,agreement,'Test representative','COMPANY_ID','TEST-ID','',true);
  if not exists(select 1 from public.authorized_representatives where id=representative and valid_from=received-10 and valid_to=today+365) then
    raise exception 'Representative dates did not follow agreement';
  end if;
  amendment:=public.save_agreement_amendment(agreement,today+1,'TEST-AGREEMENT-B',30,'Signed price revision');
  begin
    perform public.review_agreement_amendment(amendment,true,'Checked signed evidence');
    raise exception 'Self approval was accepted';
  exception when others then if sqlerrm not like '%Another authorized%' then raise; end if; end;
  signed_number:=public.next_erp_number('DOCUMENT','GEL',extract(year from today)::integer);
  insert into public.documents(document_number,document_type,reference_type,reference_id,object_path,file_name,mime_type,size_bytes,checksum_sha256,uploaded_by)
  values(signed_number,'CLIENT_AGREEMENT_AMENDMENT','AGREEMENT',agreement,'test-rollback/amendment.pdf','test.pdf','application/pdf',1,'test-only',actor);
  perform public.attach_agreement_amendment_document(amendment,signed_number);
  perform set_config('request.jwt.claim.sub',reviewer::text,true);
  perform public.review_agreement_amendment(amendment,true,'Signed prices and effective date checked');
  perform set_config('role','postgres',true);
  if (private.agreement_terms_on(agreement,today)).tariff_version<>'TEST-AGREEMENT-A'
    or (private.agreement_terms_on(agreement,today+1)).tariff_version<>'TEST-AGREEMENT-B' then
    raise exception 'Amendment price dates are incorrect';
  end if;
  begin
    update public.agreements set tariff_version='TEST-AGREEMENT-B' where id=agreement;
    raise exception 'An approved agreement was overwritten';
  exception when others then if sqlerrm not like '%Use an amendment%' then raise; end if; end;
  -- Recreate an amendment already approved in the past solely for historical billing regression.
  insert into public.agreement_versions(agreement_id,revision,document_number,effective_from,tariff_version,bag_weight_kg,reason,status,prepared_by,reviewed_by)
  values(agreement,3,'TEST-HISTORIC-AMENDMENT',switch_day,'TEST-AGREEMENT-B',30,'Historical billing fixture','APPROVED',actor,reviewer) returning id into version_id;
  perform set_config('request.jwt.claim.sub',actor::text,true);
  perform set_config('role','authenticated',true);
  saved:=public.save_receipt_workflow(jsonb_build_object(
    'clientDatabaseId',client,'warehouseDatabaseId',warehouse,'agreementDatabaseId',agreement,'representativeDatabaseId',representative,
    'receivedAt',received::text||'T09:00:00+03:00','coffeeType','Washed','processingMethod','Semi-washed',
    'bags',10,'netWeightKg',600,'truckPlate','AGREEMENT-ROLLBACK','section','Warehouse 1',
    'driverName','Test driver','sealNumber','TEST','weighbridgeRef','TEST-SCALE','origin','Guji','grade','Grade 5',
    'cropYear',extract(year from received),'bagWeightKg',1,'grossWeightKg',1610,'tareWeightKg',1010,'vehicleTareWeightKg',1000,
    'emptyBagWeightKg',10,'moisturePercent',10,'wetCoffee',false,'declaredBags',10,'declaredWeightKg',600,
    'arrivalPurpose','Test','certificationStatus','NOT_CERTIFIED'));
  receipt:=(saved->>'id')::uuid;
  perform public.submit_receipt_for_review(receipt);
  select id into quantity_check from public.quantity_checks where reference_id=receipt and stage='ARRIVAL' and status='PENDING';
  perform set_config('request.jwt.claim.sub',reviewer::text,true);
  context:=public.operation_record_context('QUANTITY_CHECK',quantity_check);
  perform public.review_operation('QUANTITY_CHECK',quantity_check,'APPROVED','Physical stock and documents checked',context->>'version');
  select id into lot from public.coffee_lots where receipt_id=receipt;
  saved:=public.record_storage_rent(client,lot,'NO_PROCESSING',received,'TEST','Rollback rent');
  rent:=(saved->>'id')::uuid;
  quote:=public.quote_storage_billing(client,lot,'NO_PROCESSING',received,today-1,false,'TEST-AGREEMENT-A');
  if (quote->>'amount')::numeric<>750 then raise exception 'Date-based quote was %, expected 750',quote->>'amount'; end if;
  posted:=public.post_storage_rent_billing(rent,today-1,'TEST-AGREEMENT-A');
  if jsonb_array_length(posted->'run_ids')<>2 then raise exception 'Billing did not split at the amendment date'; end if;
  select sum(total_amount) into amount from public.storage_billing_runs where lot_id=lot;
  if amount<>750 then raise exception 'Posted rent did not match quote'; end if;
  perform set_config('request.jwt.claim.sub',actor::text,true);
  perform set_config('role','postgres',true);
  saved:=private.materialize_service_job(client,'OTHER',switch_day-1,'Before amendment service',1,'bags',1,reviewer,null,'TEST','Rollback service');
  saved:=private.materialize_service_job(client,'OTHER',switch_day,'After amendment service',1,'bags',2,reviewer,null,'TEST','Rollback service');
  if not exists(select 1 from public.service_events where id=(saved->>'service_event_id')::uuid and tariff_version='TEST-AGREEMENT-B' and total_amount=2) then
    raise exception 'Service date did not select amended prices';
  end if;
  perform set_config('role','authenticated',true);
  perform set_config('request.jwt.claim.sub',reviewer::text,true);
  if not exists(select 1 from public.storage_billing_run_days where run_id in (select id from public.storage_billing_runs where lot_id=lot)
    and charge_date=switch_day and bag_weight_kg=30 and applied_tariff_version='TEST-AGREEMENT-B' and agreement_version_id=version_id) then
    raise exception 'Daily price evidence missing';
  end if;
  begin
    perform public.post_storage_rent_billing(rent,today-1,'TEST-AGREEMENT-A');
    raise exception 'Repeated billing accepted';
  exception when others then if sqlerrm not like '%completed storage days%' then raise; end if; end;
  report:=public.historical_coffee_stock_report(received,today-1,'Grade 5','NOT_CERTIFIED','ARRIVAL');
  if not exists(select 1 from jsonb_array_elements(report->'rows') row where (row->>'id')::uuid=lot
    and (row->>'closing_kg')::numeric=600 and (row->>'closing_bags')::numeric=10) then raise exception 'Historical stock classification failed'; end if;
  renewed:=public.renew_client_agreement(agreement,today+366,today+730,'TEST-AGREEMENT-B',30);
  perform public.save_agreement_representative(null,client,renewed,'Test representative','COMPANY_ID','TEST-ID','',true);
  perform set_config('role','postgres',true);
  if not exists(select 1 from public.agreements where id=renewed and renewed_from_id=agreement and family_id=agreement
    and agreement_number like 'AGR-TST-'||extract(year from today+366)::integer||'-%') then raise exception 'Renewal lineage or numbering failed'; end if;
  insert into public.agreements(client_id,agreement_number,effective_from,effective_to,status,tariff_version,default_bag_weight_kg,created_by)
  values(client,'AUTO',received-100,today-1,'ACTIVE','TEST-AGREEMENT-A',60,actor) returning id into expired;
  perform set_config('role','authenticated',true);
  expired_rep:=public.save_agreement_representative(null,client,expired,'Expired authorization','FAYDA','TEST-IDENTIFICATION','',true);
  perform set_config('role','postgres',true);
  perform private.expire_agreement_terms();
  if (select status from public.agreements where id=expired)<>'EXPIRED'
    or (select active from public.authorized_representatives where id=expired_rep) then raise exception 'Agreement expiry did not deactivate authorization'; end if;
  if (select sum(total_amount) from public.storage_billing_runs where lot_id=lot)<>750 then raise exception 'Saved billing changed after renewal'; end if;
  perform set_config('request.jwt.claim.sub',actor::text,true);
  perform set_config('role','authenticated',true);
  saved:=public.create_client_setup(
    jsonb_build_object('code','AUTO-NEW','legalName','New Onboarding Regression','tin','','phone','','email',''),
    jsonb_build_object('agreementNumber','AUTO','effectiveFrom',today,'effectiveTo',today+365,'status','ACTIVE','defaultBagWeightKg',60,'tariffVersion','TEST-AGREEMENT-A'),
    jsonb_build_array(jsonb_build_object('fullName','Onboarding representative','identityType','COMPANY_ID','identityNumber','NEW-ID','phone','','validFrom',today,'validTo',today+365,'active',true)));
  if not exists(select 1 from public.authorized_representatives r where r.client_id=(saved->>'clientId')::uuid
    and r.agreement_id=(saved->>'agreementId')::uuid and r.identity_type='COMPANY_ID') then
    raise exception 'Inline onboarding representative was not linked';
  end if;
end;
$test$;
select 'Agreement, renewal, representative, dated pricing, duplicate billing and historical stock checks passed' as result;
rollback;
