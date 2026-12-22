# Dispatch COGS and seller accounting — master reconciliation gate

**Scope:** design and isolated model verification only. This document is not a production approval, migration, or accounting-policy adoption.

## Executive status

- Isolated model suites: **94/94 PASS** across the recorded suites (86 previous + 8 delivery-evidence tests).
- Live database schema inspected read-only; no production schema/data changes made.
- No paid Supabase development branch created.
- Seller subledger implementation: **NOT STARTED**.
- Production journal integration: **BLOCKED / NOT AUTHORIZED**.
- Production release: **NO-GO** until the gates below are closed and approved.

The 94 tests are pure in-memory Python model tests. They do not prove SQL correctness, transaction atomicity, row locking, concurrency, RLS, RPC authorization, migration replay, actual journal posting, or deployment behavior.

## Reconciliation checklist

| Area | Evidence / current result | Status | Remaining release evidence |
|---|---|---|---|
| Existing stock issue | Existing seller fulfillment RPC reduces on-hand and reserved stock and writes fulfillment movement | VERIFIED READ-ONLY | Integration test proving downstream dispatch never deducts stock a second time |
| Carrier handoff | Live status RPC records delivery-level handoff event and timestamp; delivery item table has planned quantity only | GAP VERIFIED | Persisted, item-level custody evidence; validate actor, timestamp, accepted quantity and evidence |
| Contractual control transfer | Carrier-acceptance vs customer-receipt policy defined | DESIGN ONLY | Seller-specific signed terms and a deterministic policy snapshot per sale |
| Dispatch COGS model | 6 model tests pass | MODEL PASS | Database-level FIFO allocation and concurrency tests |
| FIFO allocator | 8 model tests pass | MODEL PASS | Persisted cost-layer consumption with locking and immutable allocation records |
| Receipt cost valuation | PO line has unit_price/line_total; receipt line lacks immutable cost/FX/landed-cost snapshot | LIVE GAP | Persist receipt cost layers, landed-cost allocation, currency/FX source and rounding policy |
| Dispatch quantity/value reconciliation | 9 model tests pass | MODEL PASS | Live reconciliation against movements, delivery item slices and journal references |
| Returns and quality | 12 model tests pass | MODEL PASS | Persisted return inspection, quarantine, reclassification and exact FIFO reversal |
| Seller account mapping | 10 model tests pass | MODEL PASS | Tenant-scoped schema, RLS, effective-date constraints and server-only posting |
| FIFO-to-seller journal contract | 10 model tests pass | MODEL PASS | Seller-owned ledger implementation and balanced journal integration tests |
| Refund/settlement bridge | 12 model tests pass | MODEL PASS | Live settlement source completeness, fees and reserve release reconciliation |
| Refund caps/idempotency | 6 new model tests pass | MODEL PASS | Persisted idempotency keys and cumulative credited amount under concurrent requests |
| Reconciliation batch uniqueness | 6 new model tests pass | MODEL PASS | Unique DB constraints and atomic source-claim/post transaction |
| Delivery quantity evidence | 8 new model tests pass; live proof/status RPCs are delivery-level only | MODEL PASS / LIVE GAP | Item-level carrier accepted and customer good/damaged/missing/refused evidence with quantity conservation |
| Seller/platform ownership boundary | Two-book design documented | DESIGN PASS | Confirm inventory owner/merchant-of-record semantics in actual order and inventory records |
| Security / tenant isolation | Risks documented | NOT TESTED | RLS matrix, cross-tenant negative tests, privilege review and adversarial RPC tests |
| Migration safety | No migration prepared or applied | NOT STARTED | Recover authoritative source migrations, produce forward/rollback plan, replay in isolated environment |
| Production rollout | No writes or migrations | NOT AUTHORIZED | Explicit approval after all prior gates and backups/monitoring plan |

## Live SQL integration findings (read-only)

- The existing fulfillment RPC is the physical stock issue: it decreases on-hand and reserved quantities, writes a fulfillment movement, and increments fulfilled allocation quantities in one transaction. Delivery/COGS must never deduct physical stock again.
- Delivery creation validates planned quantities against fulfilled allocation quantities and stores delivery item quantity. The handoff RPC records a delivery-level status event and handed_over_at; it does not store accepted quantities per delivery item.
- Customer proof validates evidence metadata and marks the delivery delivered, but the proof table does not contain per-item good/damaged/missing/refused quantities. Therefore delivered status is not sufficient quantity evidence for COGS.
- Supplier receipt tables persist received/good/damaged/rejected quantities, while PO items contain unit_price/line_total. Receipt item rows do not persist immutable acquisition cost, landed-cost allocation or FX snapshot. FIFO cost layers are not implemented.
- Detailed read-only evidence: [Live SQL delivery and receipt integration gap audit](live-sql-delivery-receipt-integration-gap-audit.md).

