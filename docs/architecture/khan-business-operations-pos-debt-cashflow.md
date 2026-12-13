# Khan Market Business Operations: POS, Customer Accounts, Debt & Cashflow

## Architecture proposal — v0.1 — 2026-12-13

**Status:** Design proposal. This document adds no database objects, production data, payment integrations or UI.

## 1. Product decision

Khan Market must create value for a merchant who never publishes a marketplace product. A shop should be able to record a walk-in sale, sell on credit, receive a partial repayment, track expenses, reconcile cash/mobile-money takings and understand what cash is expected next.

The Seller Dashboard therefore becomes a **Business Operations Workspace**. Marketplace orders are one sales channel, not the canonical definition of all business activity.

Small-business mode must be usable in a few taps. Advanced mode supports branches, staff, cash drawers, approval limits, multi-currency and accounting controls.

## 2. Live-schema findings

The current database already has:
- `orders` and `order_items` for marketplace orders, with customer/order snapshots and store association.
- `payments`, `payment_attempts`, `wallet_transactions` and `withdrawal_requests` for the existing platform payment/wallet domain.
- `chart_of_accounts`, `journal_entries` and `journal_lines` as an accounting foundation.
- `post_journal_entry(uuid)` and a journal validation trigger requiring at least two lines and balanced debits/credits.
- `stores`, `store_members`, the private role/permission catalogue, inventory balances and immutable inventory movements.

The inspected schema does **not** currently contain dedicated POS sales, customer debt/receivable, customer repayment, expense, cash-drawer session or daily cash reconciliation tables/functions. The existing `orders` table represents the marketplace workflow and should not be overloaded as a generic POS table.

The journal foundation is not yet a complete operational accounting product: current inspection found no store-scoped business ledger interface or tested automatic postings for POS, debt and expenses. Do not infer that a balanced journal alone provides tax, cash reconciliation or accounting compliance.

## 3. Domain boundaries

Keep these records separate:

1. **Customer identity:** a store's customer record and consented contact details. A phone number is not proof of identity.
2. **Sale:** a commercial transaction with immutable line snapshots, channel, price, discounts, tax treatment and currency.
3. **Tender:** how the sale is settled (cash, mobile money, bank, card, credit or split tender). A tender record is not automatically a verified payment.
4. **Payment evidence:** provider-confirmed payment outcome or an explicitly recorded cash/manual receipt with actor, drawer and reconciliation state.
5. **Receivable/debt:** the amount a customer owes after an authorized credit sale. It is not wallet balance or revenue a second time.
6. **Repayment:** a later allocation against one or more receivables, with unapplied amount handled explicitly.
7. **Expense:** a business cost with category, evidence, approval and payment status. A draft expense is not cash paid.
8. **Cash session:** opening float, cash in/out, expected close and counted close by branch/drawer/shift.
9. **Cashflow projection:** a forecast built from dated expected inflows/outflows, clearly separated from actual bank/cash balances.
10. **Accounting journal:** a derived, balanced record posted once after the source event is eligible; it is not the source of truth for sale or inventory quantity.

## 4. Sales channel model

A single sale engine should support:
- `pos`: walk-in / counter sale.
- `marketplace`: Khan Market customer checkout.
- `whatsapp`: merchant-assisted sale originating in WhatsApp.
- `social`: Instagram/Facebook or other social channel.
- `invoice`: manually issued business invoice.
- `imported`: controlled import from another POS/system.

Each channel retains source references. A marketplace order must not be imported again as a POS sale. Use a unique source identity and idempotency key to prevent double counting.

### Sale lifecycle

`draft → completed → partially_refunded → refunded`

Alternative: `voided_before_completion`.

After completion, line, quantity, price and customer snapshots are immutable. Corrections use void/reversal/refund events; do not rewrite completed history.

## 5. Customer credit and repayment

### Credit sale
- Credit must be explicitly selected; never silently turn an unpaid sale into debt.
- Enforce customer/store credit policy: per-sale limit, outstanding limit, due date and staff approval threshold.
- The sale's paid amount and outstanding receivable are computed from tender allocations.
- A customer may pay part now and the balance later.
- The system must show the customer a receipt/statement with the sale reference, due date, amount paid, remaining amount and repayment history.

