# Hayked workflow release

## Stock print table and demo representative IDs — November 21, 2026

Replaced printing the current-stock screen grid with app/current-stock-print.tsx, a dedicated table with client/lot/coffee/warehouse/certification/bags/kg/status columns and totals. Scoped print rules in app/globals.css remove unrelated screen layout and its reserved space, use an A4 landscape named page, and repeat table headings without scroll containers. Wired from app/core-operations.tsx. Type checking, lint, build, bundle checks and 94 tests passed. Browser print preview remains unverified; browser-supplied headers/footers are controlled in the print dialog.

Completed the previous user-authorized example-ID task by applying migration 20261121095005_example_representative_company_ids.sql. Classified 28 representatives as COMPANY_ID using visibly synthetic DEMO-company-sequence numbers. Retained previous values in private.representative_demo_id_history. A rollback preflight and atomic live comparison confirmed unchanged names, client/agreement links, dates and active status.


## Existing agreement numbers corrected — November 21, 2026

Applied migration 20261121094614_normalize_existing_agreement_numbers.sql locally in source and to the live database. Corrected all 16 agreement numbers and matching baseline version numbers to AGR-company letters-start year-sequence. For example Sibu is AGR-SIB-2026-001 and its next amendment resolves to AGR-SIB-2026-002. Retained private.agreement_number_history mappings. Existing UUID relationships and signed/audit snapshots remain intact. A rollback preflight and an atomic live check confirmed unchanged clients, dates, tariffs, bag weights and statuses. The terms-protection trigger was restored before commit. Security advisors reported no error-level issues. No application deployment or new application tests were required for this data-only migration.


## Receiving review workspace — November 21, 2026

Added app/receiving-review.tsx and integrated it into pending receiving reviews in app/operational-record.tsx. Reviewers see delivery-versus-received bags/kg and signed differences, grouped client/delivery/weights/certification details, and automatic document preview. Attachment selection, image rotation/zoom/reset, full-file links, PDF native toolbar guidance, retry and empty states are included. Smaller screens use Details/Document tabs. The receiving decision panel is in normal flow to avoid obscuring the review. Added Back to Receiving, using browser history for a recognized receiving origin and an explicit receiving fallback. Approval roles, independence and required notes remain unchanged. Changes also include app/globals.css; no database migration. Type checking, lint, build, bundle budget and 94 tests passed. Signed-in visual/mobile review remains unverified.


## Excel exports — November 21, 2026

Implemented XLSX exports for Reports, current/historical stock, movement history, receiving, processing, dispatch, client balances/statements, invoices, payments, unbilled services and filtered labour/service history. Exported rows use the same authorized data and filters as the screens; history exports the full filtered array before page slicing. Workbooks contain Summary and Details sheets, typed numbers/dates, frozen headers, autofilters, widths and numeric formats. Text remains literal, including formula-like strings. The server validates report size and cells and requires a verified active staff session; no service-role credentials or additional data reads are used. Maximum 25,000 rows; oversized requests fail explicitly.

New files: app/excel-export-button.tsx, app/api/reports/excel/route.ts, lib/excel-export.ts, lib/excel-workbook.ts and tests/excel-export.test.mjs. Wired the buttons into core, historical stock, management, processing, dispatch, finance and warehouse-controls components. Added pinned exceljs 4.4.0 and its lockfile; the library stays server-side. No database migration. Type checking, lint, production build, client bundle budget and 94 tests passed, including Excel write/read round trips, text safety and locale-specific numbers. Signed-in browser download and desktop Excel visual checks remain unverified.


## Essential business document layouts — November 21, 2026

Added app/business-document.tsx with explicit field selection for receiving, processing requests/orders, dispatch, invoices, payments, credit notes, labour, services, ownership transfers, transformations and rent. OperationalRecord now separates this document from collapsible full review details; empty fields and unresolved identifiers are omitted. Related records use compact, selected-column tables instead of recursive raw records. Stock reports and agreement summaries retain their dedicated layouts. Changes: app/business-document.tsx, app/operational-record.tsx and app/globals.css. No database changes. Type checking, lint and 91 tests passed; print-preview visual verification remains pending.

Excel export plan (not implemented): add Export Excel alongside Print for current/historical stock, stock movements, receiving, processing, dispatch, invoices/payments, client balances and labour/service reports. Export the complete authorized filtered result, not only the displayed page. Use a Summary sheet with filters, period, export time and totals, plus a Details sheet with typed numeric/date cells, units, clear headings, frozen header and autofilter. Exclude internal identifiers, attachments and review snapshots; neutralize spreadsheet formula injection in text. Validate exported totals against the screen and enforce existing permissions. Prioritize stock reports, then finance, then operational registers.


## Print report layout follow-up — November 21, 2026

Corrected the historical report's compressed on-screen totals with padded cells, right-aligned numeric totals, section spacing and a closing-balance highlight. Print styles remove the 380px scroll limit and overflow from the lot table, allow normal page flow and repeat table headings. Added visible milestone document links to posted receiving rows, processing order rows, and posted dispatch rows. Invoice and payment links remain in their details; approved agreement summaries remain in agreement version history. Files: app/globals.css, app/core-operations.tsx, app/processing-operations.tsx, app/dispatch-operations.tsx. Type checking, lint, build and 91 tests passed; no database change. Browser print-preview verification remains outstanding.


