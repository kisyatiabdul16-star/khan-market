# Khan Market — Proposed Data Contract for Per-Dispatch COGS

**Status:** design only; no SQL migration applied  
**Compatibility rule:** extend the existing inventory, delivery, and journal flows; do not create a parallel order or payment engine.

## 1. Design constraints from the live system

- Inventory is quantity-based in `inventory_balances` and append-only in `inventory_movements`.
- Fulfillment currently reduces on-hand and reservation quantities before a delivery record is created.
- Delivery items point to order allocation IDs and planned quantities; status events are delivery-level.
- Supplier PO lines retain purchase unit price and currency, but supplier receipt posting currently records accepted quantities without persisting a cost layer.
- The existing chart of accounts is global. Existing journal entries do not have a store_id and their source_type constraint is limited to marketplace settlement categories.
- Therefore no per-dispatch accounting write can safely be attached to the current journal until tenant attribution and account mapping are addressed.

## 2. Proposed minimum data contracts

These are logical contracts, not a command to create tables now.

### A. Receipt cost layer

One immutable cost layer per posted supplier receipt item and accepted-good quantity slice.

Required attributes:
- layer_id, store_id, product_id, location_id;
- source_receipt_id and source_receipt_item_id;
- received_good_quantity and remaining_quantity;
- purchase_currency, purchase_unit_price;
- landed_cost_amount and landed_cost_currency;
- functional_currency and functional_unit_cost;
- FX rate/source/time when conversion is required;
- valuation_method and sequence (FIFO sequence);
- created_at and source evidence.

Rules:
- Accepted damaged quantity is not available for saleable FIFO allocation unless a later verified repair/reclassification event explicitly makes it saleable.
- Receipt cancellation must reverse/close the layer with a linked immutable reversal, never edit a posted layer.
- Purchase order price alone is not the final carrying cost until freight, tax, discount, duties, and FX policy are defined.

### B. Dispatch cost allocation

One immutable allocation slice for each dispatch item consuming a cost layer.

Required attributes:
- allocation_id, store_id, dispatch_id, delivery_id, delivery_item_id;
- order_id, order_item_id, inventory_allocation_id;
- cost_layer_id, product_id, quantity;
- functional_unit_cost, total_functional_cost, currency;
- allocation_sequence, request_id/idempotency key, created_at.

Rules:
- Allocation must lock eligible layers in deterministic FIFO order within store/product/location.
- A dispatch can consume multiple layers; a layer can feed multiple dispatches.
- Allocated quantity cannot exceed layer remaining quantity.
- Cost allocation and layer decrement must commit atomically.
- Dispatch retry with identical canonical payload replays the same allocation; changed payload is rejected.

### C. Delivery outcome quantity slices

One immutable outcome event per delivery item and quantity slice.

Required attributes:
- outcome_id, store_id, delivery_id, delivery_item_id, allocation_id;
- outcome_type: accepted_by_carrier, delivered_good, damaged, lost, failed, returned_good, returned_damaged;
- quantity, occurred_at, evidence/proof reference, actor/source, request_id;
- contract_policy_snapshot_id and idempotency payload hash.

Rules:
- For each dispatch item, total quantity across mutually exclusive terminal outcomes plus still-in-transit quantity must never exceed dispatched quantity.
- A delivery-level status is a workflow label only; accounting uses quantity outcomes plus the snapshotted control-transfer policy.
- Duplicate event key/payload replays; changed payload is rejected.
- Partial delivery and mixed good/damaged/lost quantities are supported without forcing an entire delivery to one status.

### D. Control-transfer policy snapshot

Persist the policy selected for the sale before dispatch:
- transfer trigger: carrier_acceptance or customer_receipt;
- policy version and effective date;
- evidence requirement;
- contract/order reference and immutable snapshot.

Do not infer this policy from partner status, payment success, or a generic delivered label.

### E. Seller journal attribution

Preferred path to evaluate before implementation:
- retain the existing chart of accounts as the account catalog;
- add explicit store attribution to accounting entries (nullable only for genuinely platform-level entries) and supported source types for inventory transfer, COGS, sales revenue, delivery loss, and reversals;
- enforce that seller-scoped posting routines verify store permissions and that source references belong to the same store;
- preserve the existing balanced-journal validation and append-only posted-entry controls;
- define whether sales revenue is seller gross revenue or platform marketplace revenue. Never reuse the marketplace commission revenue account for seller product revenue.

If adding tenant attribution to the current journal is incompatible with its intended platform-only purpose, stop and design a controlled seller subledger boundary first. Do not silently mix seller and platform books.

## 3. Accounting posting matrix

| Event | Inventory movement / valuation | Accounting treatment |
|---|---|---|
| Supplier receipt accepted good | Add quantity and create FIFO cost layer | Debit Inventory; credit supplier clearing/payable only when the supplier accounting policy supports it |
| Fulfillment currently reduces on-hand | Preserve existing quantity behavior; link its movement to later dispatch | No second inventory quantity deduction |
| Carrier handoff, customer-receipt terms | Transfer carrying value from sellable inventory to Inventory in Transit | Dr Inventory in Transit / Cr Inventory |
| Carrier handoff, carrier-acceptance terms | Dispatch slice reaches control-transfer trigger | Dr COGS / Cr Inventory; recognize seller revenue under the separate revenue policy |
| Verified customer receipt | Transfer eligible in-transit slice to COGS | Dr COGS / Cr Inventory in Transit; recognize seller revenue under the separate revenue policy |
| Confirmed damage/loss before control transfer | Remove affected quantity/value from transit | Dr Delivery Loss or Carrier Claim Receivable / Cr Inventory in Transit |
| Verified returned goods before control transfer | Return original layer cost to the appropriate inventory location | Reverse transit classification; restore original cost layer without creating a new cost |
| Return after control transfer | Credit note/return event | Reverse eligible revenue and COGS; restore inventory only after physical receipt and quality decision |

**Important:** the exact debit/credit accounts and supplier-side journal treatment depend on the seller accounting model, tax policy, and platform contractual role. The table is a mapping proposal, not an authorization to post.

## 4. Required atomicity and invariants

- One transaction owns the dispatch event, cost-layer allocation, layer balance decrement, reference to the existing fulfillment movement, and any accounting entries.
- Control-transfer posting, outcome consumption, in-transit value decrement, revenue/COGS journal references, and event idempotency commit or roll back together.
- All quantity and value balances reconcile by store, product, location, currency, dispatch, and cost layer.
- Journal debits equal credits per entry and currency.
- No cost layer or posted journal line is edited; corrections use linked reversal events.
- Tenant boundaries are checked on every foreign-key path and every SECURITY DEFINER routine uses a fixed search_path and explicit authorization.
- Row locks use a documented, consistent order to prevent deadlocks.
- All arithmetic uses fixed-precision numeric and explicit currency rounding policy.

## 5. Implementation order

1. Confirm seller accounting ownership and valuation policy (FIFO, landed cost, functional currency).
2. Add cost capture to supplier receipt posting in a migration draft only.
3. Add read-only valuation reconciliation queries and tests.
4. Add dispatch cost allocation against existing delivery item/allocation references.
5. Add quantity-sliced delivery outcomes and contract policy snapshots.
6. Resolve seller journal attribution and account mapping.
7. Implement atomic posting RPCs and security/concurrency tests.
8. Only after isolated integration tests pass, request explicit authorization for any production migration.

## 6. Current decision

**No production change. No migration executed. No new paid database.**  
This data contract is a proposed next-step blueprint; implementation remains blocked until valuation, seller accounting ownership, and current fulfillment-to-handoff semantics are confirmed.
