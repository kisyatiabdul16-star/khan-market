# Khan Market Procurement & Supplier Network
## Architecture proposal — v0.1 — 2026-12-13

**Status:** Design proposal only. No production schema or business workflow is changed by this document.

## 1. Product intent

Khan Market is a business operating ecosystem, not merely a marketplace. A retailer must be able to manage purchasing from existing offline suppliers, WhatsApp suppliers, Khan-listed suppliers, and larger distributors without being forced to publish a public storefront.

The core product promise is: **buy better, receive accurately, keep stock truthful, and know what the business owes.**

Small-business defaults must be simple. Multi-branch businesses, wholesalers, manufacturers, importers and enterprise buyers can enable approval chains, contracts, budgets, multi-currency and advanced reporting.

This is a Khan-native workflow. It is informed by market research but is not a clone of Alibaba, Amazon Business or a conventional ERP.

## 2. Evidence and product implications

The FinScope Tanzania MSME 2026 survey brief reports:
- 77% use mobile money, while only 12% receive digital customer payments.
- 88% use a phone for business; WhatsApp is the most common online channel among businesses that sell or advertise online.
- Only 1.5% sell through e-commerce platforms.
- 61% report needing a business loan.

Sources:
- https://www.fsdt.or.tz/wp-content/uploads/2026/12/FinScope-Tanzania-MSME-2026_Summary.pdf

UNCTAD's work on MSME integration into regional value and supply chains emphasizes digital integration beyond online storefronts:
- https://unctad.org/system/files/official-document/aldc2025d2_en.pdf

Tanzania's 2025 Comprehensive Enterprise Survey identifies access to finance as a significant obstacle across several sectors:
- https://www.nbs.go.tz/uploads/statistics/documents/en-1792068336-Comprehensive%20Enterprise%20Survey%20Report%202025.pdf

**Implications:** support offline-first and WhatsApp-assisted workflows; supplier relationships need not originate in Khan Market; digitize purchase records and receipts; avoid requiring digital payment for every order; build reliable evidence before introducing supplier finance or credit products.

## 3. Domain boundaries

Keep these concepts separate:

1. **Supplier relationship:** a buyer's private or shared business relationship with another business. A supplier need not be a Khan seller.
2. **Supplier listing:** optional discoverability and catalogue data. A listing does not imply verification or endorsement.
3. **Requisition:** internal request to buy. It is not a supplier commitment.
4. **RFQ:** request sent to one or more suppliers. It is not an order.
5. **Quotation:** supplier's time-bound offer. It is not acceptance or payment.
6. **Purchase order (PO):** buyer's approved commercial commitment, subject to supplier acceptance and agreed terms.
7. **Goods receipt (GRN):** evidence of what physically arrived and passed/failed inspection. It is not proof of payment.
8. **Supplier invoice:** supplier's claim for payment. It is not proof that goods were received correctly.
9. **Accounts payable:** buyer's recorded obligation after matching and approval. It is not a wallet balance or a payment instruction.
10. **Payment:** a separate Payment Engine workflow using verified provider/bank outcomes.

A PO must never directly increase stock. Only an accepted goods receipt, posted through the existing Inventory Engine, can create the corresponding inventory movements.

## 4. Proposed bounded contexts

### A. Supplier Directory & Relationship
- Buyer-private supplier contacts and notes.
- Optional supplier-owned public business profile and catalogue.
- Business identity evidence, registration/tax documents where appropriate, operating locations, categories and service regions.
- Verification states: unverified, submitted, under_review, verified, rejected, expired, suspended.
- Verification badge only when evidence, reviewer, scope and expiry are recorded.
- Never expose private buyer notes or documents to other buyers.
- No public blacklist, opaque reputation score or unreviewable accusations.

### B. Procurement Workspace
- Requisitions, budgets, approval thresholds and branch-level requests.
- Suggested replenishment from Inventory Engine low-stock and sales history.
- RFQ invitations and structured quote responses.
- Quote comparison by normalized unit cost and landed cost.
- PO creation, supplier acceptance, amendments and cancellation.

### C. Receiving & Quality
- Partial receipts against PO lines.
- Accepted, rejected, damaged, short and excess quantities.
- Batch, expiry and serial tracking only for product categories that require them.
- Photo/document evidence stored privately with signed, short-lived access.
- Dispute workflow with immutable evidence and actor history.

