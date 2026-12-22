# Khan Digital — Dispatch COGS and Control-Transfer Accounting Design

**Status:** isolated design checkpoint; not production implementation  
**Decision preserved:** Option A — COGS is traceable per dispatch  
**Production safety:** no production schema, data, RPC, migration, or deployment changes were made.

## 1. Accounting rule

Dispatch is an inventory logistics event. It is not automatically a revenue or COGS recognition event.

The sale contract's control-transfer condition determines when the customer obtains control:

- **Carrier-handoff terms:** recognize the eligible dispatched quantity when the carrier accepts custody, if the contract transfers control at that point.
- **Customer-receipt terms:** keep the goods as Inventory in Transit until reliable proof of customer receipt/control transfer. Recognize eligible revenue and COGS at that point.

The policy must be stored or resolved per sale/contract and snapshotted for the order. Do not infer it from the delivery partner's status label.

## 2. Required event/accounting flow

### Dispatch (Option A)

For each dispatch, atomically:
1. Lock the order allocation and dispatch idempotency key.
2. Validate the dispatch quantity against the un-dispatched allocation.
3. Allocate exact FIFO cost layers to the dispatched units and persist immutable per-unit/quantity cost allocation against the dispatch.
4. Reduce sellable on-hand stock and move the same carrying value to Inventory in Transit.
5. Persist dispatch event, stock movement reference, cost allocation, and balanced journal reference.

For customer-receipt terms, dispatch journal:
- Dr Inventory in Transit
- Cr Inventory

No COGS or sales revenue is recognized merely because the carrier has collected the goods.

### Control-transfer event

For the quantity whose control has transferred:
- Dr COGS
- Cr Inventory in Transit
- Dr Receivable / settlement clearing (as applicable)
- Cr Sales Revenue

Revenue recognition remains subject to the sale's performance obligation and contractual control-transfer evidence; a payment event alone is not proof of delivery/control transfer.

For carrier-handoff terms, this event may be triggered by verified carrier acceptance. For customer-receipt terms, it is triggered by verified customer receipt.

### Damaged or lost goods

Damaged/lost quantities are not sales COGS:
- Keep them in the dispatch's transit allocation until an exception is confirmed.
- On confirmed damage/loss, remove their carrying value from Inventory in Transit and post to a separate delivery loss/write-off account, or to a carrier receivable/claim account when the contract and evidence support recovery.
- Never recognize sales revenue for those quantities unless control actually transferred under the sale terms.
- Retain evidence, reason, responsible party, and claim status in the immutable event trail.

### Returns and failed delivery

- A failed delivery with no control transfer remains Inventory in Transit until goods are physically returned/reconciled.
- On verified return, move the returned quantity back to the appropriate inventory location at its original dispatch cost; do not create new FIFO cost.
- If control had already transferred, process a return/credit-note event with explicit reversal of the relevant revenue and COGS, then restore inventory only for goods actually received and saleable.
- A cancellation before dispatch releases the remaining reservation. A post-dispatch cancellation cannot silently release dispatched stock; it must follow return/exception reconciliation.

## 3. Data invariants

1. Every dispatched unit belongs to exactly one dispatch and one immutable FIFO cost allocation.
2. For each dispatch: allocated quantity = good delivered + damaged + lost + still in transit + returned/reconciled quantity, with no negative remainder.
3. A dispatch retry with the same idempotency key and same canonical payload returns the original result; a changed payload is rejected.
4. A control-transfer event is unique per dispatch/quantity slice and cannot recognize the same quantity twice.
5. Journal debits equal credits per journal entry and currency.
6. Inventory in Transit carrying value equals the sum of cost allocations for quantities not yet transferred, returned, or written off.
7. COGS is only the carrying cost of quantities whose control transferred; damaged/lost write-offs are separate.
8. All ledger postings, stock movements, allocation events, and source references commit or roll back atomically.
9. Delivery status text alone is not accounting evidence. Require the contract's configured proof level (e.g. verified recipient proof or carrier acceptance).
10. Multi-dispatch orders are reconciled at dispatch/quantity-slice level, not only at order total level.

## 4. Local isolated model tests executed

A standard-library Python test harness was added at `tests/accounting/test_dispatch_cogs_model.py` and run locally. It has no database connection and does not read or write Supabase.

**Result: 42/42 isolated model tests PASS** (6 dispatch-accounting, 8 FIFO allocator, 7 supplier receipt valuation, 9 dispatch quantity/value reconciliation, 8 return/reversal, and 4 damaged-stock reclassification tests).
1. Dispatch remains in Inventory in Transit with zero revenue/COGS until control transfer; the three-unit example carries TSh 90,000 cost and TSh 150,000 sale value.
2. Duplicate control-transfer event is idempotent; a changed payload using the same event key is rejected.
3. Separate dispatches retain their supplied per-dispatch cost allocations even when their receipt events are processed out of order.
4. Damaged/lost quantities go to a separate write-off amount and are excluded from sales COGS.
5. Model journal postings satisfy debit/credit equality.
6. An over-quantity transfer is rejected without mutating the model state.\n7. FIFO allocation consumes the oldest supplied cost layer first, with deterministic tie-breaking.\n8. Partial FIFO layer quantities are preserved after allocation.\n9. Separate dispatches consume the remaining FIFO layer balances in sequence.\n10. Duplicate FIFO allocation events replay the original allocation without consuming stock twice.\n11. Reusing an event key with a different payload is rejected.\n12. Insufficient costed stock is rejected before any layer balance changes.\n13. Zero and negative allocation quantities are rejected.\n14. Equal receipt sequence values use a deterministic layer-ID tie-break.

