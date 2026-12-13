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
