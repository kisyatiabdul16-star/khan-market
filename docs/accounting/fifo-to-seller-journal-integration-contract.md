# FIFO Cost Layers → Seller Subledger Journal Integration Contract

**Date:** 2026-12-22  
**Status:** isolated design + pure-model tests only  
**Branch:** `audit/cogs-control-transfer-isolated`  
**Production impact:** none; no migration, schema change, or production data write.

## 1. Purpose and boundary

This contract connects the existing quantity-only inventory/fulfillment lifecycle to the proposed receipt valuation layers and seller-owned accounting book. It does not authorize implementation against the live database.

The integration must keep three separate events separate:

1. **Warehouse fulfillment / stock issue:** existing fulfillment RPC already decreases physical on-hand and reserved quantity. Do not deduct it again.
2. **Carrier custody / delivery evidence:** record custody and item-level accepted, damaged, lost, or still-in-transit quantities. A delivery status alone is not accounting evidence.
3. **Contractual control transfer:** only the quantity proven to have transferred under the seller's immutable contract policy becomes sales COGS. Until then, carrying value remains inventory-in-transit.

The seller subledger remains separate from Khan's platform GL. The existing global platform journal has no store attribution and is not an approved destination for seller product COGS.

## 2. Required source envelope

A trusted server-side posting command must resolve (not trust from the browser):

- `store_id`, inventory owner/merchant party, and source dispatch ID;
- delivery item and inventory allocation IDs;
- immutable contract/control-transfer policy snapshot and its effective date;
- evidence reference and verifier for each item-level outcome quantity;
- recognized control-transfer quantity, plus disjoint damaged, lost, returned-to-seller, and still-in-transit quantities;
- functional currency, valuation policy version, and deterministic idempotency key;
- canonical request payload hash.

The source dispatch, allocation, owner, cost layers, and account mappings must all resolve inside the same tenant/ownership boundary. Unknown ownership or unverifiable evidence blocks posting.

## 3. Quantity and value conservation

For each dispatch item, enforce a disjoint outcome partition:

`dispatched = control_transferred + damaged + lost + returned_to_seller + still_in_transit`

The exact set of outcome buckets must be finalized against the operational delivery model before SQL. No unit may appear in two final buckets. A partial delivery may post only its verified transferred slice; remaining quantity stays in transit.

For each FIFO layer:

- `remaining_qty >= 0` and `remaining_value >= 0`;
- cumulative consumed quantity/value cannot exceed the immutable receipt layer;
- only accepted-good receipt quantity enters saleable FIFO;
- accepted-damaged stock remains blocked and separately valued until verified reclassification;
- rejected receipt quantity creates no inventory layer.

For each recognized dispatch item:

- FIFO allocation quantity equals the control-transferred quantity;
- FIFO allocated value equals the COGS journal amount in functional currency;
- damage/loss quantities and values are excluded from sales COGS;
- no second physical stock decrement is performed at carrier handoff or customer receipt.

FIFO allocation must lock eligible layers in deterministic order (receipt timestamp, stable layer ID as tie-breaker), then lock/update source dispatch/allocation rows in a documented global order to avoid deadlocks. Concurrent dispatches must not consume the same layer units.

## 4. Seller subledger posting envelope

After the evidence and quantity checks pass, the trusted transaction posts seller-owned entries only. Illustrative entries (not yet an approved chart or posting policy):

| Event | Debit | Credit |
|---|---|---|
| Warehouse stock issue before control transfer | Seller inventory in transit | Seller inventory |
| Control transfer for recognized quantity | Seller COGS | Seller inventory in transit |
| Pre-transfer damage/loss | Seller damage/loss expense or eligible claim asset | Seller inventory / inventory in transit |
| Accepted recoverable return | Seller sales returns / return clearing, plus exact COGS reversal | Original revenue/clearing and original COGS account as applicable |
| Blocked-to-saleable quality reclassification | Saleable inventory | Blocked/quarantine inventory |

The return path must not restore saleable stock automatically. Returned goods enter quarantine/blocked inventory until inspection. The reversal value must reference the original consumed FIFO slices; it must not re-run current FIFO and pick today's layers.

