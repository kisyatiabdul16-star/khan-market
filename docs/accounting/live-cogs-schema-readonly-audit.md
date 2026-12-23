# Khan Market COGS — Read-only live schema audit

Date: 2026-12-23
Project: Khan Market Supabase project `idkeuyhlzhpqugbpntxk`
Branch: `audit/cogs-control-transfer-isolated`
Access: read-only catalog, table metadata, and function-definition queries only.

## Verified source facts

### Supplier procurement and receipt

- `private.purchase_orders` stores `store_id`, supplier, status and PO currency (default `TZS`).
- `private.purchase_order_items` stores `product_id`, product/unit snapshots, ordered quantity, `unit_price`, and generated `line_total`.
- `private.supplier_goods_receipts` stores PO, destination location, receipt status, idempotency payload, receiving/posting actors and timestamps.
- `private.supplier_goods_receipt_items` stores received, accepted-good, accepted-damaged and rejected quantities, plus damage/rejection reasons.
- Receipt items do **not** store immutable purchase unit cost, functional currency, FX rate/source/time, landed-cost allocation, valuation-policy version, or a FIFO layer reference.
- The live `seller_post_supplier_goods_receipt(uuid,uuid)` definition posts physical quantities only: it increments on-hand for accepted good + damaged, increments blocked for damaged, updates PO received quantities, and inserts quantity-only `receipt` / `damage` movements. It creates no valuation layer or accounting entry.
- Inventory movement request IDs in that function are independently generated UUIDs; receipt-level cost/idempotency links are not represented in the current movement rows.

### Inventory and fulfillment

- `public.inventory_balances` is quantity-only; `available_units` is generated from on-hand, reserved and blocked.
- `public.inventory_movements` stores quantity deltas and before/after balances. It has no unit cost, carrying value, currency or FIFO layer columns.
- `seller_complete_order_with_inventory_fulfillment(bigint,uuid)` locks and decrements on-hand and reserved units, writes a `fulfillment` movement, increments allocation `fulfilled_quantity`, and completes the order. It performs no seller COGS or value-layer operation.
- Delivery items contain planned `quantity`; delivery events/statuses are delivery-header level. The live delivery status RPC records status events, but there is no item-level carrier-accepted quantity/evidence in that flow.

### Seller and platform accounting

- No live seller subledger, seller journal, inventory cost layer, FIFO balance, or COGS table was found in the inspected public/private schemas.
- `public.chart_of_accounts` contains eight system accounts for Khan's platform settlement/commission/payables and processing expense. It is a global catalog, not a store-scoped seller chart.
- `public.journal_entries` has no `store_id`; its source type constraint permits only payment, commission, refund, withdrawal and adjustment.
- `public.post_journal_entry(uuid)` only locks a draft entry and changes status; the journal validation trigger enforces at least two balanced lines. This global journal is not an approved destination for seller COGS.
- `public.stores` has no functional-currency field. No FX-rate or landed-cost allocation table was found in the inspected schema.

## Accounting consequences

1. Supplier receipt cost must be snapshotted at posting time; it cannot safely be reconstructed later from mutable PO data.
2. FIFO layers must be separate from quantity balances/movements. Existing inventory movement rows cannot be treated as cost layers.
3. Seller subledger entries must be store/owner scoped and separate from Khan's global platform journal.
4. Physical fulfillment already deducts stock. The future accounting event must reclassify carrying value to inventory-in-transit, not deduct physical quantity a second time.
5. COGS cannot be recognized from a delivery header status alone. If carrier acceptance is the control-transfer point, item-level accepted quantity and proof must exist; otherwise value remains in transit until the approved customer-receipt evidence.
6. A foreign-currency PO cannot be valued into seller functional currency without an approved functional-currency setting and immutable FX snapshot.
7. Landed costs, discounts, rebates, duties and non-recoverable taxes need an explicit policy and allocation snapshot; none are currently captured by supplier receipt items.

## Recommended V1 boundary for the next isolated implementation

- Keep the existing physical inventory lifecycle unchanged.
- Add immutable receipt valuation snapshots and separate FIFO layers for accepted-good stock; keep accepted-damaged stock in a distinct blocked valuation bucket.
- Make receipt valuation fail closed when functional currency, FX snapshot, landed-cost allocation, or ownership cannot be resolved.
- Implement seller-owned subledger tables and account mappings separately from the platform GL.
- Add item-level carrier custody acceptance evidence before any carrier-acceptance COGS posting.
- Do not auto-post seller COGS to `public.journal_entries`.

## Evidence boundary

This is read-only metadata and function-source evidence, not an adversarial runtime test. No production DDL/DML, row mutation, migration, branch database, or journal posting was executed.

**COGS production gate: NO-GO.** The live schema lacks the immutable cost/value and item-level control-transfer evidence required for accurate seller COGS.
