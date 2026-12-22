# Delivery SQL Evidence: Item-Level Control Transfer Gap

Date: 2026-12-22
Scope: live read-only schema/function inspection and source review of delivery migrations. No database writes or migrations.

## Existing delivery contract confirmed

The live delivery tables contain:
- `order_deliveries`: delivery status, partner/tracking/driver fields, delivery-level `handed_over_at` and `delivered_at`.
- `order_delivery_items`: allocation reference and planned `quantity` only.
- `order_delivery_events`: append-only status events with request ID, status transition, actor, note/location, and metadata.
- `order_delivery_proofs`: delivery-level recipient, confirmation method, evidence path/reference, delivered timestamp, and recorder. No per-item quantity slices.

## Function behavior confirmed

1. `seller_create_order_delivery` requires `delivery.manage`, requires a completed order, verifies each allocation belongs to the same store/order and is already fulfilled, and prevents assigned delivery quantity from exceeding fulfilled quantity. It creates delivery rows/events but does not update inventory balances or insert inventory movements. This confirms delivery creation does **not** deduct stock a second time.
2. `seller_update_order_delivery_status` requires `delivery.handoff`, validates status transitions, locks the delivery, stores delivery-level `handed_over_at` for carrier handoff, and appends an event. It does not record how many units the carrier actually accepted for each item.
3. `seller_record_order_delivery_proof` requires `delivery.proof.record`, validates proof/evidence metadata, inserts one delivery-level proof, and marks the delivery `delivered`. It does not record per-item good, damaged, missing, refused, or short-delivered quantities.

## COGS consequence

A delivery-level `handed_over` or `delivered` status cannot safely determine item-level control transfer or customer-received good quantity when a shipment is partial, split, damaged, missing, or refused. The existing planned quantity is not acceptance evidence.

The COGS integration therefore needs a separate immutable, idempotent item-evidence record keyed to delivery item/allocation, with:
- carrier-accepted quantity and timestamp/actor/evidence reference for carrier-acceptance terms;
- customer-received-good, damaged, missing, and refused quantities for customer-receipt terms;
- quantity conservation checks against planned delivery quantity;
- permission-checked append-only correction/reversal events, not destructive edits;
- atomic validation and event creation under stable lock order;
- no second inventory deduction at handoff or proof recording.

Returns must continue through the separate return/inspection/reversal lifecycle; a delivery status of `returned` alone is not proof that returned stock has been inspected and made saleable.

## Source-level validation

Six static assertions were executed against the exact branch migration sources in this review: **6/6 PASS**. They verify planned quantity only, fulfilled-allocation bounds, no second inventory deduction, delivery-level handoff event/timestamp, absence of item-level handoff quantity, and absence of per-item proof quantity slices. These are source checks, not live transactional tests.

## Release gate

This is a verified integration gap, not a failure of the existing delivery workflow. Keep production COGS activation blocked until item-level evidence and its concurrency/tenant tests are implemented and verified.
