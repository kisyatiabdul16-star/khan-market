# Returned-delivery allocation capacity audit

## Finding

The isolated branch migrations `supabase/migrations/20261213084500_seller_delivery_creation_rpc.sql` and `supabase/migrations/20261213091000_seller_delivery_candidates_rpc.sql` both calculate assigned quantity using:

```sql
and d.status not in ('cancelled','returned')
```

The status migration `supabase/migrations/20261213085000_seller_delivery_status_rpc.sql` permits a delivery to become `returned` after `delivery_failed` or `out_for_delivery`. However, the delivery workflow does not itself restore inventory or increase `order_item_inventory_allocations.fulfilled_quantity`.

This creates a capacity bypass in both the dispatch-creation guard and the seller's delivery-candidate list: after a parcel is handed to a carrier and later marked returned, its quantity is excluded from the assigned sum. A new delivery can then be created against the same already-fulfilled allocation, and the UI/API can advertise those units as available, even though no return inspection/restock has restored them. The delivery-level `returned` status is not proof that saleable stock is back in inventory.

## Required invariant

- A pre-handoff `cancelled` delivery may release assignment capacity.
- A post-handoff `returned` delivery must continue consuming capacity until a separate, permission-checked return inspection/restock transaction proves the accepted-good quantity and posts the corresponding inventory movement.
- Damaged, missing, refused, or uninspected returned units must not become eligible for another dispatch.
- Re-dispatch eligibility must be bounded by original fulfilled quantity plus explicitly verified, saleable return-restock quantity, less all non-cancelled delivery assignments.
- The return-restock operation must be idempotent, tenant-scoped, append-only/auditable, and must not double-credit inventory or allocation capacity.

## Safe implementation direction

Do not merely remove `returned` from the SQL status exclusion and assume that is sufficient. First design and test the return inspection lifecycle, including partial good/damaged/lost outcomes, inventory movements, allocation-capacity restoration, and concurrency/idempotency. Then change delivery creation's capacity calculation to use an explicit eligible-quantity ledger or equivalent transactionally locked source of truth.

## Verification status

- Source finding: confirmed by reading the branch migration definitions.
- Regression model: pure Python only; it proves the required capacity rule and must not be represented as a live database test.
- Production database: untouched. No migration was applied.
- Release gate: NO-GO for production dispatch COGS and return/re-dispatch accounting until persisted return inspection and verified restock are implemented and adversarial SQL integration tests pass.