## Stock filters and printable milestones — November 21, 2026

Stock now has separate Current and Historical views. Current stock uses a wide search field, visible client/grade/certification/status/warehouse filters, category tabs, removable filter chips, Clear all, matching lot/bag/kg totals and a printable filtered report. Historical stock has This month / Last month shortcuts, custom dates, client/search/grade/stage/certification filters and printable opening/movement/closing balances. Warehouse filtering applies to current stock; historical location reconstruction is not provided by the stored movement report.

Operational documents exclude supporting-file controls, review history and technical metadata from print. Receiving and dispatch print after posting; approved processing instructions, intake and posted completion handovers retain their milestone print actions. Draft invoices are explicitly labelled by status. Internal quantity checks, approval decisions and credit clearances have no print action. Generic upload controls are removed from pending approval pages; optional evidence remains collapsed on completed records. Mandatory evidence rules, including signed agreement amendments, remain enforced. Approved agreement versions have a printable ERP terms summary with price reference and signature spaces; the signed agreement remains the full legal document.

Files: app/core-operations.tsx, app/historical-stock.tsx, app/operational-record.tsx, app/agreement-lifecycle.tsx, app/document-milestones.ts, app/globals.css, tests/document-milestones.test.mjs and package.json. No database migration. Type checking, lint, build, client bundle budget and 91 application tests passed. Authenticated visual/mobile and print-preview verification remains unavailable because browser access is disabled in Work settings.


## Receiving warehouse selection — November 21, 2026

Receiving now presents one required Warehouse selector: Warehouse 1, Warehouse 2 or Warehouse 3. The duplicate site and section selectors have been removed from the form. The selected physical location is saved in the existing receipt section field and copied to the posted stock lot by the existing GRN workflow. The receipt summary displays the numbered location.

The site UUID and code remain internal: new receipts use the configured GEL site; draft edits preserve their original site reference. This preserves document numbering, organization authorization, stock-ledger references and historical receipts. No database migration or historical stock relabelling was required. Draft receipts with an older location require an explicit numbered warehouse choice when edited.

Changed application files: `app/core-operations.tsx` and `lib/erp-data.ts`. `npm run typecheck`, `npm run lint`, `npm test` (88 tests, build and client bundle budget), and `git diff --check` passed. Signed-in browser verification remains unavailable.

## Detailed price editing — November 21, 2026

Checked the live tariff against the repository's Agreement 001/2018 storage transcription: it contains the expected 15 storage bands. The live version has no configured service rates, no invoice tax rate, and no independent verification. These are visible configuration gaps; the rate editor does not invent or activate missing contract prices. The stored 90-day month interpretation still needs Finance confirmation against signed terms.

The Rates screen now shows storage prices in a table with category, day range, rate, charging unit, certification and source clause/page. Every copied band can be changed, including free periods. Finance can add/remove draft bands and edit category, day boundaries, certification, price and source. All service categories are available with description, charging unit and fixed unit price. Missing categories and services are identified. Coffee uses agreement-equivalent billing bags; empty-bag storage uses 50-bag units.

Migration `20261121073502_detailed_price_version_editor.sql` preserves the existing RPC signature and accepts complete storage-band arrays alongside legacy price-only payloads. It validates contiguous standard bands, nonoverlapping certified overrides, finite nonnegative prices, valid days, source pages and tax. Drafts still require two staff verifications and existing agreements require a signed, independently approved amendment.

Application files: `app/billing-workspace.tsx`, `app/price-version-rules.ts`, `app/globals.css`, `lib/erp-data.ts`, and the test command in `package.json`. Regression checks are in `tests/price-version-rules.test.mjs` and rollback-only `supabase/tests/detailed_price_versions.test.sql`. Type checking, lint, the application build and 88 application tests passed. Database tests passed before installation and again afterward; zero test price versions remained. Security advisors reported no error-level issues. Signed-in visual checks remain unverified.

Further contract work: multiple grade/task variants sharing a service type and charging unit, percentage surcharges, quantity minimums, and actual-cost rules require specific billing mappings. The current service catalog supports one fixed price per service type/unit. No reviewed guide amount was silently activated to work around those limits.

## Final follow-up release — November 19, 2026

Deployment `dpl_FKzK2G9JvhAQB2xNDgN7bKDPipB1` supersedes the earlier deployment below and was promoted to the public production domain. Both deployment and production health checks report a reachable database.

The remaining agreement lifecycle, representative authorization, historical stock breakdown, and effective-dated billing changes are now implemented locally and installed live. Applied migrations: `20261119071330_agreement_versions_and_authorizations.sql`, `20261119071331_historical_stock_breakdowns.sql`, and `20261119071934_agreement_dated_billing.sql`.

