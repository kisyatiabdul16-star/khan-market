# Delivery tenant-isolation adversarial model checkpoint

## Source-level controls observed

The branch delivery schema carries `store_id` and `order_id` through delivery headers, items, events and proofs. Composite foreign keys scope delivery items to their delivery and order, and scope allocations to the same order/store. The creation RPC resolves the order by both order ID and store ID, checks `delivery.manage`, then resolves each allocation by allocation ID, order ID and store ID. Delivery status RPC resolves the delivery's store before checking `delivery.handoff`.

Private delivery tables have RLS enabled and direct table grants revoked. These controls are meaningful defense-in-depth, but the read/write paths are SECURITY DEFINER and still require runtime cross-tenant tests.

## Added adversarial model

`tests/accounting/test_delivery_tenant_isolation.py` models:
- Store A using Store B's order ID;
- Store A substituting Store B's allocation ID;
- Store B substituting Store A's allocation ID;
- cross-store read by guessed delivery ID;
- missing permission;
- over-fulfilled quantity;
- valid same-store order/allocation.

This is a pure model of the intended invariant. It is **not** a test against PostgreSQL, Supabase auth.uid(), SECURITY DEFINER execution, helper grants, RLS, or the actual RPCs.

## Runtime SQL gates still required

- Execute the real RPCs as authenticated users from two independent stores.
- Attempt cross-store order, allocation, delivery, partner, proof and storage-object ID substitution.
- Verify read RPCs and storage policies cannot leak another store's proof or delivery metadata.
- Test role changes/revocation during request lifetimes and ensure permission checks fail closed.
- Test concurrent create/status/evidence calls and same-key payload mismatch/replay.
- Verify every mutation is scoped by store and order inside the transaction, not merely in client filters.

No production migration or data write was performed. Release remains **NO-GO** until these runtime SQL tests pass.
