# Laboratory sample evaluation

## Database availability

Open the deployment with `?view=Laboratory`. The production deployment uses the existing Hayked Supabase project for laboratory records and must have `NEXT_PUBLIC_LAB_DATABASE_ENABLED=true` after the laboratory baseline, grade guard, and service migrations are applied. When the flag is unset or `false`, the Laboratory menu remains a read-only interface: registration, approval, and PDF generation are disabled. The local development environment uses its separate local database. Client email remains disabled unless configured separately.

## Staff workflow

1. Choose one of three categories in the same intake form: **Company quality control** for Hayked or Sibu-owned coffee; **Warehouse client testing** for a client's coffee already in Hayked's warehouse; or **Independent external testing** for a sample supplied from outside the warehouse. An existing customer can still submit an independent external sample. A manager or administrator registers a new customer in Clients before intake.
2. Company work identifies Hayked or Sibu. A recorded Hayked-owned lot may be linked; Sibu lot ownership is not yet represented separately, so Sibu samples remain independent. Warehouse client work requires an active client and a linked client-owned lot. Independent external work requires an active client and no warehouse lot. Both client categories receive a unique `LAB-REQ-YYYY-NNNNNN` number and appear in the laboratory list; registration does not send a separate notification.
3. Record the collector, collection time, received date, reason, and an optional note. Reasons for company and warehouse client work include arrival, processing, storage, or other; warehouse clients may also request a test. Registering a sample does not withdraw or move stock in the inventory ledger.
4. Choose Washed, Natural, or UG (undergrade) as the assessment category.
5. Record green coffee findings, cup findings, scores, a proposed grade, and comments. Attach the source sheet or evidence if available.
6. Submit the draft. A different quality manager, warehouse manager, or system administrator reviews and approves it.
7. Approval freezes a report snapshot with a unique `LAB-RPT-YYYY-NNNNNN` number. Staff can open the A4 Hayked PDF to print it or download a copy. Configured email is available for approved warehouse client and independent external reports.
8. To correct an approved result, a quality manager, warehouse manager, or administrator reopens the sample. The earlier report remains available; a new approval creates the next version and another report number.

Previously classified company records become Company quality control when their lot linkage is consistent; external records linked to a client-owned lot become Warehouse client testing, and those without a lot remain Independent external testing. Ambiguous legacy lot links remain unclassified for manual review. Existing sample codes, approved report versions, and configured client email access are preserved. Sequential numbers are unique but may have gaps after canceled transactions.

This service flow lives only in the Laboratory module. It does not create a billable service event, invoice, or charge. No laboratory rate has been approved or entered.

The sample form supplied by the user is a reference for fields only. For this Hayked entry workflow, assessors select Grade 1–5 for Washed or Natural, and UG for an undergrade sample. Natural means dry/unwashed processing; UG means undergrade and does not itself describe the processing method. The Ethiopian Commodity Exchange's [washed](https://www.ecx.com.et/Pages/downloads/Contracts/Coffee/WASHED.pdf) and [unwashed](https://www.ecx.com.et/Pages/downloads/Contracts/Coffee/UNWASHED.pdf) contract references include grades beyond 5 as well as UG; the 1–5 choices here are the requested operational subset, not a claim that those are all official grades. Confirm whether Hayked also needs grades 6–9 before using this selection for formal classification.

The application does not copy the reference form's third-party branding, calculate a grade from its 40%/60% headings, decide export eligibility, or create a charge from a result. Hayked must supply its grading rules and approved laboratory rates before those actions can be automated. The result is separate from the GRN's original grade and moisture and from dispatch holds. Numeric fields accept only measurements/scores; examples in text fields guide entry but are not saved as results.

## Email setup

Email is optional for the database-and-print release. Leave `NEXT_PUBLIC_LAB_EMAIL_ENABLED` unset or `false` to hide the email action. When email is ready, the server needs `NEXT_PUBLIC_SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY`, `RESEND_API_KEY`, and `LAB_REPORT_FROM_EMAIL`, and `NEXT_PUBLIC_LAB_EMAIL_ENABLED=true` exposes the action. Use a verified sender address in `LAB_REPORT_FROM_EMAIL`. Server credentials belong in the deployment platform's secret settings, never browser variables or Git. The app sends a PDF attachment through Resend only after a manager clicks **Send approved PDF to client**. The client must be active and have a valid email address in the ERP.

The email history records the report version, recipient, sender, request time, provider message ID, and outcome. `ACCEPTED` means the provider accepted the email request; it is not proof that the client's mailbox received it. A definite provider rejection can be retried. `PENDING` and `UNKNOWN` require checking the provider before another send, because the message may already have been sent.

## Access and deployment

`quality_manager`, `processing_supervisor`, `warehouse_manager`, and `system_admin` roles may record and submit. Only a different quality manager, warehouse manager, or administrator can approve. Those reviewer roles may email approved client results when email is configured. The quality manager can access the laboratory and the client and lot references needed there; this role does not grant finance, dispatch, or warehouse posting rights. Other staff roles can read reports.

Apply the laboratory baseline migration, `laboratory_category_grade_guard`, `20261105120000_laboratory_services`, and `20261105130000_laboratory_three_service_categories` in order to a copied or local Supabase database first. The service migrations add sample context, request/report number sequences, the quality manager role, and three guarded intake categories. They do not alter warehouse or financial ledgers. Verify the target database migration history before release. Test the workflow with two real staff accounts and an email provider test destination before any client-facing send. The repository's Phase 1 production gate remains in force.

PDF text currently uses the standard Latin report font. If a client name or observation contains characters outside that font, PDF creation returns an error instead of changing the text. Add an approved embedded Unicode font before sending multilingual reports.
