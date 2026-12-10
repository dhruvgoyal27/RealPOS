# RealPOS V6 — upgrade and acceptance guide

## For your existing GitHub Pages + Supabase installation

V6 is a complete source snapshot, built on V4/V5. It is a **release candidate**, not a production-certified deployment. Your V4 SQL already ran successfully, so use the single cumulative V6 migration. It includes V5's new product fields and replaces its inventory/checkout hotfix. Do not rerun V5 SQL after V6. The GitHub repository, hosting, and database have not been changed by this package.

### 1. Database first
1. Open your existing Supabase project → SQL Editor → New query.
2. Open `supabase/migrations/20261210_v6.sql` from this archive (or the separately supplied `RealPOS-V6-upgrade.sql`). Copy its entire contents and paste in SQL Editor.
3. Click Run. Expect Success / No rows returned. The migration is wrapped in one transaction. If there is an error, stop; do not upload the frontend yet. Share the full error text, with credentials removed.
4. Do not run `supabase/schema.sql` or the old `20261204_upgrade.sql` again on this upgraded database. For a completely new database only: base schema, then V4 migration, then V6 migration, in that order.

The upgrade does not delete business records. Because you told us the data is trial-only and your source ZIP is backed up, the guide does not require a database backup for this trial. For real business data, take a database backup before any upgrade.

### 2. GitHub source update
1. Extract the new ZIP. The ZIP contains the source files at its root, not a nested project directory.
2. Go to https://github.com/dhruvgoyal27/RealPOS → Code → main branch → Add file → Upload files.
3. Upload the extracted contents, retaining folders `admin`, `css`, `icons`, `js`, `supabase`, and `tests`. Replace matching paths. Do not upload the ZIP itself. If the browser drops folder structure, upload folder contents in their matching repository folders, or use GitHub Desktop.
4. The existing `js/config.js` in this package matches the previous project; if you changed the project URL/anon key since V4, preserve the current repository's configuration instead. Never put a service-role key in a browser file.
5. Commit with message `RealPOS V6 - ERP and Store Studio`. Check Actions → pages build and deployment for a successful build. If your previous repository contains `20261210_hotfix_and_storefront.sql`, it is superseded; do not execute it. The current package omits that obsolete file; keeping it in GitHub has no effect on a static Pages deployment.
6. Open https://dhruvgoyal27.github.io/RealPOS/ and use Ctrl+Shift+R. If the old appearance persists, DevTools → Application → Service Workers → Unregister, then reload. Clear site data only if necessary: it signs you out and clears your locally stored cart.

### 3. Where to configure
- `/admin/index.html`: date range, daily booked-sales trend, operations queue, stock alert counts and replenishment watch. Alert totals are current except unpaid-online orders, which use the selected period. Support counts cover all outlets; stock counts are product/outlet combinations. Financial reports still have limitations (booked vs collected sales, partial deliveries, refunds and cost estimates).
- `/admin/merchandising.html` (Store Studio): move homepage section blocks up/down; edit store accent, header tone, motion, hero/recently-viewed visibility; create up to 12 custom product collections, with manually selected products, a category, featured products or discounts; reorder and hide collections; set group headings, category position, colour and visibility. Save each panel separately. Category images still live in Products → Categories. Store preview opens the live shop; it is not an unpublished draft preview.
- `/admin/layout.html`: show/hide featured, category, deals and service sections; card density, rail count and text labels.
- `/admin/products.html`: featured checkbox, badge, homepage rank (higher first), multiple images, return windows, recommendations, channel prices; Stock button includes reorder threshold per outlet.
- `/admin/content.html`: banners and policy pages. Use your real product/category/banner images; no generic fake product imagery is inserted. Do not create fake ratings or discount claims.
- `/admin/settings.html`: shop information, payment options and delivery charges. Store accent is editable; ERP stays blue/white. Configure valid policy text, pincode delivery rules and real shop information. `/admin/zones.html` is for mapped areas.
- `/pos.html`: administrator billing; `/salesman.html`: salesman login; `/delivery.html`: delivery role; `/staff-workspace.html`: assigned inventory/support modules. Roles are still separated.