## Live security metadata findings (read-only)

- The inspected six fulfillment, delivery and receipt RPCs are SECURITY DEFINER and executable by authenticated/service_role; each inspected function contains an internal permission check.
- RLS is enabled on the six inspected private delivery/receipt tables and no direct policies were returned for them. Table access is therefore expected to occur through trusted RPCs.
- This is not a security pass: cross-store authorization, helper privileges, exposed read RPCs, and adversarial ID substitution have not been tested. SECURITY DEFINER code must enforce tenant scope itself.

Detailed evidence: [Live SQL delivery and receipt integration gap audit](live-sql-delivery-receipt-integration-gap-audit.md).

## Required accounting invariants

1. **One physical stock decrement:** warehouse fulfillment is the quantity issue. Carrier handoff and accounting recognition must not decrement stock again.
2. **Control-transfer recognition:** move cost from seller inventory to inventory-in-transit or COGS only when verified evidence and the seller's contract policy say control transferred. Under carrier-acceptance terms, recognize verified custody quantity at handoff; later damage/loss is a separate exception/claim. Under customer-receipt terms, only verified good received quantity enters sales COGS; damaged/missing quantities remain separate damage/loss exceptions.
3. **Quantity slices:** accepted, damaged and lost quantities must be explicit per delivery item; delivery-level status alone is insufficient.
4. **FIFO provenance:** every COGS slice must point to immutable receipt cost layers and the exact consumed quantities/costs.
5. **Returns reverse original cost:** returned saleable units reverse the exact original FIFO cost slice; damaged/quarantined returns are not silently restored to saleable stock.
6. **Credit cap:** cumulative sales credits/refunds cannot exceed the originally recognized revenue for the source sale; duplicate event IDs are idempotent and payload mismatches fail closed.
7. **No duplicate settlement source:** one source transaction can belong to only one posted reconciliation batch for the applicable seller/period; exact batch replay must not post twice.
8. **Two books:** seller-owned inventory, sales and COGS stay in a seller subledger. Khan's platform GL records platform payables, commissions and expenses. Do not post seller product COGS into the current global platform journal.
9. **No balancing plug:** any unexplained seller payable or journal difference is a reconciliation exception, not an invented adjustment.
10. **Minor units:** money is integer minor units with explicit currency; never use binary floating point for posting.

## Blocking design decisions

- Identify legal inventory owner for each SKU/stock location and define consignment/marketplace cases.
- Approve landed-cost allocation method (direct attribution, quantity, weight, volume or value), treatment of freight, duty, tax, discounts/rebates, FX rate source/time and rounding residuals.
- Define whether damaged supplier receipts are recognized at acquisition cost, write-down value or claim receivable, and who authorizes reclassification.
- Define seller contract policy for transfer at carrier custody vs customer receipt, including partial delivery, refusal, failed delivery and carrier loss.
- Define refund components and caps separately: product price, tax, delivery fee, discount allocation and goodwill credit.
- Decide seller subledger storage and posting architecture without changing the platform-owned global chart/journal ownership boundary.

## Release sequence

1. Recover and verify authoritative SQL source for existing procurement, receipt and delivery RPCs. Do not reconstruct missing migrations from memory.
2. Specify seller-owned ledger tables, tenant ownership, immutable source references and unique idempotency constraints.
3. Implement in a free/local isolated PostgreSQL environment or another already-available no-cost test harness; do not create a billable Supabase branch.
4. Test concurrency, transaction rollback, duplicate requests, cross-tenant access, partial delivery, damage/loss, returns, refunds and settlement replay.
5. Reconcile every test case across inventory movements, cost layers, delivery evidence, seller ledger and platform settlement.
6. Obtain explicit user approval before any production migration or data write.

## Current release decision

**NO-GO for production accounting activation.** The model layer has meaningful coverage, but the live database has no persisted seller cost-layer/subledger foundation and the existing platform journal is not a safe place to post seller COGS. Continue isolated design and evidence recovery only.

## 2026-12-22 recovered procurement SQL checkpoint