### Repayment
- A repayment is a separate immutable receipt.
- It can be allocated across several open invoices, but allocations cannot exceed the receipt amount or each invoice's outstanding amount.
- Unallocated excess is held as customer credit/unapplied cash only under an explicit policy; never silently reduce a different debt.
- Reversals require a linked reversal event and reason.
- Reminders are private to the merchant/customer relationship; no public debt list, public shaming, or contact scraping.

### Credit risk guardrails
- No hidden credit score or automatic lending eligibility.
- Merchant-configured limits only, explainable to staff and customer.
- Record who authorized credit and why.
- Require manager approval for overrides and high exposure.
- Support disputes, write-off approval and evidence; a write-off does not erase history.

## 6. Expenses and cash management

Expense lifecycle:
`draft → submitted → approved → paid`
Alternative paths: `rejected`, `cancelled`, `partially_paid`.

- Expense categories are configurable and map to accounting accounts only through a reviewed mapping.
- Store supplier/payee, amount, currency, date, branch, payment method, evidence reference and submitter.
- Approval thresholds and maker-checker are configurable.
- Record payment separately from approval.
- Do not let an expense entry silently reduce a wallet or bank balance.

Cash session:
- Open with counted float and named cashier.
- Record cash sale receipts, customer repayments, refunds, cash expenses and authorized cash movements.
- Close with counted amount and variance reason.
- Preserve expected vs counted cash, actor, timestamp and supervisor review.
- Never treat mobile money or bank transactions as physical drawer cash.
- Reconciliation exceptions remain visible; do not auto-adjust the ledger to force zero variance.

## 7. Inventory contract

POS completion must use the existing inventory reservation/fulfillment contract. It must not write `inventory_balances` or `products.stock` directly.

- Stock availability is checked at the selected location.
- A sale reserves or consumes stock through the authoritative inventory engine.
- Failed/voided sales release reservations idempotently.
- Returns use an inspection decision: sellable returns may enter stock through an approved return movement; damaged returns are blocked; rejected returns do not increase available stock.
- Offline sales sync must revalidate stock and price policy before completion; never promise stock based on stale offline cache.

## 8. Payment evidence and split tender

Support cash, mobile money, bank, card, credit and split tender without conflating their evidence:
- Provider-backed mobile/bank/card payment is settled only from a verified provider/bank event.
- Manual cash is attributed to cashier and cash session and becomes reconciled only after close/review policy.
- A screenshot or typed transaction ID is supporting evidence, not authoritative provider verification.
- Split tender allocations must sum to sale total or leave an explicit outstanding receivable.
- Marketplace payments remain in the existing Payment Engine; the POS engine references verified payment IDs rather than creating a second payment truth.

## 9. Accounting integration

Use the existing chart of accounts and journal engine only after defining store ownership, account scope, currencies, source references, idempotency and reversal semantics.

Candidate postings (illustrative; final mappings are configurable and reviewed):
- Cash sale: debit cash/clearing; credit sales and applicable tax payable.
- Credit sale: debit customer receivable; credit sales and applicable tax payable.
- Repayment: debit cash/clearing; credit customer receivable.
- Expense paid: debit expense/asset; credit cash/bank/payable.
- Refund: reverse relevant revenue/tax/receivable or tender balance according to the original sale.

Every source event posts at most once. Journals are balanced, source-linked, and immutable after posting. Corrections use reversal journals. Never post revenue twice when marketplace payment settlement already created the relevant accounting event. Tax rules must be country- and date-effective; no generic Tanzania tax rate should be hardcoded.

## 10. Offline and WhatsApp operation

- Allow offline draft capture for low-risk sales; use device-generated UUIDs and a durable local outbox.
- Server sync is idempotent and returns canonical sale/receipt IDs.
- Sync conflicts are explicit: stale price, unavailable stock, changed customer credit limit, duplicate source reference.
- Do not auto-complete a sale if server validation fails.
- WhatsApp may deliver a quote, invoice or receipt link; delivery/read state is separate from the sale/debt state.
- Never treat a WhatsApp send success as proof the customer accepted an order or paid.

## 11. Permission model proposal

Reconcile with the existing `private.store_permission_catalog` and `private.store_role_permissions`; do not introduce a parallel ACL.

Candidate keys:
- `sales.view`, `sales.create`, `sales.complete`, `sales.void`, `sales.refund`
- `customer.view`, `customer.manage`
- `receivable.view`, `receivable.manage`, `repayment.record`, `credit.override`
- `expense.view`, `expense.submit`, `expense.approve`, `expense.pay`
- `cash_session.open`, `cash_session.close`, `cash_session.reconcile`
- `accounting.view`, `accounting.post`, `accounting.reverse`