### D. Supplier Invoices & Payables
- Invoice capture and duplicate detection.
- Three-way match: approved PO ↔ accepted goods receipts ↔ supplier invoice.
- Variance tolerances configurable by buyer policy and currency precision.
- Exceptions require explicit authorized approval.
- Payable records are not payment instructions; Payment Engine handles execution.

### E. Supplier Analytics
- Quote response time, on-time delivery, fill rate, accepted quality rate and price history.
- Metrics must show sample size, time window and calculation definition.
- Do not compare suppliers across incomparable units, locations, delivery terms or product grades.
- Buyers see their own relationship data; suppliers see only their own relevant performance and disputes.

## 5. Core state machines

### Requisition
`draft → submitted → approved → sourcing → converted_to_po`
Alternative terminal paths: `rejected`, `cancelled`.

### RFQ
`draft → issued → responses_open → closed → evaluated → awarded`
Alternative terminal paths: `cancelled`, `expired`.

### Quotation
`draft → submitted → revised`
Terminal/decision states: `accepted`, `rejected`, `withdrawn`, `expired`.
Every revision is retained; do not overwrite a quote used in an award decision.

### Purchase Order
`draft → pending_approval → approved → sent → supplier_accepted → partially_fulfilled → fulfilled`
Alternative paths: `rejected`, `cancelled`, `closed_with_variance`.
Material amendments after supplier acceptance require a new PO revision and renewed supplier acceptance.

### Goods Receipt
`draft → submitted → inspected → posted`
Alternative paths: `rejected`, `voided_before_posting`.
A posted receipt is immutable; corrections use a return/reversal workflow with a new event.

### Supplier Invoice
`captured → matching → matched`
Exception path: `variance_review → approved_with_variance` or `disputed`.
Then `payable_open → partially_paid → paid` is reconciled from the finance/payment domain, not inferred from invoice approval.

## 6. Core data model proposal

Do not create tables until the current schema, migration history, naming conventions, role catalogue and inventory RPC contracts have been re-read.

Candidate entities (all tenant-scoped unless explicitly global):
- `business_suppliers`: buyer_id, supplier_business_id nullable, display_name, relationship_status, private_notes_ref, created_by.
- `supplier_locations`: supplier_id, country_code, address, service_regions.
- `supplier_verification_cases`: supplier_id, evidence references, status, reviewer, timestamps, expiry.
- `supplier_catalog_items`: supplier_id, product identity, SKU, pack/unit, MOQ, lead time, availability and listing status.
- `purchase_requisitions` and `purchase_requisition_lines`.
- `request_for_quotations`, `rfq_suppliers`, `supplier_quotations`, `supplier_quote_lines`, `supplier_quote_revisions`.
- `purchase_orders`, `purchase_order_lines`, `purchase_order_revisions`, `purchase_order_events`.
- `goods_receipts`, `goods_receipt_lines`, `goods_receipt_events`.
- `supplier_invoices`, `supplier_invoice_lines`, `invoice_match_results`.
- `supplier_payables`, `supplier_payment_allocations` (references to Finance/Payment domain only).
- `procurement_approval_policies`, `procurement_approvals`, `procurement_audit_events`.

Use UUIDs for new entities; use explicit currency codes and integer minor units or a carefully specified NUMERIC precision strategy. Store unit-of-measure identifiers and conversion factors as versioned evidence; never compare a carton price directly with a single-unit price without normalization.

Every write command needs an idempotency key scoped to tenant + command type. State changes must be append-only events or preserve an immutable revision history. Use database constraints for quantity bounds, uniqueness, valid state transitions where practical, and balanced references.

## 7. Inventory integration contract

Receiving must integrate with the existing inventory engine, not write to `inventory_balances` directly.

Proposed command:
`post_goods_receipt(receipt_id, location_id, idempotency_key)`

Preconditions:
- Caller has receiving permission for the buyer store and location.
- PO is approved and supplier accepted, unless a documented exception workflow permits otherwise.
- Receipt is inspected and line quantities are valid.
- Accepted quantities do not exceed outstanding quantities unless over-delivery approval exists.
- Each line resolves to the correct Khan product identity or an explicitly approved new product mapping.

Effects:
- Persist immutable posted receipt.
- Call the authoritative inventory movement command for accepted quantities.
- Record rejected/damaged/short quantities separately; do not add them to available stock.
- Link each inventory movement to receipt + receipt line + actor.
- Repeated command with same idempotency key returns the original result without duplicate stock.

This contract must be reconciled with the actual existing inventory RPC signatures before implementation.

## 8. Permission model