- Recovered the exact procurement source migrations from the isolated branch and matched them to the four corresponding live migration-history versions.
- Added `docs/accounting/recovered-procurement-sql-cogs-findings.md` with live/source findings.
- Added `tests/accounting/test_procurement_receipt_sql_contract.py` with seven static source-contract checks. The same seven assertions were executed against the exact fetched branch SQL sources in this review and all **7/7 PASS**. The Python unittest file itself was committed but could not be executed in a repository checkout in this environment.
- Confirmed: PO lines store `unit_price` and `line_total`, but receipt items do not snapshot cost, FX, landed cost, or valuation version. Receipt posting updates quantity balances and movements only; it does not create FIFO layers or seller journal entries.
- Confirmed: cancelled/non-draft receipt guard precedes inventory writes; same-key posted replay is retained and a key reused for another receipt is rejected.
- Live permission helper source checks owner or active store membership/role permission and rejects null auth context. This is source-level evidence only; cross-tenant adversarial RPC tests remain outstanding.
- No production schema/data changes, paid branch, or migration application performed.
- Release gate remains **NO-GO for production COGS activation** until immutable receipt valuation, FIFO layer accounting, seller subledger, item-level delivery evidence, and live tenant/concurrency integration tests are implemented and verified.
- Additional read-only RPC metadata check: 13/13 procurement/receipt RPCs are SECURITY DEFINER, use empty search_path, grant authenticated EXECUTE, and call `store_has_permission`. This is a metadata/source PASS only; adversarial cross-tenant runtime tests remain NOT TESTED.

## 2026-12-22 delivery SQL evidence checkpoint

- Added `docs/accounting/delivery-sql-item-evidence-gap.md` and `tests/accounting/test_delivery_sql_evidence_contract.py`.
- Six source assertions were executed against the exact branch migration SQL in this review: **6/6 PASS**. The committed Python unittest file itself has not been run in a repository checkout.
- Live schema confirms delivery items persist planned quantity only; handoff timestamp/event and proof are delivery-level, not item-level accepted/received/damaged/missing quantities.
- `seller_create_order_delivery` validates planned quantity against fulfilled allocations and does not deduct stock again. Handoff/proof functions do not perform inventory deduction.
- Delivery-level `delivered` or `returned` status is not sufficient for item-level COGS/return recognition. Item-level immutable evidence remains required.
- Production COGS gate remains **NO-GO**; no production writes or migrations were performed.
- Additional live delivery RPC metadata check: **3/3** delivery create/handoff/proof RPCs are SECURITY DEFINER, use empty search_path, grant authenticated EXECUTE, and call `store_has_permission`. This is not a substitute for cross-tenant adversarial runtime tests.

## 2026-12-22 item-level evidence engine model checkpoint

- Added `docs/accounting/item-level-delivery-evidence-engine-contract.md` and `tests/accounting/test_item_delivery_evidence_engine.py`.
- New isolated evidence-ledger prototype: **16/16 PASS** in a local Python unittest run. Coverage includes split/partial carrier handoff, split/partial customer receipt, separate good/damaged/missing/refused quantities, quantity conservation, idempotent replay, changed-payload rejection, immutable event records, and fail-closed policy selection.
- Found and corrected a real test defect in the prior delivery quantity contract: one test called undefined `recognized_quantity` instead of `cogs_recognition_quantity`. The corrected prior suite was rerun: **8/8 PASS**.
- Across the previously recorded 86 model tests plus the corrected 8 delivery tests and 16 new evidence-engine tests, the recorded aggregate is now **110/110 PASS**. The prior 86 were not all rerun in this checkpoint; 24 delivery-focused tests were run in this work session.
- The new evidence engine is a pure in-memory model and design contract only. No persisted evidence table/RPC, PostgreSQL transaction, RLS, concurrency, or cross-tenant test has been implemented.
- No production schema/data changes, migration execution, paid branch, or seller/platform journal posting occurred. Production COGS remains **NO-GO** pending the live implementation and integration gates.


## 2026-12-22 returned-delivery allocation capacity checkpoint

