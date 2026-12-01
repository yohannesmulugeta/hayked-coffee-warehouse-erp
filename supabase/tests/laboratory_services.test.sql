begin;
select plan(22);

-- Temporarily use the seeded processing account as the dedicated quality role.
update public.profiles set role = 'quality_manager'
where id = '10000000-0000-0000-0000-000000000004';
set local role authenticated;
set local request.jwt.claim.sub = '10000000-0000-0000-0000-000000000004';

select ok((select count(*) > 0 from public.clients), 'Quality manager can find clients for lab requests');
select ok((select count(*) > 0 from public.coffee_lots), 'Quality manager can find warehouse lots');
select lives_ok($sql$select public.next_erp_number('DOCUMENT')$sql$,
  'Quality manager can number laboratory evidence');
select throws_like($sql$select public.next_erp_number('INVOICE')$sql$,
  '%do not have permission%', 'Quality manager cannot number finance records');
select throws_like($sql$select public.create_lab_service_sample(
  'EXTERNAL', null, null, null, current_date, 'Sidama', 'Washed',
  'CLIENT_REQUEST', 'Client representative', now(), null)$sql$,
  '%active client%', 'External requests require an active client');
select set_config('test.internal_lab_id', public.create_lab_service_sample(
  'COMPANY', 'SIBU', null, null, current_date, 'Sidama', 'Washed',
  'ARRIVAL', 'Sample collector', now(), 'Arrival sample')::text, true);
select is((select internal_entity from public.lab_samples where id = current_setting('test.internal_lab_id')::uuid),
  'SIBU', 'Company quality control records Sibu without a client record');
select ok((select request_number is null from public.lab_samples where id = current_setting('test.internal_lab_id')::uuid),
  'Company work does not receive a client request number');
select throws_like($sql$select public.create_lab_service_sample(
  'COMPANY', 'SIBU', null, '60000000-0000-0000-0000-000000000013', current_date, 'Sidama', 'Washed',
  'STORAGE', 'Sample collector', now(), null)$sql$,
  '%Hayked-owned lot%', 'Sibu samples cannot claim an unverified warehouse lot');
select set_config('test.hayked_lab_id', public.create_lab_service_sample(
  'COMPANY', 'HAYKED', null, '60000000-0000-0000-0000-000000000013', current_date, 'Sidama', 'Washed',
  'STORAGE', 'Sample collector', now(), null)::text, true);
select is((select service_type from public.lab_samples where id = current_setting('test.hayked_lab_id')::uuid),
  'COMPANY', 'Hayked-owned warehouse lot can be tested as company coffee');

select throws_like($sql$select public.create_lab_service_sample(
  'WAREHOUSE_CLIENT', null, '20000000-0000-0000-0000-000000000001', null,
  current_date, 'Wellega', 'Natural', 'ARRIVAL', 'Warehouse collector', now(), null)$sql$,
  '%client-owned warehouse lot%', 'Warehouse client testing requires a linked client lot');
select set_config('test.warehouse_lab_id', public.create_lab_service_sample(
  'WAREHOUSE_CLIENT', null, '20000000-0000-0000-0000-000000000001',
  '60000000-0000-0000-0000-000000000001', current_date, 'Wellega', 'Natural',
  'PROCESSING', 'Warehouse collector', now(), null)::text, true);
select ok((select request_number like 'LAB-REQ-%' from public.lab_samples
  where id = current_setting('test.warehouse_lab_id')::uuid),
  'Warehouse client testing receives a client request number');
select throws_like($sql$select public.create_lab_service_sample(
  'EXTERNAL', null, '20000000-0000-0000-0000-000000000001',
  '60000000-0000-0000-0000-000000000001', current_date, 'Wellega', 'Natural',
  'CLIENT_REQUEST', 'Client representative', now(), null)$sql$,
  '%cannot link to warehouse stock%', 'Independent external testing cannot claim a warehouse lot');

select set_config('test.external_lab_id', public.create_lab_service_sample(
  'EXTERNAL', null, '20000000-0000-0000-0000-000000000001', null,
  current_date, 'Wellega', 'Natural', 'CLIENT_REQUEST', 'Client representative', now(),
  'Independent customer sample')::text, true);
select ok((select request_number like 'LAB-REQ-%' from public.lab_samples
  where id = current_setting('test.external_lab_id')::uuid),
  'External request receives a numbered lab request');
select isnt((select sample_code from public.lab_samples where id = current_setting('test.internal_lab_id')::uuid),
  (select sample_code from public.lab_samples where id = current_setting('test.external_lab_id')::uuid),
  'Samples retain unique sequential codes');
select lives_ok($sql$select public.save_lab_sample(current_setting('test.external_lab_id')::uuid,
  '{"greenComment":"Checked","cupComment":"Checked","proposedGrade":"Grade 3"}'::jsonb)$sql$,
  'Quality manager can record the assessment');
select lives_ok($sql$select public.submit_lab_sample(current_setting('test.external_lab_id')::uuid)$sql$,
  'Quality manager can submit an external result for review');
select throws_like($sql$select public.approve_lab_sample(current_setting('test.external_lab_id')::uuid)$sql$,
  '%Another employee%', 'Quality manager cannot approve their own result');

set local request.jwt.claim.sub = '10000000-0000-0000-0000-000000000002';
select set_config('test.external_report_id', public.approve_lab_sample(current_setting('test.external_lab_id')::uuid)::text, true);
select ok((select report_number like 'LAB-RPT-%' from public.lab_reports
  where id = current_setting('test.external_report_id')::uuid),
  'Independent approval creates a unique report number');
select is((select snapshot->>'request_number' from public.lab_reports
  where id = current_setting('test.external_report_id')::uuid),
  (select request_number from public.lab_samples where id = current_setting('test.external_lab_id')::uuid),
  'Approved report freezes its external request reference');

select set_config('test.manager_lab_id', public.create_lab_service_sample(
  'COMPANY', 'HAYKED', null, null, current_date, 'Sidama', 'Washed',
  'STORAGE', 'Warehouse collector', now(), null)::text, true);
select lives_ok($sql$select public.save_lab_sample(current_setting('test.manager_lab_id')::uuid,
  '{"greenComment":"Checked","cupComment":"Checked","proposedGrade":"Grade 2"}'::jsonb)$sql$,
  'Manager can prepare an internal result');
select lives_ok($sql$select public.submit_lab_sample(current_setting('test.manager_lab_id')::uuid)$sql$,
  'Manager can submit an internal result');
set local request.jwt.claim.sub = '10000000-0000-0000-0000-000000000004';
select set_config('test.manager_report_id', public.approve_lab_sample(current_setting('test.manager_lab_id')::uuid)::text, true);
select ok((select report_number like 'LAB-RPT-%' from public.lab_reports
  where id = current_setting('test.manager_report_id')::uuid),
  'Quality manager can independently approve and number a report');

select * from finish();
rollback;
