# Return-aware delivery capacity RPC draft review

Date: 2026-12-23
Branch: `audit/cogs-control-transfer-isolated`

## Change authored

`docs/accounting/drafts/return-capacity-rpc-patch.sql` contains a non-deployable SQL draft for both:
- `public.seller_create_order_delivery`
- `public.seller_get_delivery_candidates`

Both call one shared private helper, `private.delivery_allocation_dispatch_capacity`, so candidate display and authoritative creation use the same quantity calculation.

## Correct quantity rule

`greatest(fulfilled_quantity + verified_good_return_quantity - non_cancelled_assigned_quantity, 0)`

- A returned delivery remains in the assigned total.
- Only `good_quantity` from immutable return-inspection records restores dispatch capacity.
- Damaged and lost quantities never restore dispatch capacity.
- Cancelled pre-handoff deliveries release their assignment.
- Delivered and active deliveries remain assigned.
- Creation still locks the allocation row `FOR UPDATE` and performs the authoritative quantity check.
- Return inspection must lock the same allocation row before posting a good-return event. This serializes it with a concurrent dispatch attempt.

## Security properties in draft

- SECURITY DEFINER functions retain an empty search path.
- Store, order and allocation scopes are part of the shared helper's filters.
- Helper execution is revoked from PUBLIC, anon and authenticated; it is intended to be called only from the owner-executed public RPCs.
- Public RPC grants remain authenticated-only, with explicit store permission checks.
- Existing request idempotency and payload-hash behavior is retained in delivery creation.

## Verification status

- Existing return-inspection disposable PostgreSQL suite: PASS on run [51362291009](https://github.com/kisyatiabdul16-star/khan-market/actions/runs/51362291009). This includes return event/movement atomicity, idempotency, over-inspection, permissions, generated balance column, and concurrent inspection.
- SQL-source contract tests: PASS in [51362959674](https://github.com/kisyatiabdul16-star/khan-market/actions/runs/51362959674); the same checks also passed on later commits.
- Exact draft SQL compilation in disposable PostgreSQL: PASS in [51363266981](https://github.com/kisyatiabdul16-star/khan-market/actions/runs/51363266981).
- First end-to-end RPC exercise exposed fixture sequencing/role setup errors; both were corrected by separating the pre-inspection and post-inspection phases and seeding the immutable inspection row as the fixture owner.
- Corrected end-to-end exercise: PASS in [51363570944](https://github.com/kisyatiabdul16-star/khan-market/actions/runs/51363570944). The job completed successfully, including all earlier return-inspection tests, concurrent inspection race test, SQL draft compilation, and both candidate/create RPC behavior checks.
- Verified cases in the exact draft runtime fixture: returned-without-inspection yields zero capacity; create rejects before inspection; two verified-good units restore exactly two units; candidate and create agree; exact available quantity can be created; additional quantity is rejected; cancelled delivery releases assignment; delivered delivery remains assigned.
- The fixture is intentionally minimal and not a full live Supabase schema. This PASS proves the draft against the disposable RPC fixture, not against the complete production schema or live Supabase.

## Blocking prerequisites before this can become a migration

1. Finalize and test the production DDL for `private.order_delivery_return_inspections`, including tenant-scoped foreign keys, indexes, append-only protection, RLS and grants.
2. Add and approve the distinct `delivery.return.inspect` and `inventory.return.restock` permission catalogue keys and role grants.
3. Execute the exact draft against a disposable database built from the relevant live schema, including the real `order_delivery_events`, `order_deliveries`, `order_delivery_items`, `store_delivery_partners`, `orders`, `order_items`, and allocation definitions.
4. Add database-level tests that call both public RPCs: candidate quantity must match creation acceptance/rejection; returned quantity without inspection must be rejected; only verified good quantity may be re-dispatched; concurrent inspection and creation must serialize.
5. Recheck the complete migration chain and rollback/recovery plan.

## Release gate

**Production: NO-GO.** This is an isolated SQL draft plus test contracts only. No Supabase production DDL/DML, migration, seller journal, merge to main, or paid database branch has been created or executed.
