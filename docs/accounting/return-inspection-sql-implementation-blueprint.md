# Return inspection SQL implementation blueprint

**Scope:** isolated implementation blueprint. This is not an executable migration and has not been run against production.

## Live schema constraints this design respects

- `order_delivery_items` has a UUID ID, delivery/order/store/allocation IDs and positive planned quantity.
- Delivery items have composite foreign keys to the delivery header and allocation, enforcing the same order/store chain.
- Allocations retain original `fulfilled_quantity`; `released_quantity + fulfilled_quantity <= allocated_quantity`.
- `inventory_balances` enforces non-negative on-hand/reserved/blocked and `reserved_units + blocked_units <= on_hand_units`.
- `inventory_movements` is append-only, has unique `(store_id, request_id)`, validates before/after deltas, and already permits `return`.
- `seller_adjust_inventory_stock` writes `adjustment`, not `return`; it must not be reused for return posting.

## Proposed persisted objects

### `private.order_delivery_item_return_events`

Append-only event rows:
- `id uuid primary key`
- `store_id uuid not null`
- `order_id bigint not null`
- `delivery_id uuid not null`
- `delivery_item_id uuid not null`
- `allocation_id uuid not null`
- `good_quantity bigint not null check (good_quantity >= 0)`
- `damaged_quantity bigint not null check (damaged_quantity >= 0)`
- `lost_quantity bigint not null check (lost_quantity >= 0)`
- `request_id uuid not null`
- `payload_hash text not null`
- `performed_by uuid not null references auth.users(id)`
- `created_at timestamptz not null default now()`
- `unique(store_id, request_id)`
- `check (good_quantity + damaged_quantity + lost_quantity > 0)`
- composite foreign keys must enforce delivery-item ID plus delivery/order/store/allocation scope. Add an exact composite unique key to the parent delivery item if PostgreSQL requires it; do not weaken to a naked UUID FK.

### Permission boundary

Add explicit permission catalogue keys:
- `delivery.return.inspect` — record physical return condition.
- `inventory.return.restock` — post verified returned units to inventory.

Do not silently reuse `inventory.adjust`. Decide role grants explicitly. The current live catalog grants `delivery.handoff` to warehouse_staff and inventory_manager, and `inventory.adjust` to inventory_manager; it has no return-specific permission.

### Transactional RPC

Use a SECURITY DEFINER function with `SET search_path TO ''`, authenticated actor validation and explicit permission checks. It should:
1. Resolve the delivery item by all supplied IDs and require a matching `store_id, order_id, delivery_id, allocation_id` chain.
2. Require the parent delivery status to be `returned`.
3. Serialize request IDs with a store-scoped advisory transaction lock.
4. Hash the canonical payload; exact replay returns the original event, changed payload under the same key fails.
5. Lock delivery item, allocation and inventory balance in a consistent deterministic order.
6. Check cumulative inspected quantities across prior events do not exceed planned delivery-item quantity.
7. Insert the immutable inspection event.
8. Lock the corresponding `inventory_balances` row and post stock atomically:
   - `on_hand_delta = good_quantity + damaged_quantity`
   - `blocked_delta = damaged_quantity`
   - `reserved_delta = 0`
   - movement type `return`
   - lost quantity creates no inventory movement.
9. Ensure the post-balance still satisfies `reserved + blocked <= on_hand`.
10. Commit event, balance update and movement together; any failure rolls all three back.

This means good units increase available stock; damaged units are physically received but remain blocked; lost units never become stock. If damaged inventory should not physically return to the warehouse, use a separate disposition event and do not add it to on-hand.

## Re-dispatch capacity expression

For each allocation, calculate:
`greatest(fulfilled_quantity + verified_good_return_quantity - non_cancelled_assigned_quantity, 0)`.

Crucial: `returned` deliveries remain included in non-cancelled assigned quantity. Only the sum of immutable, verified-good return inspection events increases the eligible quantity. Both `seller_create_order_delivery` and `seller_get_delivery_candidates` must use the same expression. Prefer a private stable helper to prevent logic drift, but review SECURITY DEFINER grants and volatility before use.

## Required database-level tests

- transaction rollback if event, balance update, or movement insert fails;
- two concurrent inspections of the same delivery item cannot over-inspect;
- exact replay inserts no duplicate event/movement; changed payload fails;
- cross-store ID substitution fails for delivery, item and allocation;
- caller without either permission fails;
- damaged returns increase blocked but not available stock;
- lost returns do not change any balance;
- candidate and create RPCs agree under concurrent dispatch attempts;
- original fulfillment/allocation event history remains unchanged;
- RLS and direct grants do not expose private return events.

## Verification boundary

Companion `test_return_restock_posting_model.py` is a pure Python reference model. It tests stock arithmetic, dispositions, idempotency and cross-store rejection, not SQL execution, locks, RLS or RPC grants. No production DDL/DML has been run.


## Additional live-source findings (read-only, 2026-12-22)

