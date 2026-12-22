# Recovered Procurement SQL: COGS Integration Findings

Date: 2026-12-22
Scope: read-only live catalog/function inspection plus exact migration-source recovery from this branch. No database writes, migrations, branch databases, or production changes were made.

## Source recovery result

The previously missing procurement migration sources are present in the isolated GitHub branch:
- `supabase/migrations/20261213160000_procurement_supplier_po_foundation.sql`
- `supabase/migrations/20261213170000_supplier_goods_receipt_inventory_posting.sql`
- `supabase/migrations/20261213171000_procurement_detail_reads_and_receipt_cancellation.sql`
- `supabase/migrations/20261216210000_block_cancelled_supplier_receipt_posting.sql`

The live Supabase migration history contains the corresponding versions under different migration names/timestamps:
- `20261213103548_procurement_supplier_po_foundation`
- `20261213104010_supplier_goods_receipt_inventory_posting`
- `20261213104212_procurement_detail_reads_and_receipt_cancellation`
- `20261216193547_block_cancelled_supplier_receipt_posting`

The source was recovered from GitHub and compared conceptually against live function definitions returned by `pg_get_functiondef`; this is not a byte-for-byte migration-history verification.

## Verified existing procurement model

- Purchase orders store currency and line-level `unit_price` / generated `line_total`.
- Receipt records store PO, destination location, request payload, receipt reference, notes, receiving actor/time, and posting actor/time.
- Receipt items store received, accepted-good, accepted-damaged, rejected quantities and damage/rejection reasons.
- The receipt-post RPC adds accepted-good + accepted-damaged quantities to on-hand; damaged quantity is also added to blocked stock.
- Supplier receipt posting and inventory updates happen in one database transaction through the SECURITY DEFINER RPC.
- Posted receipt headers/items are protected by an immutability trigger in the source migration; cancelled receipts are explicitly rejected by the later posting function before stock/PO side effects.
- The receipt post function uses an advisory idempotency lock, locks PO then receipt, checks same-key replay, and locks PO lines and inventory balances.

## COGS-critical gaps confirmed from exact SQL

1. **No immutable cost snapshot on receipt lines.** The PO has a unit price, but receipt items do not persist accepted-good unit acquisition cost, currency/FX snapshot, landed-cost allocation, or valuation-policy version.
2. **No FIFO cost layers or consumption allocations.** The receipt-post function updates quantity balances and quantity movements only. It does not create a cost layer, FIFO layer balance, or immutable layer-consumption record.
3. **Receipt quantity and value are not tied together.** A later change to valuation logic would have to infer historic receipt cost from PO data instead of relying on an immutable receipt valuation snapshot.
4. **Damaged quantity is physically blocked, not financially valued.** The current function adds accepted-damaged quantity to on-hand and blocked units and records a damage movement, but no separate inventory-damage value or supplier-claim value is posted.
5. **No supplier subledger posting exists in this lifecycle.** The receipt function does not post supplier payable, seller inventory, or seller journal entries. It must not be extended by posting seller COGS to the platform-owned global journal.

## Tenant/security findings from live catalog

- `private.store_has_permission(uuid,text)` is SECURITY DEFINER with an empty search_path. It returns false for a null auth user, null store/permission, and inactive permission keys. It grants the store owner access or checks an active `store_members` row joined to the role-permission catalog.
- The inspected procurement and receipt RPCs are SECURITY DEFINER with an empty search_path and call the store permission helper after resolving the store from the target PO/receipt or validating the supplied store.
- Private procurement/receipt tables are RLS-enabled and direct table grants are revoked; the intended access path is permission-checked RPCs.
- This is positive source-level evidence, **not** a successful adversarial cross-tenant runtime test. A two-tenant authenticated test is still required to prove all public read and write RPCs reject foreign IDs and unauthorized roles.

## Release consequence

The recovered source narrows the unknowns but does not close the COGS gate. The exact missing implementation is now well-defined: immutable receipt valuation snapshots, FIFO cost-layer creation/consumption, seller-owned subledger posting, item-level delivery/control-transfer evidence, and tenant/concurrency integration tests.

**Decision remains NO-GO for production COGS activation.** This is not a verdict on Khan Digital or the existing procurement/inventory workflow. It means the new accounting feature must not post until its value trail and tenant-safety tests exist.

## Validation boundary

This report is based on read-only catalog queries and source review. No production rows or schema were modified. Existing isolated model test results remain 94/94 PASS; they do not constitute live SQL integration tests.

## Additional live RPC metadata check (2026-12-22)

A read-only catalog aggregation inspected all 13 public procurement/receipt RPCs in this scope. Result: **13/13 SECURITY DEFINER**, **13/13 empty search_path**, **13/13 authenticated EXECUTE**, and **13/13 call the store permission helper**. This verifies the intended permission-check pattern is present in each inspected function definition; it does not prove adversarial cross-store runtime behavior or absence of information side channels.