Proposed permission keys, to be reconciled with the existing permission catalogue:
- `supplier.view`, `supplier.manage`, `supplier.verify`
- `procurement.request`, `procurement.view`, `procurement.approve`, `procurement.manage`
- `rfq.issue`, `quote.submit`, `quote.evaluate`
- `purchase_order.create`, `purchase_order.approve`, `purchase_order.accept`
- `goods_receipt.view`, `goods_receipt.receive`, `goods_receipt.inspect`, `goods_receipt.post`
- `supplier_invoice.capture`, `supplier_invoice.match`, `supplier_invoice.approve`
- `supplier_payable.view`, `supplier_payable.manage`
- `procurement.audit.view`

Role guidance:
- Owner: all buyer-tenant permissions, subject to maker-checker rules for high-risk actions.
- Procurement officer: supplier relationships, RFQ, quote evaluation and PO drafting.
- Branch manager: branch requisitions and approvals within assigned limits.
- Receiver/warehouse staff: receive and inspect goods, but cannot approve supplier invoice or payment.
- Accountant: invoice matching, payable review and reconciliation; cannot silently alter receipt evidence.
- Auditor: read-only audit and reports.
- Supplier user: access only own supplier profile, own catalogue, invited RFQs, own quotations and own POs.
- No cross-tenant access by default.

High-value PO approval and supplier bank-detail changes require separation of duties and step-up confirmation. A user must not approve their own request above the configured threshold.

## 9. Small-business experience vs enterprise controls

### Default small-business flow
1. Tap **Nunua bidhaa**.
2. Choose existing supplier or add one (including phone/WhatsApp contact).
3. Add items, quantity and expected price.
4. Send a simple order/quote request.
5. Mark what arrived; record shortages/damage.
6. Inventory updates only after receipt is posted.
7. Record supplier invoice and due date.
8. See what is owed and when.

Advanced controls remain hidden until enabled: RFQ comparison, multi-branch budgets, approval matrix, contracts, landed cost, import documents and spend analytics.

### Enterprise mode
- Multi-branch requisitions and consolidation.
- Spend categories, budgets, approval thresholds and maker-checker.
- Contract pricing, tiered supplier pricing and negotiated terms.
- Multi-currency quotes and landed cost.
- Batch/serial/expiry inspection.
- Three-way invoice matching and variance tolerances.
- Supplier performance analytics with transparent metrics.

## 10. Offline, WhatsApp and low-bandwidth design

- A WhatsApp conversation may initiate an RFQ/PO draft, but the canonical record must be stored server-side.
- Require explicit confirmation before sending a supplier commitment.
- Store outbound message delivery state separately from PO state.
- Use an outbox pattern for retryable notifications; never resend a purchase commitment just because a WhatsApp delivery receipt is missing.
- Support draft capture offline where safe, then validate tenant permissions, current stock/location and approval policy on sync.
- Avoid assuming a WhatsApp phone number proves legal identity or supplier verification.
- Provide printable/downloadable PO and GRN references for businesses that still operate with paper.

## 11. Risk, privacy and compliance

- Supplier identity documents and private notes are private storage, least-privilege, short-lived signed URLs.
- Validate file type, size, content and malware scanning before accepting evidence.
- Do not expose buyer's private supplier notes, negotiated pricing or spend analytics to other buyers.
- Never infer lending eligibility or creditworthiness from hidden behavioral profiles.
- Do not initiate lending, factoring, custody or stored-value activity in this domain.
- Supplier payment execution must use the separately reviewed Payment Engine and appropriately licensed partners.
- Country-specific tax, invoicing, import/export and data retention rules require country configuration and legal review before launch.

## 12. Delivery roadmap

### Phase 0 — discovery and contracts
- Map current store, membership, permission, inventory and finance schemas.
- Confirm supplier identity semantics (supplier may also be a Khan seller, but relationship is separate).
- Validate user workflows with Tanzanian kiosks, retailers, wholesalers and manufacturers.
- Define unit normalization and landed-cost methodology.
- Threat model tenant isolation, supplier document access, approvals and webhook/message retries.

### Phase 1 — private supplier book + basic purchasing
- Buyer-private supplier contacts.
- Requisition and simple PO.
- Manual/WhatsApp-assisted supplier communication.
- Partial goods receipt with inventory-engine integration.
- Due-date and invoice capture without automated payment.

### Phase 2 — RFQ, quotations and approvals
- Multi-supplier RFQ.
- Comparable normalized quotes.
- Approval policies and PO revisions.
- Supplier portal access to invited RFQs and own POs.