### Generated available quantity

`inventory_balances.available_units` is a PostgreSQL generated column:
`(on_hand_units - reserved_units) - blocked_units`.

It is `GENERATED ALWAYS`; the return RPC must update only `on_hand_units`, `blocked_units`, and `updated_at`. It must never assign `available_units` directly. The generated expression automatically reflects the stock disposition.

### Exact delivery RPC behavior

- `seller_create_order_delivery` locks each allocation row `FOR UPDATE` before checking assigned quantity.
- It currently sums item quantities only where delivery status is not `cancelled` or `returned`. This is the re-dispatch capacity bypass.
- `seller_get_delivery_candidates` uses the same status exclusion and exposes the same incorrect capacity.
- `seller_update_order_delivery_status` permits `returned` only from `delivery_failed` or `out_for_delivery`, and records a status event. It does not perform physical receipt inspection or inventory restock.
- `seller_complete_order_with_inventory_fulfillment` already decrements on-hand and reserved units, writes a `fulfillment` movement and increments `fulfilled_quantity`. Return posting must not repeat any of these original fulfillment effects.

### Concurrency rule for the eventual SQL patch

The inspection RPC must lock the same allocation row `FOR UPDATE` that delivery creation locks, before summing previous inspections or posting stock. This serializes return inspection against a concurrent re-dispatch attempt for that allocation. For a one-delivery-item-per-inspection RPC, use the same lock order: delivery header/item → allocation → inventory balance. Revalidate the delivery's `returned` status after acquiring its row lock.

### Correct shared capacity definition

For each allocation:
`greatest(fulfilled_quantity + sum(verified_good_return_quantity) - sum(delivery_item.quantity where delivery.status <> 'cancelled'), 0)`.

Do not exclude `returned` or `delivered` from assigned quantity. The inspection sum includes only immutable events whose parent delivery item is in the same store/order/allocation scope. Both candidate and create RPCs must call the same private helper or share identical SQL. Creation remains the authoritative locked check; candidate results are advisory.

### Single-item inspection request boundary

One request records exactly one delivery item. Reuse its request UUID in the return event and corresponding inventory movement; each table has its own store/request uniqueness boundary. This avoids generating a collection of child movement request IDs and makes exact replay deterministic. A future batch API must use deterministic per-item child IDs and a parent batch event; do not silently reuse one movement request ID for multiple products.


## Permission and RLS requirements confirmed from live catalogue

Current active grants:
- `delivery.handoff`: `inventory_manager`, `warehouse_staff`
- `delivery.manage`: `inventory_manager`
- `delivery.proof.record`: `inventory_manager`, `warehouse_staff`
- `delivery.proof.view`: `inventory_manager`
- `delivery.view`: `inventory_manager`, `warehouse_staff`
- `inventory.adjust`: `inventory_manager`
- `inventory.view`: `auditor`, `cashier`, `inventory_manager`, `warehouse_staff`

There are no active return-inspection or return-restock permission keys. Keep the two proposed permissions separate and define explicit role grants before deployment; a sensible initial least-privilege proposal is inspect = warehouse_staff + inventory_manager, restock = inventory_manager only, subject to business approval.

The existing delivery and inventory tables have RLS enabled (not FORCE RLS). A SECURITY DEFINER function owned by the table owner may bypass ordinary RLS, so RLS alone is not the tenant boundary. The RPC must explicitly resolve and validate store ownership/membership with `private.store_has_permission`, then verify the delivery item, delivery header, allocation and inventory balance all share the same store/order/product/location scope.

For the new private event table:
- enable RLS;
- do not grant direct table access to `anon` or `authenticated`;
- expose only the SECURITY DEFINER RPC, with explicit tenant and permission checks;
- explicitly revoke default function execution from `PUBLIC` and `anon`, then grant EXECUTE only to `authenticated`;
- use an empty search path and schema-qualify every object;
- test direct table reads/writes, cross-tenant UUID substitution, owner/member roles, and missing permission at database level.


## Indexing and FK hardening

Live schema already has `order_delivery_items_allocation_idx(allocation_id, order_id, store_id)`, `order_delivery_items_delivery_fk_idx(delivery_id, order_id, store_id)`, and `order_delivery_events_request_unique(store_id, request_id)`. No extra index is needed on those existing access paths.

For the new inspection event table, add:
- unique `(store_id, request_id)` for deterministic replay;
- btree `(store_id, delivery_item_id, created_at)` for cumulative per-item inspection caps;
- btree `(store_id, allocation_id, delivery_item_id)` for the good-return quantity aggregate used by candidate/create capacity;
- optionally `(store_id, delivery_id)` for delivery-level audit history.

If using a composite FK from the inspection event to the delivery item, add a matching unique key on the parent `(id, delivery_id, order_id, store_id, allocation_id)`; do not create a composite FK whose referenced column set lacks a matching unique constraint. A simpler single-column FK plus explicit locked scope validation is acceptable, but composite tenant scope is preferred.