### 4. Acceptance checklist — run on trial data before serving real customers
Record Pass/Fail against each item. A SQL "Success" alone does not prove the transaction works.

| Area | Test / expected result |
| --- | --- |
| Admin login and role checks | Customer cannot open admin pages or call inventory/report/audit RPCs. Inventory-authorised staff can only query permitted outlets. |
| Inventory | Open register; search by barcode, name, category, brand and supplier. Include products without stock. Check previous/next and rates. |
| Stock audit | Start all/category/brand/selected product counts; verify a matching product exists. An open audit prevents a second for same outlet; continue it or discard without stock changes. Count, enter variance reason and apply. Verify stock ledger. |
| Checkout | Sign in as a customer (not admin); choose a valid saved address, pincode and COD. Place one order; verify exact order ID, recipient, prices, quantity deduction and stock move. |
| Checkout retry | Repeat the same submission with same v3 key (test environment); must return same order ID and deduct stock only once. New checkout after completing transaction uses a new key. The key is retained for same-payload retries within the current page session, not across browser reloads. |
| Delivery boundaries | Enable a polygon. Try saved coordinates inside/outside; outside rejected. Without a mapped address, polygon-enabled delivery must be rejected. Disable polygon if testing pincode-only. |
| POS / salesman | Scan product, choose customer/payment, verify configured channel price, print invoice and verify stock. Test insufficient stock and role restrictions. |
| Order cancellation | Customer may cancel before assignment; confirm stock is restored once. After assignment, customer cancellation must fail. Test admin/delivery cancellation and partial delivery. |
| My orders | Confirm order history, invoice, eligible support/return/exchange/replacement buttons. Confirm dates and remaining quantities. |
| Account | Edit profile, save/modify/default/remove mapped address, save GST details, payment preference, support request, clear recently viewed. |
| Password recovery | Configure Supabase Authentication → URL configuration: Site URL `https://dhruvgoyal27.github.io/RealPOS/`; allow redirect `https://dhruvgoyal27.github.io/RealPOS/reset.html`. Request a reset from login for each role and verify email delivery and login with new password. |
| Online payment | Leave Razorpay disabled until its functions, webhook, secrets, verification and refund process are tested. Never store raw card data, CVV or bank passwords. |
| Store Studio | Create a featured item and custom collection; choose group/colour for category; reorder sections, publish and refresh. Test mobile, desktop and reduced motion. |
| Accounts and GST | Reconcile test invoices, cancellations, payment balances, sales channels, tax register CSV and purchase data against source records. |

### 5. Validation performed for this release
- All JavaScript source and embedded scripts passed Node syntax checks (40 scripts).
- 24 selected page smoke checks passed using real Chromium with a mock Supabase client and inlined local files. Includes UI checkout RPC payload and Store Studio save interactions. The mock does not enforce PostgreSQL/RLS or simulate all state transitions. Results are in `tests/V6-smoke-results.txt`. Re-run `python tests/browser/v6_offline_smoke.py` with Playwright, BeautifulSoup and Chromium installed.
- The regular localhost browser runner was blocked by the execution environment. Live PostgreSQL/Supabase execution and production deployment were not available. Existing screenshots showed RPC HTTP 400s without full response bodies; inventory ambiguity was identified directly, audit/checkout handling was improved, but the precise live audit/checkout error could recur. If an error persists, open DevTools → Network → failing RPC → Response and send the JSON `code`, `message`, `details`, and `hint` (redact tokens/customer data).
- Remaining limitations: no fully flexible pixel-level page builder; no actual verified reviews system; no stored-card tokenization; refunds and account deletion require manual review; no full double-entry accounting; no official GST upload JSON; no complete financial editing of placed orders; staff module delegation remains inventory/support. Map and payment flows depend on live external services. Partial-delivery financial reconciliation requires further work. Do not advertise these as completed features.
- If Chrome labels the website Dangerous, do not bypass the warning. Verify the repository, HTTPS hosting, and check Google Search Console Security Issues before using real customer information.

### 6. Rollback
Use your original GitHub ZIP or revert the deployment commit if needed. Reverting frontend code does not reverse database changes. V6 changes are primarily additive; seek a reviewed migration rather than deleting tables. If the database migration fails, the transaction should roll back; inspect the actual error first.
