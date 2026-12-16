# Customer and Admin Dashboard Development Map — 2026-12-16

## Scope and preservation rule

This map covers `customer-dashboard.html` and `admin-dashboard.html`. Existing features, language support (Swahili, English, French, Arabic), authentication, server-side authorization, RLS-backed reads, commission configuration, payment-provider status visibility, order search/filtering, and logout must remain intact. Do not expose payment credentials, provider secrets, settlement internals, or other customers' records.

This is a capability map, not a claim that every benchmark feature is already implemented. Backend-dependent capabilities must be connected to verified RPCs/tables and tested under real customer/admin sessions before being exposed.

## Benchmark principles

- Amazon customer accounts: order access, edit/cancel where eligible, package tracking, returns/replacements, invoices, refund/return status, account/security and payment management.
- Shopify customer accounts: order history/status, profile and address management, self-service returns, reorder, saved products, loyalty and B2B capabilities where enabled.
- Amazon Seller Central: dedicated workspaces for business, products, supply chain, orders, finance and marketing; actionable alerts, sales and account-health insights.
- Shopify admin: centralized orders, inventory and fulfillment, returns/refunds, automation, analytics and reporting.

## Current repository baseline

### Customer Dashboard — already present

- Supabase email/password sign-in and sign-out.
- Account-scoped order query filtered by authenticated customer ID.
- Latest 50 orders, status summary counts, search and status filters.
- Order cards showing order number, status, date, total and available product snapshot lines.
- Language selector with Swahili, English, French and Arabic/RTL.
- Safe text rendering via DOM text nodes/textContent; internal payment settlement data is not rendered.

### Customer Dashboard — capability gaps to close

1. Order detail view: item quantities/prices, delivery destination, shipping method, payment state safe for customer display, and a clear event timeline.
2. Shipment tracking: carrier/partner, tracking reference, delivery estimate and delivery proof visibility, sourced only from authorized delivery reads.
3. Eligible self-service actions: cancellation before fulfillment, return/replacement request, refund status, invoice/receipt download, reorder.
4. Customer profile: safe self-read/update for name, phone and delivery addresses; validate ownership and consent.
5. Saved products/wishlist and recently viewed items, using durable server storage for signed-in users and safe local fallback only if appropriate.
6. Customer support: order-linked help request, issue categories, conversation/status history.
7. Better large-history navigation: server-side pagination and accurate total counts instead of implying the latest 50 are the full order history.
8. Accessible empty/loading/error states and clear session-expiry handling.

Do not add a frontend action until the matching server-side authorization, state transition and audit trail exist.

### Admin Dashboard — already present

- Supabase sign-in and server-side admin allow-list verification through `admin_get_commission_config`.
- Unauthorized users are denied before platform data is displayed.
- Overview metrics: exact visible order count, pending-order count, commission currency count and payment-provider count.
- Read-only commission configuration and payment-provider configuration status.
- Latest 30 platform orders with search and status filtering.
- Language selector with Swahili, English, French and Arabic/RTL.
- Provider secrets and direct payment-table data are not exposed in the browser.

### Admin Dashboard — capability gaps to close

1. Platform overview: verified counts for customers, sellers/stores, catalog, order pipeline, delivery backlog, inventory exceptions and platform health.
2. Workspaces/navigation: Overview, Orders, Sellers & Stores, Customers, Catalog, Inventory & Supply Chain, Delivery, Finance, Payments, Commission, Risk & Compliance, Support, Reports, Settings and Audit.
3. Orders operations: server-side pagination, order detail, fulfillment/delivery status, exception handling and role-gated actions with audit logs.
4. Seller/store operations: onboarding review, status, verification, suspension/reinstatement, ownership and staff permissions.
5. Customer operations: profile lookup, order history and support cases with least-privilege masking of personal information.
6. Catalog moderation: publication state, reported listings and category/attribute quality controls.
7. Inventory and supply chain: location balances, transfers, reservations, damaged/lost exceptions and reconciliation alerts.
8. Delivery operations: partner status, handoff queues, proof-of-delivery and failed-delivery exceptions.
9. Finance: payment attempts, verified settlement status, refunds, commissions, seller wallet/ledger reconciliation and payout controls. Never treat an unverified callback as settlement.
10. Reports: date/currency filters, exportable operational reports and transparent metric definitions.
11. Risk/security: admin activity audit, privileged role review, failed access signals and safe configuration health.
12. Reliability: global refresh/error states, stale-data timestamps, server-side pagination and resilient loading.

## Development sequence

### Stage A — completed in this change

- Improve customer and admin order card hierarchy and status visibility.
- Improve mobile layouts, empty states and keyboard focus visibility.
- Preserve all existing controls, data queries, language behavior and access checks.
- Parse-check every inline JavaScript block before committing.

### Stage B — next

- Build a verified schema/RPC map for customer profile, order detail, delivery, returns, support, sellers, catalog, inventory and audit.
- Design workspace navigation without adding fake or disconnected controls.
- Implement server-side pagination and detail views using existing authorized data first.
- Add customer order lifecycle detail using verified order and delivery event sources.

### Stage C — operational modules

- Add admin workspaces one at a time, each backed by least-privilege RPCs, audit logging, role tests and rollback-safe migrations.
- Keep payment verification/settlement isolated from browser controls and untrusted callbacks.
- Add exports, analytics and exception queues only after their data definitions are reconciled.

## Verification and release gates

- Static JavaScript syntax check: passed for both dashboards after the UI update.
- GitHub main branch read-back: passed; both files contain the new order-card/status/focus styles.
- Browser visual/interaction test: not performed in this change.
- Authenticated customer/admin role acceptance: still required.
- Backend-dependent capability tests: required before each new operational feature is declared complete.

## Benchmark sources

- Amazon customer support and order/account capabilities: https://digprjsurvey.amazon.com/csad/help/node/GSD587LKW72HKU2V
- Shopify customer accounts: https://help.shopify.com/en/manual/customers/customer-accounts/
- Shopify admin operations and analytics: https://www.shopify.com/manage
- Amazon Seller Central workspaces and operational tools: https://sellercentral.amazon.com/help/hub/reference/external/GKFZAFM8RP4AMMSY

