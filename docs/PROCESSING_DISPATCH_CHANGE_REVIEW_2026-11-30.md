# Processing and dispatch change review

The implementation was initially verified locally against the existing working tree, preserving unrelated edits. On 1 December 2026 the release was pushed to `release/processing-review-20261201`, its database migrations were installed after a rollback-only hosted preflight, and the application was published on the existing live site. No passwords or staff assignments were changed. See `docs/RELEASE_CHECK_2026-12-01.md` for release evidence and remaining manual checks.

## Implemented behavior

- Processing requests save product, expected kilograms, expected coffee type and expected grade separately from input stock and measured completion. Draft correction includes these fields and preserves review history.
- Client reject entry requires type, bags and kilograms. Warehouse location and weighing evidence are shared across the reject rows. Colour sort and Gravity are available; other labels can be entered without inventing names from the unreadable image.
- Reject balances are grouped by client, with expandable type and source-lot quantities. Underlying lots and stock movements remain traceable. Client identity, rather than just the displayed name, is used for grouping.
- Sabia is a distinct special job with client-reject-only sources. A processing request whose product is Sabia also accepts rejects only. Both paths enforce this in the database as well as in the form. Sabia processing uses the reject allowance; the separate combine-only special job requires equal measured input and output weight.
- Confirmed rates are 21% for unprocessed/unwashed arrivals, 2.5% for washed/already processed inputs, and 8% for client rejects. Reject classification takes precedence over coffee type.
- New queued input lines save their rate and basis. Reconciliation sums `input kg × rate / 100`, rounds the total once to three decimal places, and shows each input's contribution. Older open orders use the confirmed rules when no rate snapshot exists. Already posted historical quantities are not rewritten.
- Completion entry offers accepted coffee and client reject only. A measured weight difference is calculated, requires an explanation, and remains recorded internally for mass balance. An over-allowance completion still requires an independently approved processing exception and evidence.
- Processing requests, dispatch delivery/weight notes, and gate permits use separate print templates. Inputs beyond ten rows continue on another sheet. Multi-lot dispatch has a separate breakdown attachment. Printed dispatch quantities use the posted departure, not the source lot's remaining balance.
- Normal dispatch obtains a separate gate-exit number on posting after its existing exit check. ECX departures require an independent manager to verify actual gross, vehicle tare, empty bags, counted bags and evidence before issuing final papers. Destination receipt is blocked while a new ECX exit is pending. Historical ECX records are not represented as verified exits.

## Migration and release order

Apply `supabase/migrations/20261130203027_production_reject_sabia_dispatch_papers.sql` to an isolated local/staging database first. It extends existing tables and preserves existing function authorization and stock posting boundaries. Deploy the matching application only after migration and operational verification succeed.

The local database at port 55322 is now running. Before updating it, a transactionally consistent snapshot of local data and public/private function definitions was saved in the ignored `tmp/local-db-backups` directory. Pending migrations were applied only to the loopback database. The CLI initially stopped at a `LOCK TABLE` outside a transaction; the remaining migrations were applied with explicit per-file transactions and successful migration-history entries. The unused sequence from that interrupted migration was recreated inside its successful transaction. No data reset was performed.

The app also referenced a missing `get_my_view_access` function. Migration `20261130210902_restore_staff_view_access.sql` restores that lookup and the existing administration module's view-override endpoints. Role defaults match `app/role-permissions.ts`; the overrides table starts empty, and no user's role, active flag or permission assignment was changed. Database function lint passed. The new SQL regression verifies administrator access, the manager/administration boundary, rejection of non-admin permission edits, and no access for inactive or unknown profiles. Browser verification confirmed successful local admin sign-in, a connected dashboard, and the updated Processing form loading its clients and expected production controls. Full stock-posting acceptance scenarios below still require separate verification.

## Review workspace update — 1 December 2026

- Processing requests/orders, normal dispatch and ECX transfer reviews now show structured operational details on the left and a document preview on the right. Approval and return controls remain with the details and retain their existing permissions and note requirements.
- The right pane switches between the printable form and attached supporting files. It offers fit-to-width and fixed zoom, previews PDFs/images, selects the newest saved file by default, and provides an original-file link or a retry message when a file cannot be loaded.
- On narrower screens the two panes stack. On desktop each pane scrolls independently. Printing removes the review controls and preview scaling, including when the attached-file tab was selected. Existing final-print eligibility remains enforced.
- Submission history is expandable. Full source details remain available without occupying the main review space. No review decision or stock posting was made while checking the layout.
- Current verification: ESLint, TypeScript and all eight focused review/paper rendering tests passed. The full build/test command was blocked by automatic approval review after an unexpected Visual Studio telemetry connection; this run is not counted as a full regression pass.
- Live browser checks covered an approved request with print controls, a pending request with its decision controls, desktop columns, a 390px stacked layout without horizontal overflow, and missing-file error/retry behavior. The seeded `Request-00239.jpg` attachment has metadata but no matching storage object, so a successful real PDF/image preview remains to be checked with an available file. The local database runtime was restarted without resetting data. A physical print/PDF export was not performed in this pass.

## Source-form review still needed

- The supplied reject table is only 179 × 137 pixels. The remaining reject labels cannot be confidently transcribed. A clearer table or a typed list is needed to complete its preset choices.
- The three print layouts are reconstructed drafts, not approved exact replicas. Some source wording and the original logo cannot be reliably recovered from the photos. Clear, straight-on blank forms and the original logo are needed for exact text, spacing, paper-size and logo matching. The current reconstructed Amharic labels must be checked against those originals before issuing official papers.

## Verification

- Production application build, client bundle budget, ESLint and TypeScript checks.
- Full JavaScript regression suite, including new tests for mixed input allowances, negative/invalid weights, expected production limits, Sabia source eligibility and print eligibility.
- Rendered-paper tests cover depleted source lots, ECX departure versus received weight, escaping client text, multi-lot attachments and more than ten request inputs.
- Browser review used synthetic local print samples only. It does not establish exact equivalence to the source forms or validate database posting.

## Staging acceptance scenarios

1. Process 1,000 kg of unwashed arrival, 500 kg of already processed coffee of the same coffee type, and 200 kg of client rejects belonging to one client. Verify allowances of 210 + 12.5 + 16 = **238.5 kg**.
2. Record accepted coffee and multiple reject types. Verify shared evidence, positive bags/kg, automatic weight difference, no negative stock, and exactly one posting after an independent review.
3. Try a weight difference over 238.5 kg without an approved processing exception; verify rejection and transaction rollback.
4. Select Sabia in both the processing request and special-job forms. Try arrival stock, another client's stock and Hayked-owned stock; each must be rejected on the server. Confirm source balances and the single traceable Sabia output after approval.
5. Complete normal dispatch exit checks and verify the delivery note and separately numbered exit permit. Retry posting and confirm no second stock movement or second permit number.
6. Post an ECX departure in staging. Confirm the sender cannot verify their own exit, mismatched kg/bags fail, final papers remain unavailable while pending, and destination receipt becomes available only after verification.
7. Compare all printouts with the original blank papers at actual size before approving official use.