- Read the exact branch source for delivery creation, status transitions, proof storage, fulfillment, procurement and receipt posting.
- **Source defect confirmed:** `seller_create_order_delivery` excludes both `cancelled` and `returned` deliveries from previously assigned quantity. The status RPC allows a handed-over delivery to become `returned`, but that status transition does not restock inventory or restore fulfilled allocation quantity.
- Consequence: a returned shipment can release delivery assignment capacity without verified return inspection/restock, permitting another delivery against units that remain physically issued from inventory.
- Added `docs/accounting/returned-delivery-allocation-capacity-audit.md` and `tests/accounting/test_returned_delivery_allocation_capacity.py`.
- New regression model covers returned shipment capacity retention, safe pre-handoff cancellation, partial verified restock, uninspected return rejection, delivered quantity retention, and post-handoff cancellation rejection. These are model tests, not live SQL tests.
- CI run `51066498816` completed **SUCCESS** for the earlier delivery evidence commit; the newly added returned-capacity test has not yet been included in a completed CI run at the time of this checkpoint.
- Required fix is not a one-word status filter change: implement a tenant-scoped, idempotent return-inspection/restock transaction that records good/damaged/lost outcomes and restores only verified saleable quantity to both inventory and eligible allocation capacity.
- Production schema/data remain untouched. Production dispatch COGS and return/re-dispatch remain **NO-GO** pending the persisted lifecycle and adversarial SQL integration tests.


## 2026-12-22 return-capacity and tenant-model CI checkpoint

- Added `tests/accounting/test_returned_delivery_allocation_capacity.py` and `tests/accounting/test_delivery_tenant_isolation.py`.
- Added `docs/accounting/returned-delivery-allocation-capacity-audit.md` and `docs/security/delivery-tenant-isolation-adversarial-model.md`.
- GitHub Actions run **51071986843** completed **SUCCESS** on commit `889fa64a4344ac946481e9c35fad37cd4fb058fc`. The workflow's unittest discovery step completed successfully for `test_*delivery*.py`, including the new return-capacity and tenant-isolation model files.
- This is CI execution of pure Python model/source-contract tests. It is not live PostgreSQL/Supabase tenant isolation, RLS, SECURITY DEFINER, locking, or return-restock integration evidence.
- The returned-delivery issue is a confirmed source-level defect and is now a blocking implementation item. Do not apply a quick status-filter-only patch: return inspection must prove saleable quantity and transactionally restore inventory plus eligible allocation capacity.
- Current branch remains isolated. No production schema/data writes, migrations, paid Supabase branch, or seller journal posting were performed.
- Production COGS / return-re-dispatch release remains **NO-GO**.


## 2026-12-22 verified return inspection/restock model checkpoint

- Added `docs/accounting/return-inspection-restock-lifecycle-contract.md` and `tests/accounting/test_return_inspection_restock_lifecycle.py`.
- The model enforces: returned status alone restores zero capacity; only inspected-good quantity restores eligible capacity; damaged/lost/uninspected units remain unavailable; partial inspection is supported; cumulative inspection cannot exceed returned quantity; exact idempotent replay is safe; changed-payload replay fails; inspection before return and post-handoff cancellation are rejected.
- Updated the GitHub Actions workflow to explicitly run the return-inspection suite in addition to the delivery-focused discovery suite.
- GitHub Actions run **51074332530** completed **SUCCESS** on commit `b76bcb6eba03bcc3b83d5b29a970fd1d763aaa6a`; the workflow test step completed successfully.
- The model and CI are not a live SQL implementation. No return inspection table/RPC, inventory restock movement, allocation capacity ledger, transaction lock, RLS or adversarial runtime test has been implemented.
- Do not alter existing fulfillment history or simply exclude returned rows from assignment totals. Implement a separate verified-return-restock source of truth and reconcile it against stock balances/movements to avoid double counting.
- Production schema/data remain untouched; no paid branch or seller journal posting. Production COGS remains **NO-GO**.


## 2026-12-22 live return-restock schema compatibility checkpoint

- Read-only inspection of the live database confirms `inventory_movements.movement_type` already permits `return`, `damage` and `loss`; movement rows are append-only, have store-scoped request idempotency, and enforce exact before/after delta and stock-allocation invariants.
- The existing `seller_adjust_inventory_stock` RPC is not a safe return-posting API: it only accepts `add/remove/set` and writes `adjustment`, so a dedicated return-inspection posting RPC is required.
- Live allocation constraint `released_quantity + fulfilled_quantity <= allocated_quantity` means original fulfillment history must not be decremented to make room for returned units. Re-dispatch capacity should be derived from immutable original fulfillment plus verified-good return-restock events, minus all non-cancelled delivery assignments.
- Live `order_delivery_items` stores planned quantity only; it has no per-item returned/inspected quantities.
- Added `docs/accounting/return-restock-live-schema-compatibility-audit.md` with the exact integration direction and concurrency/idempotency requirements.
- Inspection was read-only. No SQL DDL/DML, production migration, or production data change occurred. Production remains **NO-GO** pending isolated implementation and live integration tests.