Role guidance:
- Owner: all permissions, subject to maker-checker.
- Cashier: create/complete sales and record cash tender in assigned drawer; no credit override, refund or expense approval by default.
- Sales supervisor: sales view/void/refund under limits and approve credit exceptions.
- Store manager: customer, receivable, expense approval and cash reconciliation within assigned branch.
- Accountant: expense/payable review and accounting posting/reconciliation; no inventory adjustment by default.
- Auditor: read-only access with sensitive customer fields minimized.
- Warehouse staff: inventory and fulfillment only; no customer debt, payment or sales PII by default.

## 12. Candidate data model

Tenant-scoped UUID entities:
- `store_customers`, `customer_contact_consents`
- `business_sales`, `business_sale_lines`, `business_sale_events`
- `sale_tenders`, `sale_payment_evidence`
- `customer_receivables`, `customer_repayments`, `repayment_allocations`, `credit_policies`
- `business_expenses`, `expense_approvals`, `expense_payments`
- `cash_drawers`, `cash_sessions`, `cash_session_events`, `cash_reconciliations`
- `business_operation_idempotency` or per-command event keys.
- Source-linked journal mappings and posting outbox, only after finance scope is approved.

All sensitive tables require RLS, no broad public access, composite tenant foreign keys, private storage for evidence and permission-checked RPCs. Do not store card data or mobile-money credentials.

## 13. Delivery sequence

1. **Contract and identity:** store-scoped customers, source/channel identity and idempotency.
2. **POS vertical slice:** cash sale → inventory reservation/consumption → receipt → cash session event.
3. **Split tender:** verified provider payment references plus cash and explicit outstanding amount.
4. **Customer debt:** credit policy → receivable → partial repayment → allocation → reminder.
5. **Expenses:** submit → approve → pay → cash/bank reconciliation.
6. **Accounting:** source-linked journal posting, reversals and reports.
7. **Offline:** local outbox, conflict resolution and reconnect validation.
8. **Enterprise:** branches, budgets, role delegation, consolidated analytics and configurable controls.

## 14. Required evidence before release

- Tenant isolation across stores and customer identities.
- Role tests for cashier, manager, accountant, warehouse staff and auditor.
- Duplicate offline sync and duplicate marketplace source rejection.
- Split tender rounding and currency validation.
- Credit limit, partial repayment, overpayment and repayment reversal tests.
- Cash session expected/count variance and cross-shift controls.
- Expense approval separation and payment evidence.
- Inventory concurrency, cancellation and return tests.
- Journal idempotency, balance, source-link and reversal tests.
- Mobile low-bandwidth usability and accessible receipt delivery.

## 15. Non-goals for first release

- No lending, BNPL, credit bureau scoring or automated loan eligibility.
- No payment custody or provider settlement outside the separately governed Payment Engine.
- No direct inventory balance writes.
- No silent cash adjustment to hide drawer variance.
- No tax compliance claims before jurisdiction-specific legal/accounting review.
- No public customer debt register or public disclosure of customer contact information.

## 16. Decision gate

Before implementation:
1. Confirm customer identity and privacy semantics.
2. Reconcile POS stock flow with existing Inventory Engine functions.
3. Review chart-of-accounts tenant scope and journal ACLs; current schema is only an accounting foundation.
4. Define cash/manual payment evidence and reconciliation rules.
5. Approve role matrix, maker-checker and idempotency model.
6. Build one rollback-tested vertical slice before enabling production writes.

**Recommended first slice:** store customer → cash POS sale → inventory engine stock consumption → cash drawer event → customer receipt. Then add credit and repayment as a separate slice.


---

## 17. Live inventory contract review — 2026-12-13

This section records a live-schema review performed before POS implementation.

### 17.1 Existing commands are marketplace-specific

The live database currently exposes these relevant inventory commands:

- `seller_reserve_order_inventory(p_order_id, p_request_id)`
- `seller_complete_order_with_inventory_fulfillment(p_order_id, p_request_id)`
- `seller_update_fulfillment_task(p_allocation_id, p_action, p_request_id, p_confirmed_quantity)`

The reservation command reads `public.orders` and `public.order_items`, requires `orders.manage`, and creates rows in `public.order_item_inventory_allocations`. The allocation table has mandatory foreign keys to marketplace `orders` and `order_items`.

