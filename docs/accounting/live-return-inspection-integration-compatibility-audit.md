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

- Ephemeral generic return fixture: PASS.
- Live-schema-compatible return inspection/restock SQL draft compilation and integration tests: PASS in [51366511580](https://github.com/kisyatiabdul16-star/khan-market/actions/runs/51366511580).
- Return-aware delivery candidate/create RPC draft compilation and integrated behavior tests: PASS in the same run.
- Static SQL source-contract/model tests: PASS in [51366511347](https://github.com/kisyatiabdul16-star/khan-market/actions/runs/51366511347).
- The passing fixture is a focused live-schema-compatible subset, not a complete production schema snapshot. Full-schema migration-chain replay, live adversarial tenant tests with real store identities, and production backup/rollback rehearsal remain pending.
- Production release: NO-GO. No production changes were made.

## Additional exact live constraints and role assignments

Further catalog inspection confirms:
- Delivery status check allows `planned`, `assigned`, `handed_over`, `in_transit`, `out_for_delivery`, `delivered`, `delivery_failed`, `returned`, and `cancelled`.
- Delivery item has tenant-scoped composite foreign keys to delivery `(delivery_id, order_id, store_id)` and allocation `(allocation_id, order_id, store_id)`; quantity must be positive.
- Inventory balance checks enforce nonnegative stock and `reserved_units + blocked_units <= on_hand_units`; its unique product/location key is `(location_id, product_id)`, with store scope also checked by foreign keys.
- Inventory movement accepts `return` as a movement type and validates exact before/delta/after arithmetic for on-hand, reserved and blocked units. Its request id is unique per store.
- Allocation checks enforce `released_quantity + fulfilled_quantity <= allocated_quantity`; return posting must not edit either historical counter.

Existing role assignments:
- `inventory_manager`: `delivery.handoff`, `delivery.manage`, `inventory.adjust`, `inventory.view`.
- `warehouse_staff`: `delivery.handoff`, `inventory.view`.
- `cashier` and `auditor`: `inventory.view` among the inspected keys.

Least-privilege proposal for review (not applied):
- `delivery.return.inspect`: warehouse_staff + inventory_manager.
- `inventory.return.restock`: inventory_manager only.
- Public RPC checks both keys for the first release; a future separation between physical inspection and stock posting can be introduced only with a two-step event lifecycle and a second approval state. The current single atomic RPC deliberately fails closed if either key is absent.

## Draft integration sequence

1. Add a tenant-scoped `private.order_delivery_return_inspections` table with a unique `(store_id, request_id)`, item/allocation scope FKs, nonnegative disposition quantities, payload hash, actor and timestamps.
2. Enable RLS and revoke direct table access from `PUBLIC`, `anon`, and `authenticated`; expose only the authenticated SECURITY DEFINER RPC with explicit `auth.uid()`, store permission and tenant checks.
3. Implement one-item-per-request RPC. Resolve store/order/location/product from locked delivery item and allocation records; never accept a caller-supplied store or product identity as authority.
4. Under deterministic locks, revalidate delivery status = returned, cap cumulative inspection to item quantity, lock the balance row and perform a single transaction that inserts the event, updates on-hand/blocked, and inserts the append-only `return` movement.
5. Update both delivery candidate and delivery creation quantity calculations to count returned assignments until inspected-good quantity is posted. Creation must lock the allocation and recheck capacity.
6. Run actual-schema PostgreSQL integration tests in a disposable CI fixture built from the relevant live DDL and exact RPC source. Keep the current generic fixture as a contract test, not as a substitute for that integration suite.

No migration SQL has been applied to Supabase. The role matrix and sequence are design proposals pending test evidence and explicit production authorization.