- Live permission catalogue inspection confirms no dedicated return inspection/restock capability exists yet. Current `delivery.handoff` is granted to inventory_manager and warehouse_staff; `inventory.adjust` is granted to inventory_manager. The design now separates `delivery.return.inspect` from `inventory.return.restock` rather than reusing broad inventory adjustment permission.


## 2026-12-22 SQL compatibility and stock-posting model checkpoint

- Queried live constraints and triggers read-only. `inventory_movements` accepts `return`, is append-only, and enforces unique store/request IDs and exact before/after deltas. `inventory_balances` requires non-negative stock and `reserved + blocked <= on_hand`.
- Delivery item composite FKs already scope delivery, allocation, order and store. Allocation fulfillment is constrained by `released + fulfilled <= allocated`; original fulfillment history must remain immutable from the return workflow.
- Added `docs/accounting/return-inspection-sql-implementation-blueprint.md` and `tests/accounting/test_return_restock_posting_model.py`.
- Posting model defines: good quantity increases on-hand and available; damaged quantity increases on-hand and blocked (not available); lost quantity creates no stock movement. It checks idempotent replay, changed payload, cross-store actor/reference, overflow and invalid quantities.
- CI workflow now explicitly includes this posting model suite. Latest run **51075094168** was still in progress/queued at checkpoint time; do not count this newest suite as CI PASS until the run completes successfully.
- No executable migration was created or applied. The blueprint is not a live SQL implementation. No production DDL/DML or paid Supabase branch was used.
- Production COGS and return/re-dispatch remain **NO-GO** pending isolated PostgreSQL implementation and runtime tests for transaction rollback, concurrent over-inspection, idempotency, permissions, cross-store substitution, RLS and inventory reconciliation.


- Follow-up CI verification: run **51075110698** completed **SUCCESS** on `169573358b8c7a732239424c1b5bf3797a0926bf`; its `delivery-evidence-tests` job and test step both passed, including the newly added return-restock posting model suite. This is model/contract CI only, not live SQL integration.


## 2026-12-22 follow-up: live delivery RPC, generated stock and permission audit

- Read-only inspection recovered the full live definitions of `seller_create_order_delivery`, `seller_get_delivery_candidates`, `seller_update_order_delivery_status`, and `seller_complete_order_with_inventory_fulfillment`.
- Confirmed the precise capacity defect in both create and candidate RPCs: they exclude `returned` alongside `cancelled`. The status RPC merely records `returned`; it does not prove receipt or restock.
- Confirmed delivery creation locks allocation rows `FOR UPDATE`. The return inspection RPC must acquire that same allocation lock before counting inspections and posting the stock movement, so a concurrent create/inspection pair serializes on the allocation.
- Confirmed `inventory_balances.available_units` is GENERATED ALWAYS as `on_hand_units - reserved_units - blocked_units`. The new RPC must not try to write this generated column.
- Confirmed `seller_complete_order_with_inventory_fulfillment` already performs the original inventory deduction and fulfillment movement; the return path must preserve that history and only post the inspected physical return.
- Permission catalogue currently has no return-specific keys. RLS is enabled on existing relevant tables but not FORCE RLS; SECURITY DEFINER functions therefore need explicit tenant validation and explicit function/table grants.
- Added capacity reference tests: `tests/accounting/test_returned_delivery_capacity_formula.py`. CI run **51075807842** completed **SUCCESS** on commit `c3a47092a1813df25634e12a1a8a336b7d5ede36`.
- Expanded `docs/accounting/return-inspection-sql-implementation-blueprint.md` with exact live function behavior, generated column rule, lock order, permission catalogue, RLS and direct-grant requirements.
- The above tests are pure reference-model tests. The live SQL still contains the defect and no migration was applied. Production remains **NO-GO** until the implementation is tested in an isolated non-billable PostgreSQL environment and passes rollback, concurrency, tenant isolation, permission, RLS, and reconciliation tests.


- Additional performance audit: the live schema already indexes delivery items by `(allocation_id, order_id, store_id)`, delivery items by delivery scope, and delivery events by unique `(store_id, request_id)`. Blueprint now defines the necessary new inspection-event indexes for cumulative per-item caps and allocation-level good-return aggregation, plus valid composite-FK requirements.
- Workflow cleanup removed a duplicate capacity-model invocation; run **51076109387** completed **SUCCESS** on `a3cfc6001f482ae34204a0f52ad320932535ef68`.