### Phase 3 — invoice matching and analytics
- Three-way match, variance queue, payable tracking.
- Supplier lead-time, fill-rate, quality and price-history metrics.

### Phase 4 — regional B2B trade
- Multi-currency, country-specific tax and trade document adapters.
- Import/export workflows, logistics partner integrations and localized compliance.

## 13. Required test evidence before launch

- Tenant isolation: buyer A cannot enumerate buyer B's suppliers, quotes, POs, invoices or private notes.
- Supplier isolation: supplier A cannot see another supplier's RFQ or PO.
- Role matrix: owner, procurement officer, branch manager, receiver, accountant and auditor.
- Maker-checker: self-approval denied where policy requires independent approval.
- Quote comparison: pack-size/unit conversion, freight, taxes, FX and rounding.
- PO concurrency: simultaneous edits/acceptance cannot create conflicting revisions.
- Receiving: partial, damaged, short, excess and duplicate receipt scenarios.
- Inventory: one accepted receipt creates exactly one set of inventory movements; rejected goods do not increase available stock.
- Invoice matching: duplicate invoice, price variance, quantity variance and disputed invoice.
- Notification retries: no duplicate PO commitment.
- Audit: no mutation/deletion of posted receipt and approval evidence.
- Low-bandwidth/mobile usability and accessibility.

## 14. Explicit non-goals for initial release

- No lending, factoring or automated credit decisioning.
- No custody of supplier or buyer funds.
- No public supplier blacklist or opaque trust score.
- No automatic payment triggered by PO acceptance or invoice approval.
- No direct writes to inventory balance tables.
- No promise of customs/tax compliance across countries until each jurisdiction is reviewed.
- No live supplier marketplace launch before identity, dispute, privacy and moderation controls exist.

## 15. Decision gate

Before any migration:
1. Review current Supabase schema and migration conventions.
2. Confirm exact inventory movement RPC and idempotency contracts.
3. Reconcile proposed permission keys with the private permission catalogue.
4. Approve data retention, private storage and supplier verification policy.
5. Produce migration plan and rollback plan.
6. Implement one thin vertical slice and test it with rollback-only fixtures.

**Recommended first vertical slice:** buyer-private supplier → requisition → approved PO → partial goods receipt → authoritative inventory movement → supplier payable reminder. This proves real business value without requiring a public supplier marketplace or payment custody.


---

## 16. Live Inventory Engine integration contract (verified 2026-12-13)

This section records the live database contract verified after the original proposal. It is not a migration.

### Existing receipt behavior that must be reused conceptually

The current inventory transfer receiving command is:

`public.seller_receive_inventory_transfer(uuid, uuid, jsonb, text, text)`

It is a `SECURITY DEFINER` PL/pgSQL command with an empty search path, authenticates through `auth.uid()`, locks the transfer header, checks `private.store_has_permission(store_id, 'transfer.receive')`, serializes idempotency by store/request key, canonicalizes the request payload and rejects reuse of a key with a different payload.

Its inventory semantics are important:
- Good + damaged physical units increase `inventory_balances.on_hand_units`.
- Damaged units also increase `blocked_units`, so they do not become available.
- The ledger writes a physical inbound movement and a separate `damage` movement for the blocked delta.
- Lost units are audit-only at receipt because they were already deducted at dispatch.
- Balance updates trigger the existing inventory alert queue.
- The ledger is append-only; movement rows cannot be updated or deleted.

**Do not call this transfer RPC for supplier goods.** Its foreign keys and state machine are tied to `inventory_transfers`, dispatches and dispatch items. Supplier goods must have their own purchase-receipt source records and reference those records from inventory movements.

### Live database constraints to preserve

- `inventory_balances` is tenant-scoped by `(store_id, location_id, product_id)`; store/location and store/product composite foreign keys are enforced.
- `on_hand_units`, `reserved_units`, and `blocked_units` cannot be negative.
- `reserved_units + blocked_units <= on_hand_units`.
- `inventory_movements` has before/after snapshots, delta checks, store-scoped unique `request_id`, and append-only protection.
- Allowed movement types currently include `receipt`, `damage`, `loss`, `adjustment`, and transfer types.
- `inventory_balances` changes enqueue stock alert recalculation.

### Supplier receipt posting contract

A supplier receipt command should accept a purchase order, destination location, idempotency key and a bounded JSON array of PO-line quantities:
- `accepted_good_quantity`
- `accepted_damaged_quantity`
- `rejected_quantity` (physically not accepted; no stock increase)
- explicit damage/rejection reasons where applicable.