A carrier claim receivable is recognized only when the seller's policy and evidence meet the recognition criteria. Otherwise retain a loss expense/claim-pending state; do not create an unsupported receivable.

## 5. Reconciliation bridge to Khan platform seller payable

Seller gross product revenue and seller COGS belong to the seller book. Khan's platform journal records its own settlement liability and fees. They must be linked by stable source/payment/settlement references, not mixed into one journal.

Illustrative bridge if the approved policy is gross seller revenue with Khan commission as a separate seller expense:

- Seller sale: Dr marketplace clearing / settlement receivable; Cr seller gross sales revenue.
- Khan commission: Dr seller commission expense; Cr marketplace clearing / settlement receivable.
- Seller net receivable must equal the platform seller-payable amount for the same settlement scope, after explicitly modeled refunds, delivery fees, payment fees, reserves, and adjustments.

The equality is a reconciliation invariant, not permission to post the same revenue or commission twice. If the platform seller-payable figure is net of additional deductions, those deductions must be separately represented in the bridge. Never manufacture a balancing line to force equality.

## 6. Idempotency, atomicity, and correction

The future database transaction must:

1. derive and authorize tenant and inventory owner server-side;
2. lock source and eligible FIFO layers in deterministic order;
3. validate evidence, quantity partition, currency, and cost-layer availability;
4. allocate exact FIFO slices and persist immutable slice references;
5. resolve effective-dated seller account mappings and snapshot mapping/account IDs;
6. insert seller journal header/lines, source links, allocation links, and accounting state atomically;
7. commit only if all quantity, value, journal-balance, and tenant invariants pass.

Same idempotency key + same canonical payload returns the original result. Same key + different payload is rejected. Any failure rolls back all writes. Posted entries and original FIFO allocations are immutable; corrections use linked reversal entries.

## 7. Minimum integration verification matrix

Before release, test on an already-available, approved non-production environment:

- concurrent dispatches competing for the final units of one FIFO layer;
- partial transfer and repeated delivery evidence;
- exact replay and same-key/different-payload rejection;
- insufficient FIFO quantity and negative/zero/invalid cost fail-closed;
- journal debit/credit equality and source uniqueness;
- rollback after each intermediate write failure;
- item-level damage/loss not included in COGS;
- accepted return reverses exact original layer slices and quarantines stock;
- damaged-to-good reclassification moves value without inventing quantity;
- cross-store RLS and RPC authorization, including supplier-cost privacy;
- seller net receivable reconciliation to platform seller payable after all deductions;
- multi-currency FX snapshot and deterministic rounding.

The pure Python tests do not satisfy this matrix. No free isolated Supabase branch is currently available; a paid branch was declined. Do not create one or incur compute cost.

## 8. Isolated model test result

`tests/accounting/test_fifo_to_seller_journal_contract.py` covers ten model cases:

1. FIFO consumes oldest eligible layer first.
2. Allocated slice values sum to dispatch COGS.
3. Damage/loss are excluded from the recognized sale quantity passed to FIFO.
4. Insufficient FIFO quantity fails closed.
5. Negative quantity/cost fails closed.
6. Illustrative COGS journal balances and credits inventory-in-transit.
7. Zero-value journal is rejected.
8. Reversal references the exact original cost slices.
9. Seller net receivable reconciles to platform seller payable in the simple gross-sale/commission example.
10. Commission greater than gross sale is rejected.

**Local result: 10/10 PASS.** This is a pure in-memory Python model, not PostgreSQL, Supabase RPC, concurrency, RLS, or journal integration evidence.

## 9. Release gate

- Design contract: **COMPLETED**
- Isolated FIFO-to-journal model: **10/10 PASS**
- Existing isolated model suite before this addition: **52/52 PASS**
- Combined isolated model checks: **62/62 PASS** (separately executed suites; not a DB integration suite)
- Live schema/RPC integration: **NOT IMPLEMENTED**
- SQL migration / production write: **NOT AUTHORIZED / NONE APPLIED**
- Production readiness: **NO** until the open accounting policies and database integration matrix are approved and tested.
