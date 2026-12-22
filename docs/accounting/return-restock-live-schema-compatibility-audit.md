# Return restock — live schema compatibility audit

**Inspection mode:** read-only queries against the existing Supabase project. No DDL, DML, migration, or production data write was executed.

## Confirmed live database foundations

### Inventory movements already support the required movement category

The live `public.inventory_movements` table has a movement type check that already includes `return`, `damage`, and `loss`. It also has:
- append-only protection against UPDATE and DELETE;
- unique `(store_id, request_id)` idempotency;
- composite store/location and store/product foreign keys;
- before/after values and deltas for on-hand, reserved and blocked quantities;
- checks that before/after values are non-negative, deltas reconcile exactly, and reserved + blocked never exceed on-hand.

This means a dedicated return-inspection RPC can record a verified restock as a `return` movement without inventing a new movement type. It must not call `seller_adjust_inventory_stock` for this purpose: that existing RPC only accepts `add`, `remove`, or `set` and records an `adjustment`, not a return movement.

### Allocation history is intentionally constrained

The live `order_item_inventory_allocations` table enforces:
`released_quantity + fulfilled_quantity <= allocated_quantity`.

The original fulfillment RPC already decreases `inventory_balances.on_hand_units` and `reserved_units`, inserts a `fulfillment` movement, and increments `fulfilled_quantity`. Rewriting that quantity downward when a parcel returns would falsify original fulfillment history and break its event reconciliation.

### Delivery schema stores planned quantity only

The live `private.order_delivery_items` table contains delivery, order, store, allocation and planned quantity. It has no accepted/returned/inspected quantity columns. The delivery status event log is delivery-level and cannot establish item-level returned quantities.

## Correct integration direction

1. Preserve the original `fulfilled_quantity` and fulfillment movement unchanged.
2. Persist item-level return-inspection events linked to the same store/order/allocation/delivery/delivery-item chain.
3. Derive verified-good return quantity from immutable inspection events.
4. In one transaction, increase `inventory_balances.on_hand_units` only by the inspected-good quantity and append one `return` movement with before/after values, unique request ID, and a reference to the inspection event.
5. Keep damaged returns out of saleable stock. If they are physically received, represent them as blocked/quarantined units with a `damage` movement only after validating the intended blocked-stock lifecycle and existing balance invariants. Do not silently add damaged units as available.
6. Keep lost quantities out of inventory; record the loss/claim evidence separately.
7. Change both `seller_create_order_delivery` and `seller_get_delivery_candidates` to calculate eligible dispatch quantity as:
   `original fulfilled_quantity + verified-good return-restock quantity - quantities assigned to non-cancelled deliveries`.
8. Do not exclude `returned` deliveries from assigned quantity merely because their status is returned. Their planned quantity remains assigned until verified inspection outcomes determine what, if anything, becomes eligible again.
9. Delivery creation itself must not decrement stock. Physical stock is already issued by order fulfillment; the return restock is the only later positive movement for returned-good units.

## Concurrency and idempotency implications

- The unique movement key is store-scoped, so the return inspection request and movement must use a deterministic one-to-one request identity. One inspection event with multiple item movements needs distinct deterministic movement request UUIDs or a dedicated movement-reference uniqueness constraint.
- Lock delivery, delivery item, allocation, and balance rows in a documented global order. Multiple inspection events for the same item must serialize before cumulative quantity validation.
- A failed movement insert must roll back the inspection event and eligible-restock ledger update.
- The two delivery-availability paths must use the same source-of-truth expression or shared private helper to prevent candidate/create drift.

## Release boundary

The database has useful primitives but no persisted return-inspection lifecycle. This audit does not authorize a schema change. Production remains **NO-GO** until the lifecycle is implemented in an isolated PostgreSQL environment and validated with transaction rollback, concurrency, idempotency, cross-store substitution and inventory reconciliation tests.


## Permission catalogue gap

The live permission catalogue currently contains delivery management/handoff/view/proof permissions and inventory adjust/view permissions, but no return-inspection or return-restock permission. The current role mapping gives `delivery.handoff` to inventory_manager and warehouse_staff; `inventory.adjust` is mapped to inventory_manager.

Do not silently reuse broad `inventory.adjust` for a return workflow. The isolated design should introduce explicit capabilities, for example:
- `delivery.return.inspect`: record physical return condition and quantities;
- `inventory.return.restock`: authorize/post verified-good units into saleable inventory.

The owner may follow the existing store-owner permission rule. Role grants should be deliberate: warehouse staff may capture inspection evidence, while inventory_manager authorizes the inventory restock posting. If the same person is allowed to do both in a small store, preserve actor attribution and audit the combined action. A two-person approval rule can be configurable later, but must not be implied by the current role catalog.