Do not use `lost_quantity` as a synonym for rejected goods: loss is a transit/accountability concept, while rejection is a supplier-quality/acceptance outcome.

At posting time:
1. Authenticate the caller; resolve store from the locked PO, never trust a caller-supplied store ID.
2. Check a dedicated `goods_receipt.post` permission and active destination location.
3. Lock PO header, eligible PO lines, and destination balances in deterministic product order.
4. Reject excess quantities beyond remaining open PO quantity unless an explicit manager-approved over-receipt policy permits them.
5. Record a posted goods-receipt header and immutable receipt lines, including received, accepted-good, accepted-damaged, rejected, reason, actor and timestamp.
6. Increase on-hand by accepted-good + accepted-damaged only. Increase blocked by accepted-damaged. Rejected goods do not increase on-hand.
7. Write a `receipt` movement for the accepted physical quantity and a separate `damage` movement for the blocked delta, each with exact before/after snapshots and a source reference to the supplier goods receipt.
8. Let the existing balance trigger enqueue alert recalculation; do not manually duplicate alert events.
9. Update received quantities and PO receiving state in the same transaction.
10. A failed line rolls back the complete receipt. Posted receipts cannot be edited or deleted; corrections require a linked supplier return/reversal workflow.

### Idempotency contract

- Unique key scope: `(store_id, request_id)`.
- Serialize same-key requests with a transaction advisory lock.
- Canonicalize line JSON sorted by PO-line ID and include PO ID, destination, quantities, reasons and external delivery reference.
- Same key + same payload returns the original receipt ID and `replayed=true`.
- Same key + changed payload raises `IDEMPOTENCY_KEY_REUSED_WITH_DIFFERENT_PAYLOAD`.
- Different request keys cannot cause accepted quantities to exceed the PO line's remaining receivable quantity because the PO and lines are row-locked.

### Permission catalogue reconciliation

Live catalogue currently contains 21 keys; there are no procurement-specific keys yet. Existing role mappings show:
- `inventory_manager`: inventory view/adjust, transfer approve/receive/dispatch, orders and delivery management.
- `warehouse_staff`: inventory view, transfer receive/dispatch, privacy-safe fulfillment and delivery handoff; no order/customer PII view.
- `auditor`: inventory view and audit view only.

Candidate new permissions must be inserted into `private.store_permission_catalog` and `private.store_role_permissions` only after role semantics are approved. Proposed separation:
- `procurement.view`
- `procurement.manage`
- `procurement.approve`
- `goods_receipt.view`
- `goods_receipt.receive`
- `goods_receipt.post`

Initial role recommendation:
- Owner: full access; high-value approval remains maker-checker.
- Inventory manager: manage/approve PO and post receipts.
- Warehouse staff: view relevant PO lines and record counts/condition; cannot approve PO or post supplier payable.
- Auditor: read-only.
- Supplier: separate invited supplier identity; never reuse buyer's store-member role.

### Required negative tests before migration release

- Supplier receipt RPC rejects an inventory transfer ID and cannot mutate transfer tables.
- Caller cannot post receipt into another store's PO or location.
- Warehouse receiver cannot approve PO or record supplier payment.
- Same idempotency key with changed destination/line quantity/reason is rejected.
- Concurrent receipts cannot over-receive a PO line.
- Rejected/damaged quantities follow the accepted-stock policy exactly.
- Insufficient or invalid balance state rolls back header, lines, PO totals, movements and alerts.
- Reversal creates compensating movements and preserves original posted receipt.


---

## 17. Live configurable PO maker-checker policy (implemented 2026-12-14)

The live Procurement slice now supports a per-store approval-separation setting:

- The default is **off** when no settings row exists, preserving a simple single-operator workflow.
- When enabled, the database records the authenticated submitter on the purchase order and rejects approval by that same user.
- A different user must hold the existing `procurement.approve` permission to approve the submitted order.
- Only the store owner can change the setting; the dashboard exposes the control to the owner only.
- The setting is stored in the private `private.procurement_settings` table. It is not directly exposed through the Data API.
- Historical submitted/approved PO rows are backfilled from `created_by` where submitter identity was not previously recorded.
- Approval identity and timestamps remain on the PO row (`submitted_by`, `submitted_at`, `approved_by`, `approved_at`).

The rollback verification covers both modes: single-user self-approval succeeds when the setting is off; self-approval is denied when it is on; a different authorized approver succeeds; and a non-owner cannot change the policy. The verification runs inside a transaction that is rolled back, leaving no supplier, PO or policy test records.
