# Seller FIFO and inventory-in-transit subledger prototype review

Date: 2026-12-23
Branch: `audit/cogs-control-transfer-isolated`

## Scope of this prototype

`docs/accounting/drafts/seller-fifo-subledger-prototype.sql` adds an isolated schema/function prototype for:
- store-owned seller accounting profiles (functional currency, FIFO method, ownership mode);
- tenant-scoped seller ledger accounts;
- immutable seller journal entries/lines with balance validation;
- immutable receipt cost layer headers and mutable private layer balances;
- immutable exact FIFO allocation slices;
- in-transit cost allocation balances;
- a permission-checked RPC that takes a completed `order_inventory_operations` fulfillment operation and posts its exact FIFO carrying value to the seller subledger.

The prototype is intentionally not a production migration and is stored under `docs/accounting/drafts/`.

## Accounting behavior

At the existing physical fulfillment step, Khan already decreases physical on-hand and reserved quantities. This prototype does not touch those quantity balances.

Instead, it consumes saleable FIFO cost layers and posts the seller-owned value reclassification:

- Debit `seller_inventory_in_transit`
- Credit `seller_inventory`

It does **not** post COGS yet. COGS remains blocked until item-level carrier/customer control-transfer evidence is implemented and verified. A delivery header status alone is not sufficient.

## FIFO and safety rules

- FIFO order is `received_at`, then stable layer UUID.
- Only `saleable` cost layers are consumed; damaged/quarantine layers are excluded.
- Every cost allocation stores the exact source layer, quantity, allocated value, dispatch operation, allocation, currency and request ID.
- Remaining layer quantity/value cannot be consumed below zero.
- Partial layer value is rounded at the seller profile's currency precision; final consumption of a layer takes the exact residual value, preventing cumulative rounding drift.
- Insufficient layer quantity raises and rolls back every earlier layer update/allocation/journal write in that request.
- Same request + same payload returns the original journal; same key with a changed source is rejected.
- Same fulfillment operation cannot be costed twice under a different request key.
- Seller journal must have at least two lines, positive debit, equal debit/credit, and one currency before status can become posted.
- Posted journal headers/lines, cost layer headers and cost allocation slices are immutable.
- Private tables revoke direct grants from PUBLIC, anon, authenticated and service_role; only the permission-checked RPC is exposed to authenticated callers.

## Required prerequisites before this prototype can be wired to receipt/fulfillment

1. A valued supplier receipt posting RPC must snapshot PO unit price, purchase currency, functional currency, FX source/rate/time, landed-cost allocation and valuation-policy version atomically with the existing quantity receipt post. The current live receipt RPC does not do this.
2. Existing posted receipts without valuation snapshots need an explicit backfill/revaluation process; the prototype must not guess historical cost from mutable PO rows.
3. Seller accounting profile and seller account mappings must be configured and approved per store. Missing/inactive/incompatible mappings fail closed.
4. The existing fulfillment RPC must be wrapped/replaced so physical fulfillment and seller FIFO-to-in-transit posting commit in one transaction. Direct calls to the quantity-only fulfillment RPC must not bypass accounting once the feature is enabled.
5. Item-level carrier acceptance evidence and a separate in-transit-to-COGS posting operation must be built. Returns/damage/loss must reverse exact original cost slices, not rerun current FIFO.
6. FX and landed-cost policy must be approved. The live store table has no functional-currency field; PO currency defaults to TZS, and no FX table was found. Do not silently assume a foreign-currency conversion or zero landed cost.

## Verification boundary

The companion PostgreSQL fixture/tests are being added to the ephemeral CI workflow. They test the FIFO/subledger engine using synthetic receipt layers; they do not yet test atomic creation of those layers from the live supplier receipt RPC, full live schema migration replay, or carrier acceptance/COGS.

**Production: NO-GO.** No live Supabase DDL/DML, migration, seller journal, main-branch merge, or paid branch has been performed.
