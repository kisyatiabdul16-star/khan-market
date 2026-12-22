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