The completion command requires an accepted marketplace order and all outstanding allocations to have `ready_for_dispatch` fulfillment tasks. It consumes reserved stock and completes the marketplace order.

**Decision:** these commands are not POS APIs. A POS sale must never create a synthetic marketplace order to reuse them. Marketplace and POS sale lifecycles remain separate.

### 17.2 Shared inventory source of truth

The POS command must consume the same authoritative records:

- `public.inventory_balances` — current on-hand, reserved, blocked and available units.
- `public.inventory_movements` — append-only movement ledger with before/after snapshots and request idempotency.
- Existing inventory alert recalculation triggers/queue.

A POS sale completion command is the only POS write path to those records. Browser code must not write inventory balances, inventory movements or legacy `products.stock`.

### 17.3 Recommended first-slice transaction

For a simple counter sale, use one explicit selling location per open cash session. This avoids ambiguous branch/drawer-to-stock attribution in the first slice; multi-location allocation can follow later.

Within one database transaction, the completion command should:

1. Lock the draft sale and open cash session; verify store, location and cashier assignment.
2. Acquire a deterministic store/request idempotency lock and compare the canonical request payload.
3. Validate every line's product belongs to the same store, is active, and matches the sale currency and permitted price/discount policy.
4. Lock the required `inventory_balances` rows in deterministic `product_id, location_id` order.
5. Check `available_units` and consume only available on-hand units. Never consume reserved or blocked stock.
6. Update balance snapshots and append one source-linked movement per product/location. Prefer a semantically explicit `sale` movement type after reviewing the movement-type constraint and downstream consumers.
7. Record a cash tender and immutable cash-session event linked to the sale, actor and session.
8. Mark the sale completed and assign its stable receipt number.
9. Return the canonical receipt payload. A replay with the same key and payload returns the original result; key reuse with a different payload is rejected.

Any validation or stock failure must roll back every sale, inventory, tender and cash-event write. A draft does not reserve stock in this first slice; stock is revalidated and consumed atomically at completion. This avoids stale draft reservations and expiry/release complexity. If future requirements demand reservation, add explicit expiry, cancellation and release events.

### 17.4 Customer identity and privacy

- Anonymous walk-in sale must be supported; a customer record is optional for cash checkout.
- A store customer is a store-scoped relationship, not a global Khan identity.
- A phone number is contact information, not proof of identity and not a unique cross-store identity.
- Separate service-contact consent from marketing consent; record purpose, actor, timestamp, channel and withdrawal.
- Do not collect a customer's phone number just to print a receipt. Provide a paper/onscreen receipt by default; digital delivery is opt-in.
- Customer PII must be unavailable to warehouse roles and minimized for cashier/auditor reads.
- Define retention, export and deletion/anonymization policy before enabling customer debt history.

### 17.5 Roles and permission catalogue

The live permission catalogue currently contains inventory and marketplace order permissions, but no `sales.*`, `cash_session.*` or POS-specific permissions. Existing store membership roles are not yet a full business-operations role model.

Before implementation, define the smallest role/permission extension without silently granting sales access to warehouse staff or auditors. Candidate permissions include:

- `sales.view`, `sales.create`, `sales.complete`, `sales.void`
- `cash_session.view`, `cash_session.open`, `cash_session.close`, `cash_session.reconcile`
- `customer.view`, `customer.manage`

Owner retains store authority; cashier is restricted to assigned location/session; inventory manager may view stock but should not automatically gain customer PII; warehouse staff remain outside POS sales and customer records; auditor is read-only with minimized personal data. Manager and accountant roles require an explicit role-catalogue migration and permission mapping before they are offered in UI.

### 17.6 Movement and accounting boundaries

- A POS movement references `business_sale` (or the final sale entity) and its stable ID. It must not use `order_fulfillment` as a fake source.
- Review the current movement-type CHECK constraint, triggers, reports and reconciliation jobs before adding a `sale` movement type.
- Cash-session event is evidence of physical cash movement; it is not a mobile-money provider settlement.
- The first slice does not post accounting journals, tax calculations, credit receivables or provider-backed tenders.
- Marketplace payment settlement and revenue recognition must not be duplicated by POS.

### 17.7 Implementation gate

The first implementation is tracked in [Issue #50](https://github.com/kisyatiabdul16-star/khan-market/issues/50). No production schema change is authorised by this design note. Proceed only after migration review, rollback-only integration tests, tenant/role tests, concurrency tests and CI checks. Browser desktop/mobile E2E is a release requirement.
