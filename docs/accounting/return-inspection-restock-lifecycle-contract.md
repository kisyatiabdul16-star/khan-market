# Return inspection and verified restock lifecycle contract

**Status:** design and pure model tests only. No SQL migration has been applied or proposed as production-ready.

## Goal

Close the returned-delivery capacity bypass without treating a carrier status as proof of saleable inventory. A delivery's `returned` status must not restore dispatch capacity. Only a separately authorized, persisted inspection can restore the confirmed-good quantity.

## Lifecycle and quantity rules

1. A delivery may be cancelled to release its assignment only before carrier handoff.
2. After handoff, cancellation cannot release capacity. A failed delivery may transition to returned through the existing status lifecycle.
3. Return inspection is allowed only when the delivery is in `returned`.
4. Every inspection event records per-item quantities: `good`, `damaged`, `lost`; each is a non-negative integer and the sum must be positive.
5. Cumulative inspected quantity for a delivery item cannot exceed its dispatched/returned quantity.
6. Partial inspections are supported. Uninspected units remain unresolved and unavailable.
7. Only `good` units may be restored to saleable inventory and eligible allocation capacity. Damaged units go to quarantine/damage handling; lost units go to loss/claim handling. Neither is saleable by default.
8. Every event is append-only, tenant-scoped, actor-attributed, idempotent by request key, and rejects a reused key with a different canonical payload.
9. Inventory movement and allocation-capacity restoration must occur in the same database transaction as the inspection event, with deterministic row locks.
10. Re-dispatch may consume only `original fulfilled quantity + verified good restock - all non-cancelled assigned delivery quantities`.

## Proposed persistence boundary

A future implementation should use a return-inspection header/event model tied to the exact `store_id, order_id, allocation_id, delivery_id, delivery_item_id` tuple. It must not accept naked IDs without verifying the composite ownership chain.

Suggested immutable event fields:
- event/request UUID and canonical payload hash;
- store, order, allocation, delivery and delivery-item references;
- good, damaged and lost integer quantities;
- inspection disposition and optional evidence references;
- actor, source, occurred/recorded timestamps;
- policy/version and audit metadata.

Suggested transaction flow:
- authenticate and verify a dedicated `delivery.return.inspect` or `inventory.return.inspect` permission;
- lock delivery header, delivery item, allocation and relevant inventory balance in a consistent order;
- verify the delivery belongs to the caller's store and is `returned`;
- verify cumulative good+damaged+lost does not exceed the uninspected returned quantity;
- claim idempotency key and reject payload mismatch;
- append immutable inspection event;
- for good units only, post one return-restock inventory movement and increment the eligible restock quantity;
- for damaged units, post a quarantine/damage movement only if the inventory state model supports it; otherwise keep them blocked pending an explicit disposition;
- for lost units, record loss/claim evidence without adding saleable stock;
- commit atomically.

## Important implementation caution

The existing allocation's `fulfilled_quantity` records the original physical issue. Do not rewrite historical fulfillment as if it never happened. Prefer a separate verified-return-restock ledger or a dedicated eligible-to-dispatch calculation. Avoid double counting if the stock movement updates `on_hand_units` while allocation eligibility is also adjusted. The implementation must define one source of truth for re-dispatch eligibility and reconcile it to inventory balances and movements.

## Required tests before any SQL activation

- partial good/damaged/lost inspection and quantity conservation;
- duplicate exact request and changed-payload idempotency;
- over-inspection and inspection-before-return rejection;
- two stores' cross-ID substitution and unauthorized actor;
- concurrent inspection of the same delivery item;
- transaction rollback if movement insertion or allocation update fails;
- no second stock decrement on delivery creation;
- inventory balance, movement ledger and candidate availability reconcile exactly;
- failed/returned delivery with no inspection remains unavailable;
- only good inspected quantity becomes re-dispatchable.

## Verification boundary

The companion Python suite `tests/accounting/test_return_inspection_restock_lifecycle.py` is a pure in-memory model. It does not verify PostgreSQL row locks, RLS, SECURITY DEFINER, real permissions, inventory movement functions, concurrency or transaction rollback. Production release remains **NO-GO** until those live integration gates pass.