Main application files: `app/agreement-lifecycle.tsx`, `app/agreement-representative-form.tsx`, `app/core-operations.tsx`, `app/historical-stock.tsx`, `app/crop-seasons.ts`, `app/finance-rules.ts`, `app/finance-operations.tsx`, `app/billing-workspace.tsx`, and `lib/erp-data.ts`.

Amendments require signed evidence and independent approval, retain history, and take effect today or later. Services use the applicable service-date terms; storage billing splits periods when prices or billing bag weights change. Renewals receive a new agreement number and require representative authorization for that renewal. Stored lots continue using their last applicable family terms after expiry until renewal terms become effective. Expiry runs at midnight Addis Ababa time. Crop-season defaults change at Ethiopian New Year and display two Gregorian years.

Verification: type checking, lint, Next.js deployment build, client bundle budget, and all 85 application tests passed. The rollback-only database integration test covers amendments, signed evidence, independent approval, renewal, expiry, dated service pricing, split storage billing, duplicate-post prevention, and historical stock. Installed migration checks found 16 agreement baseline versions, zero active unlinked representatives, and zero remaining test documents.

Outstanding staff review: 24 legacy representatives need their identification classified as Fayda or company ID. Their existing numbers were preserved. Confirm the temporary processing-loss defaults for Semi-washed, Anaerobic, and Fermented; each currently allows selection of the existing Washed or Unwashed calculation rule. Historical certification uses recorded certificate validity at the reporting date and cannot reconstruct undocumented certificate changes. Signed-in visual and responsive checks remain unverified because local browser access is disabled in Work settings.

The sections below record the earlier release and its then-pending steps; the follow-up above resolves agreement implementation and migration installation.

The completed local workflow changes were released on November 19, 2026. Production Billing's earlier repair remains a separate migration. Existing feature access controls and the production-assistant weighbridge screen were merged from the trial-staff release source before the final promotion.

## Release check on November 19, 2026

The Hayked project was paused. After the user signed into the owning account in Brave, it was resumed and reached ACTIVE_HEALTHY. The linked CLI connection works again. The Supabase plugin still represents a different account, so the release used the linked CLI connection.

The final deployment is dpl_8KnhX1e9KvczJSxXmqpNSUoJtx2r, at https://hayked-coffee-warehouse-57yvd3gof-joni-building-s-projects.vercel.app. It uses Node.js 24 and the existing production environment variables. The public site is https://hayked-coffee-warehouse-erp.vercel.app.

The application passed type checking, lint, the production build, and 81 application tests. Two additional processing-method rule tests passed separately. A database test exercised receiving, independent review, processing intake and completion, ownership transfer, dispatch discrepancy review and correction, invoice credit, and payment settlement. Its test transactions were rolled back. Verification confirmed the original staff role counts and zero test receipts afterward. Browser verification confirmed the secure production sign-in screen. Signed-in browser verification remains for warehouse staff.

Security advisors continue to warn about the application's exposed, role-checked SECURITY DEFINER functions and disabled leaked-password protection. No new anonymous execution permissions were granted by this release. A wider security review remains outside this deployment.

Use the Next.js release build to match the Vercel configuration. Production-assistant navigation and create-only processing permissions have been restored from the existing trial-staff release source. Verify the database authorization for those roles before promotion.

Recheck remote migration history before installing the later local migrations.

- 20261110130000 saves dispatch document quantities with exit evidence.
- 20261110131000 provides historical stock totals.
- 20261110132000 makes processing paper notes optional.
- 20261110133000 generates client codes.
- 20261119061956 begins agreement change history with an installation baseline and subsequent term snapshots. Amendment approval, effective-dated rate selection, renewal numbering, and representative agreement links still require implementation.
- 20261119062351 records Semi-washed, Anaerobic, and Fermented receipt methods alongside the selected existing calculation rule. New entry defaults to Washed, with the rule visible and editable for the three new methods. Confirm the intended business defaults before the release.
- 20261119064551 restores the missing processing action endpoints, removes the obsolete intake ECX gate, and reconciles legacy completion, intake, dispatch, invoice, payment, and labour counters.

The November 10 processing submission, approval, optional ECX, and document-counter repairs were previously applied individually. Verify their current definitions before reconciling them with the broader workflow migrations.

The workflow migrations and their history entries were installed atomically after a rolled-back preflight. Credit settlement was corrected to recognize approved credits in the compact legacy payment function as well as its formatted variant. The preview and final production health checks reported a reachable database.

Apply the new migrations in timestamp order, after the existing Billing repair: `20261109111608` (review, receiving and transport), `20261109120000` (service and labor), `20261109123000` (ownership), `20261109130000` (invoice credit), and `20261109133000` (correction and review integration). These preserve posted stock history and issued invoice lines. ECX transfers remain outside this release.

Use `npm run typecheck`, `npm run lint`, and `npm test` for the app. Run `tests/operational-workflows.local.sql` on a copy containing the migrations and local staff/client fixtures; it rolls back all test transactions. Exercise the role-specific Approval Center, receiving and handover PDFs, stock tag scans, and Billing on an authenticated preview before promoting. Check that authorized roles have a second person available to review each workflow, and verify service rates and inclusions against signed agreements before billing.
