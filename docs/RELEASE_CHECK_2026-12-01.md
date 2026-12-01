# Processing, dispatch and review release check

Release branch: `release/processing-review-20261201`.
Application and migration commit: `171dc375e664b23563b60fe53c4f1c514e255c1a`.
Live URL: https://hayked-coffee-warehouse-erp.vercel.app/

## Implemented changes to check

| Area | Expected behavior | Verification completed |
| --- | --- | --- |
| Processing request | Product, expected kg, expected coffee type and grade save separately from input quantities. Saved values populate the processing paper. | Validation and rendered-paper tests; installed fields checked on the hosted database. |
| Review | Operational details and decision controls appear on the left; printable form and supporting-file tabs appear on the right. | Local approved/pending browser checks, desktop/mobile layout and rendering tests. |
| Supporting files | Select the latest attachment, preview PDFs/images, or open the original. Missing objects show a retry message. | Empty and missing-object paths checked locally; a successful real attachment preview still needs a stored file. |
| Client rejects | Capture reject type, bags and kg. Stock groups by client and expands to show types and source lots. | Application regression tests; schema installed. Staff entry/posting acceptance remains. |
| Sabia | Both processing and special-job paths accept only that client's reject stock. | Source validation tests; authoritative migration preflight passed. Full posting acceptance remains. |
| Allowances | Unprocessed 21%, washed/processed 2.5%, client reject 8%; total allowance is the sum of each input's kg times its rate. | Single/mixed input tests passed. For 1,000 + 500 + 200 kg the allowance is 238.5 kg. |
| Normal/ECX dispatch | Delivery/weight notes and separate gate-exit papers use saved departure quantities. ECX final papers require exit verification. | Milestone and rendered-paper tests; hosted verifier installed. Full exit/posting acceptance remains. |
| Printing | Approved/posted milestones expose Print/PDF controls. Review controls stay off the paper. | Rendered-paper and eligibility tests; physical print/PDF export remains to be verified. |

## Release verification

- 106 application regression tests passed without invoking the blocked local build.
- All 13 focused production/review/paper tests passed again after the migration authorization correction.
- ESLint and TypeScript passed for the review implementation.
- Vercel preview builds completed successfully for the release commits. Preview has no database environment configuration and must not be promoted unchanged.
- A pre-release snapshot of 73 public/private tables, 171 function definitions, column metadata and constraints was saved outside Git.
- Both migrations passed a rollback-only transaction on the hosted Hayked database, including a saved-record context check.
- Both migrations were then installed atomically with migration-history entries. Stock lot counts, kg and bags, stock movement counts, invoice counts and payment counts were checked against the snapshot and remained unchanged.
- The existing hosted staff access catalog remains in place. The missing-lookup repair is a no-op when the installed lookup already exists. Existing request-creation and completion/transformation role authorization is preserved.
- Production `/api/health` reported `healthy` / `reachable` before the production rebuild.

## Production release verified

The account owner completed the hosting verification. GitHub reports a successful deployment of commit `171dc375e664b23563b60fe53c4f1c514e255c1a`, linked to deployment `8NRkAp7qKi4kamo4gRgxdmEXdC3P`.

Post-release checks on 1 December 2026 confirmed HTTP 200 from the public health endpoint with `healthy` / `reachable`. The public processing-record route also returned HTTP 200, and its served JavaScript contains the new printable-form, attachment, zoom, side-by-side review and expected-production fields. This confirms that the public domain serves the updated application, not just the old healthy release.

The browser connection stopped responding after verification, so authenticated post-release visual checks and actual PDF export remain for staff. Earlier local browser checks and hosted database preflight are recorded above. The live service checks used ordinary authenticated-free HTTP requests without changing data.

The reconstructed print templates still require comparison against clear original blank forms before they can be treated as exact official replicas. Remaining reject labels also need a legible source. No live business transaction or approval was posted during these checks.

Local build and Vercel CLI checks were blocked by automatic approval review because they attempted an unexpected Visual Studio telemetry connection. No bypass was used; publishing proceeded through the signed-in hosting dashboard, with hosted build verification.
