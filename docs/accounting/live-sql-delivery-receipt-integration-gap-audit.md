# Live SQL integration gap audit — delivery evidence and receipt valuation

**Inspection mode:** read-only Supabase catalog and function-definition queries against the existing project. No rows were inserted/updated/deleted. No DDL or migration was run.

## 1. Delivery lifecycle: verified live behavior

### Existing warehouse fulfillment
**public.seller_complete_order_with_inventory_fulfillment(p_order_id bigint, p_request_id uuid)**

The live function:
- Requires an authenticated actor and orders.manage.
- Locks the order and uses an advisory transaction lock for the request.
- Checks fulfillment tasks are ready for dispatch.
- Locks each allocation and inventory balance.
- Decreases on_hand_units and reserved_units.
- Writes an append-only inventory_movements row of type fulfillment.
- Increments allocation fulfilled_quantity.
- Marks the order completed in the same transaction.

**Integration invariant:** this is the physical stock issue. No carrier handoff, proof, or COGS-recognition step may deduct on-hand stock a second time.

### Delivery creation
**public.seller_create_order_delivery(p_store_id, p_order_id, p_items, p_request_id, ...)**

The live function:
- Requires delivery.manage.
- Only accepts completed orders.
- Checks each delivery item references a fulfilled allocation.
- Prevents assigned delivery quantities from exceeding fulfilled quantity.
- Persists delivery items with allocation_id and planned quantity.
- Uses an advisory lock and payload fingerprint for idempotency.

### Carrier handoff/status
**public.seller_update_order_delivery_status(p_delivery_id, p_new_status, p_request_id, ...)**

The live function allows status transitions such as handed_over, in_transit, out_for_delivery, delivery_failed, returned, and cancelled. On handed_over, it records handed_over_at and a delivery-level event with actor, note, location label and payload hash.

**Gap:** there is no per-delivery-item accepted quantity in the inspected order_delivery_items schema. A delivery-level handoff event plus timestamp does not prove which quantity of each item entered custody or whether the carrier accepted exceptions.

### Customer proof
**public.seller_record_order_delivery_proof(p_delivery_id, p_request_id, ...)**

The live function validates recipient/proof fields and, for photo/signature, checks the object path, bucket, file size and MIME type. It inserts a delivery-level proof and changes the delivery status to delivered.

**Gap:** private.order_delivery_proofs stores recipient, confirmation method, evidence path/reference, witness fields and timestamp, but no item-level quantities for good, damaged, missing or refused goods. It does not establish the quantity split needed for seller COGS and loss accounting.

## 2. Delivery evidence schema observed

- private.order_deliveries: delivery status, partner, tracking, handed_over_at, delivered_at.
- private.order_delivery_items: delivery_id, order_id, store_id, allocation_id, quantity.
- private.order_delivery_events: request ID, event type, from/to status, note, location label, actor and metadata.
- private.order_delivery_proofs: recipient, relationship, confirmation method, evidence object path/reference, delivered timestamp, recorder and witness fields.

No inspected delivery table has a persisted per-item quantity split for carrier accepted, customer good, customer damaged, customer missing/lost or refused quantities.

## 3. Supplier receipt and cost-layer evidence

Observed procurement data:
- private.purchase_orders.currency
- private.purchase_order_items.unit_price, line_total, ordered quantity and received-good/damaged counters
- private.supplier_goods_receipts request/payload, status, received/posted/cancelled actor and timestamps
- private.supplier_goods_receipt_items received, accepted-good, accepted-damaged and rejected quantities plus reasons

**Gap:** receipt-item rows do not persist acquisition unit cost, landed-cost allocation, FX rate/source/time, tax/duty/freight allocation or immutable FIFO cost-layer ID. PO unit price exists, but that is not sufficient proof of final landed unit cost or a receipt-time valuation snapshot.

The posting function updates inventory quantities and movement records; the existing movement ledger is quantity-based. Damaged accepted units are blocked separately from good stock, but the receipt valuation/impairment policy is not yet persisted.

## 4. Pure model test addition

8/8 tests PASS:
- full delivery and partial handoff
- customer good/damaged/missing split
- reject customer outcomes exceeding carrier custody
- fail closed on unresolved accepted quantities
- reject negative, non-integer and zero planned quantities
- reject unknown control-transfer policy

These tests specify the desired contract only; they do not prove live SQL implementation.

## 5. Required integration design before implementation

1. Add an immutable item-level custody evidence record keyed by delivery item and event/request, with carrier-accepted quantity and evidence provenance.
2. Add an immutable customer outcome record per delivery item with good, damaged, missing/lost and refused quantities, recipient/actor/time and proof reference.
3. Enforce quantity conservation:
   - carrier accepted <= planned delivery quantity;
   - customer outcome quantities sum exactly to carrier accepted quantity when the outcome is finalized;
   - unresolved quantity remains in transit / exception state and is not silently recognized.
4. Snapshot the seller's control-transfer policy on the sale or fulfillment allocation. Carrier acceptance and customer receipt must be separate policy paths.
5. COGS recognition consumes the original FIFO cost slices only; it must not issue stock again. Under carrier-acceptance terms, recognize the quantity verified into carrier custody at that control-transfer point; subsequent carrier damage/loss is a separate exception/claim path. Under customer-receipt terms, only verified good customer-received units enter sales COGS; damaged and missing quantities remain separate damage/loss exceptions.
6. Create immutable receipt cost layers from accepted-good quantities with a documented landed-cost allocation, currency and FX snapshot. Damaged units need a separate blocked/valuation path.
7. Add SQL-level tests for row locks, concurrent duplicate evidence, tenant isolation, rollback and unique source/idempotency keys before any production rollout.

## 6. Gate

**Delivery quantity evidence: NOT IMPLEMENTED.**
**Receipt cost layers: NOT IMPLEMENTED.**
**Live seller COGS posting: NOT IMPLEMENTED.**
**Production change: NOT AUTHORIZED / NONE MADE.**

The correct release decision remains **NO-GO** for automated seller COGS activation.


## 7. Read-only security metadata check

Catalog inspection confirmed:
- All six inspected fulfillment, delivery and supplier-receipt RPCs are SECURITY DEFINER and owned by postgres.
- Their EXECUTE ACL includes authenticated and service_role. This means authorization depends on the function's internal permission checks; the function grant alone is not tenant authorization.
- The inspected functions contain explicit checks for orders.manage, delivery.manage, delivery.handoff, delivery.proof.record, goods_receipt.receive and goods_receipt.post as applicable.
- RLS is enabled on all six inspected private delivery/receipt tables.
- No policies were returned by pg_policies for those six private tables. Direct authenticated table access therefore appears intentionally closed; trusted SECURITY DEFINER functions are the access path.

**Security gate:** metadata review is not a penetration test. Still required: verify effective grants for anon/authenticated/service_role, test cross-store UUID substitution against every RPC, test that seller A cannot read seller B receipt/proof data through all exposed functions, and verify SECURITY DEFINER owner/search_path assumptions and helper function privileges. RLS not forced means table-owner SECURITY DEFINER code bypasses RLS, so every RPC must enforce tenant and permission boundaries itself.
