# Live Khan Market Return Integration Compatibility Audit

Date: 2026-12-23
Scope: read-only inspection of the connected Khan Market Supabase project. No production DDL, DML, migration, or function replacement was executed.

## Verified live schema

The live database currently has:
- `private.order_deliveries`: `id`, `order_id`, `store_id`, status and delivery metadata.
- `private.order_delivery_items`: `id`, `delivery_id`, `order_id`, `store_id`, `allocation_id`, `quantity`, timestamps. It has no item-level accepted, good, damaged, lost, or inspected quantity columns.
- `private.order_delivery_events`: immutable-style event history structure with `request_id`, event type, statuses, actor, metadata; unique `(store_id, request_id)`.
- `public.order_item_inventory_allocations`: `allocated_quantity`, `released_quantity`, `fulfilled_quantity`; preserve the original fulfilled quantity as fulfillment history.
- `public.inventory_balances`: keyed by balance id and unique `(location_id, product_id)`; stock is store/location/product scoped. `available_units` is generated, so callers must never assign it.
- `public.inventory_movements`: append-only stock ledger with `store_id`, `location_id`, `product_id`, movement type, on-hand/reserved/blocked before/delta/after, `request_id`, reference fields; unique `(store_id, request_id)`.

## Verified live RPC behavior

Read-only `pg_get_functiondef` inspection confirms:
- `seller_complete_order_with_inventory_fulfillment` already deducts `on_hand_units` and `reserved_units`, writes a `fulfillment` movement and increments `fulfilled_quantity`. A return workflow must not repeat fulfillment deduction or decrement historical fulfilled quantity.
- `seller_create_order_delivery` locks allocation rows, but calculates already assigned quantity while excluding delivery statuses `cancelled` and `returned`.
- `seller_get_delivery_candidates` uses the same exclusion. This makes returned delivery capacity appear available before physical return inspection/restock.
- `seller_update_order_delivery_status` permits `returned` from `delivery_failed` or `out_for_delivery`, records a status event, and does not inspect received quantities or restock inventory.
- `private.store_has_permission` is tenant-aware and owner/member permission based.

## Verified permission catalogue

Active keys found: `delivery.handoff`, `delivery.manage`, `inventory.adjust`, `inventory.view`.
No return-specific permission keys currently exist. Do not silently reuse `inventory.adjust` for return inspection or restocking. Add distinct keys through a reviewed migration only after approval.

## Compatibility consequences

The current generic ephemeral PostgreSQL fixture validates transaction principles but is not yet an executable copy of the live Khan Market schema or its RPCs. Before a production migration can be drafted for approval, the implementation must bind to:
1. Actual `store_id + location_id + product_id` inventory balance identity.
2. Actual allocation, delivery item and delivery composite scope.
3. Existing movement schema and its unique `(store_id, request_id)` idempotency.
4. Existing permission catalog and `private.store_has_permission`.
5. A new item-level return inspection event model with tenant-scoped request idempotency.
6. A single source of truth for capacity in both delivery candidate and creation RPCs.

## Required behavior contract

- Inspect one delivery item per request initially.
- Lock delivery, delivery item, allocation and balance in a deterministic order; revalidate tenant scope and returned status under lock.
- Enforce cumulative inspected quantity <= original delivery item quantity.
- Good units increase on-hand and saleable available stock.
- Damaged units increase on-hand and blocked stock, subject to existing balance constraints and quarantine policy.
- Lost units do not increase stock.
- Insert inspection event, update balance and append return movement atomically.
- A failed movement insert must roll back the event and balance update.
- Idempotent replay returns the original result; changed payload under the same key fails.
- Keep original fulfillment quantity and original fulfillment movement unchanged.
- Re-dispatch capacity must count returned assignment as still assigned until verified good return quantity is posted. Candidate and create RPCs must share the same formula; create remains authoritative under lock.
- Tenant isolation and least-privilege return permissions must be tested using real store owner/member identities.

## Gate

- Ephemeral fixture SQL tests: PASS as of the successful run recorded in the branch workflow.
- Live schema compatibility inspection: PASS for read-only discovery; implementation compatibility is NOT YET PASS.
- Live RPC integration, adversarial tenant tests and concurrent production-equivalent tests: PENDING.
- Production release: NO-GO. No production changes were made.
