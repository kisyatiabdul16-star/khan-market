# Item-Level Delivery Evidence Engine — isolated model contract

Date: 2026-12-22  
Status: isolated model/design only. No SQL migration or production change.

## Purpose

Replace unsafe use of delivery-level status labels for accounting quantity decisions. The unit of evidence is a specific `order_delivery_items.id` linked to its fulfilled inventory allocation. One item may be handed over in multiple carrier batches and received by the customer in multiple partial receipts.

This is a new evidence ledger, not a second inventory engine. It must not decrement `inventory_balances` or insert another physical stock-issue movement: the existing fulfillment RPC already performs the physical issue.

## Immutable policy snapshot

At order acceptance (before fulfillment/dispatch), snapshot the seller's contractual control-transfer policy and version:
- `carrier_acceptance`: recognize the accepted carrier-custody quantity when supported by verified handoff evidence.
- `customer_receipt`: recognize only customer-confirmed good quantity when supported by receipt evidence.

Never infer policy from a delivery status, payment status, or carrier integration status. A later contract/policy change must not silently rewrite an existing order's snapshot.

## Quantity model and invariants

For each delivery item:
- `planned`: immutable quantity planned on that delivery item.
- `carrier_accepted`: cumulative verified quantity accepted into carrier custody.
- `customer_good`, `customer_damaged`, `customer_missing`, `customer_refused`: cumulative mutually exclusive customer outcome quantities.
- `customer_unresolved = carrier_accepted - (good + damaged + missing + refused)`.
- `not_handed_over = planned - carrier_accepted`.

Fail closed unless all invariants hold:
1. Every event quantity is an integer; carrier-accepted events are positive; customer outcome events are non-negative with a positive total.
2. `0 <= carrier_accepted <= planned`.
3. `0 <= customer_good + customer_damaged + customer_missing + customer_refused <= carrier_accepted`.
4. No customer outcome can be recorded before sufficient carrier acceptance.
5. Partial outcomes are valid; unresolved units remain unresolved and never become implicitly good/delivered.
6. Split carrier handoffs and split customer receipts accumulate without exceeding the item quantity.
7. Exact idempotent replay returns the original event and does not add quantity; reusing a request key with a different canonical payload is rejected.
8. Evidence events are append-only. Corrections use a linked reversal/correction event with actor, reason and evidence; never edit/delete the original.
9. Every event is tenant-scoped to the store, delivery, delivery item, order and allocation. The linked allocation must be fulfilled and belong to the same store/order/product.
10. Evidence posting has no physical inventory decrement. COGS/in-transit value transitions are separate accounting postings referencing the same evidence event and FIFO cost slices.

## Recognition quantities

- Under `carrier_acceptance`, sales COGS recognition quantity is verified carrier-accepted quantity. Subsequent damage/loss after control transfer is a separate damage/loss/claim exception; do not reverse COGS automatically merely because a later status changes.
- Under `customer_receipt`, sales COGS recognition quantity is customer-good quantity only. Damaged, missing and refused units are separate exception paths; unresolved units remain in transit / unrecognized until evidence resolves them.
- These are quantity rules only. The value posted must come from immutable seller-owned FIFO cost-layer consumption. No platform-global journal posting is authorized by this model.

## Proposed persistence boundary (not migration SQL)

A dedicated append-only table such as `private.order_delivery_item_evidence_events` should reference:
- `store_id, order_id, delivery_id, delivery_item_id, allocation_id`;
- `event_type` (`carrier_acceptance` or `customer_outcome`);
- carrier accepted quantity OR the mutually exclusive good/damaged/missing/refused quantities;
- occurred-at timestamp, actor/source, evidence reference/hash, request ID and canonical payload hash;
- policy snapshot/version reference.

Required database protections:
- unique `(store_id, request_id)` and immutable event trigger;
- foreign keys that carry store/order scope, not naked foreign IDs;
- fixed `search_path` on SECURITY DEFINER RPCs and explicit permission checks;
- deterministic lock order: delivery header, delivery item, then evidence aggregates/source rows;
- transactionally validate cumulative quantities and insert the event;
- no direct authenticated table grants; use narrowly permission-checked RPCs;
- a read/reconciliation view that reports planned, accepted, good, damaged, missing, refused, unresolved and not-handed-over quantities per item.

Exact table/function design must be reconciled against current migrations and all existing delivery read/write RPCs before any SQL draft is prepared.

## Isolated model verification

`tests/accounting/test_item_delivery_evidence_engine.py` exercises partial and split handoffs, partial/split customer receipts, good/damaged/missing/refused separation, over-acceptance, outcome overrun, unresolved quantities, idempotent replay, changed-payload rejection, integer-only quantities, immutable event records, and fail-closed policy selection.

The local prototype test run completed **16/16 PASS**. This is an in-memory model result, not a live PostgreSQL, RLS, concurrency, or transaction test. The committed test file still needs execution in a repository checkout/CI before its own run can be reported as verified.

## Current release boundary

No production migration, data write, paid Supabase branch, or journal posting was performed. Production COGS remains blocked until receipt cost layers, seller subledger, persisted item-level evidence, cross-tenant tests, and concurrent SQL integration tests are implemented and proven.