**Scope limitation:** these are deterministic in-memory model/unit tests, not a production database test. The harness uses supplied in-memory cost layers and verifies a pure FIFO allocation algorithm; it does not prove the live database has cost layers or that PostgreSQL performs safe concurrent FIFO locking, SQL transaction rollback, real journal-line posting, or integration with Khan Market RPCs. All three model test groups were executed locally with Python's standard unittest runner: 6/6 dispatch-accounting tests, 8/8 FIFO allocator tests, and 7/7 supplier receipt valuation tests. The combined result before dispatch reconciliation was 21/21 PASS. A further 9/9 dispatch reconciliation tests and 12/12 return/reversal plus damaged-stock quality tests now pass, bringing the isolated model checkpoint to 42/42. These remain in-memory tests and are not evidence of a database integration pass.

**Not tested / not claimed PASS:** live PostgreSQL transaction behavior, row/advisory-lock concurrency, actual Khan Market RPC integration, real FIFO schema integration, RLS/authorization, end-to-end payment settlement, return/refund workflow, or production migration replay.

## 5. Live-schema read-only findings

The hosted Khan Market project currently exposes:
- public.inventory_balances and append-only public.inventory_movements;
- public.order_item_inventory_allocations;
- private.order_deliveries, private.order_delivery_items, and private.order_delivery_events;
- public.journal_entries and public.journal_lines;
- private business POS sales tables.

The read-only schema inspection did not find a dedicated FIFO cost-layer/allocation ledger, a COGS posting RPC, or a complete Inventory-in-Transit accounting subledger. The live delivery records provide a logistics foundation, but they do not by themselves prove control transfer or accounting recognition.

## 6. Remaining integration gates

Do not mark the feature production-ready until all are completed in a non-production test environment using the existing available tooling; do not provision paid database branches without explicit approval:
1. Recover and verify the exact migration/source baseline; the previous audit/migration-source-recovery branch was not found during this continuation.
2. Define tenant-scoped FIFO cost layers and immutable dispatch cost-allocation records, including currency and cost precision. A first receipt-cost model is documented in `docs/accounting/receipt-cost-layer-valuation-design.md`; it explicitly excludes accepted-damaged units from sellable FIFO.
3. Add a contract-policy snapshot and explicit verified control-transfer event.
4. Implement atomic dispatch, receipt, exception, return, and idempotent journal-posting RPCs.
5. Run partial dispatch, multiple cost layers, out-of-order receipt, damage/loss, failed delivery, return, cancellation, duplicate retry, payload mismatch, concurrent requests, and rollback tests.
6. Reconcile per dispatch: quantity, carrying value, Inventory in Transit, COGS, revenue, write-offs/claims, and balanced journals.
7. Run Supabase security/performance/health checks and obtain an explicit release decision before any production migration.

## 7. Release decision

**Design and isolated model checkpoint: complete for current scope (42/42 PASS). Integration and release: NOT READY.**  
No production migration is authorized by this document.


## 8. Dispatch reconciliation model (new isolated checkpoint)

Added `tests/accounting/test_dispatch_reconciliation_model.py`. The pure model enforces a mutually exclusive quantity partition per dispatch: delivered-good + damaged + lost + in-transit + returned must equal dispatched quantity. It rejects negative/zero dispatch quantities, under/over-classification, negative carrying values, and any mismatch between the FIFO source cost and allocated dispatch cost. It includes positive cases for full delivery, mixed exceptions/transit, and returns.

**Result: 9/9 tests PASS** using Python standard-library unittest. This validates arithmetic invariants only; it does not establish item-level proof capture, database persistence, SQL concurrency, or ledger integration.


## 9. Return/reversal and damaged-stock quality model (new isolated checkpoint)

Added `tests/accounting/test_return_reversal_quality_model.py`. It covers returns before control transfer (no revenue/COGS reversal), returns after transfer (reverse the returned quantity's COGS and the specified revenue/credit amount), saleable versus unsaleable physical returns, idempotent event replay, payload mismatch rejection, and quantity overrun protection. The damaged-stock model verifies that quality reclassification reduces blocked quantity and increases available quantity without increasing on-hand a second time.

**Result: 12/12 tests PASS** (8 return/reversal + 4 damaged-stock reclassification). The test classes are top-level for normal unittest discovery. This is still a simplified in-memory model: one uniform unit cost is used per dispatch and the caller supplies the revenue reversal. Production must reverse exact original FIFO allocation slices and derive credit-note amounts from the approved return/credit workflow; the model is not an accounting policy or database implementation.
