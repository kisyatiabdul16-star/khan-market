# Public Product Availability RPC — Security Review

**Date:** 2026-12-17  
**Status:** Read-only review — no database changes  
**Project:** `idkeuyhlzhpqugbpntxk`

## Function reviewed

`public.get_public_product_availability(p_product_ids bigint[])`

Returns only:
- `product_id bigint`
- `availability text`

Live definition is `STABLE SECURITY DEFINER`, owned by `postgres`, with `search_path = ''`. All relations are schema-qualified.

## Security controls verified

1. Rejects a NULL input array and returns no rows for an empty array.
2. Rejects more than 100 input elements with SQLSTATE `22023`.
3. Rejects arrays containing NULL product IDs.
4. Deduplicates requested IDs before querying.
5. Returns only products that are not archived and have `is_published = true`.
6. Returns only a coarse availability state: `available`, `out_of_stock`, or `unknown`. It does not return exact stock quantities, store owner, phone, address, or customer/payment information.
7. Uses active, fulfillment-enabled inventory locations and aggregates `available_units`; missing or incomplete inventory rows resolve to `unknown`, not falsely to available.
8. The function uses an empty search path and fully qualified table names, avoiding search-path object substitution.
9. ACL is explicitly limited to `anon`, `authenticated`, `service_role`, and `postgres`; there is no EXECUTE grant to PostgreSQL `PUBLIC`.
10. The underlying `products`, `inventory_locations`, and `inventory_balances` tables have RLS enabled. The function owner bypasses RLS by design, but its output is tightly reduced to public published product IDs and coarse stock state.

## Findings and recommendations

### Low risk / intended public behavior

This appears to be an intentional public storefront helper. Anonymous access is needed if unauthenticated storefront visitors must see stock availability. Revoking `anon` EXECUTE without replacing the storefront path would break public product availability.

### Follow-up improvements

- **Store operating state:** the function checks product publication and eligible inventory locations, but does not check `stores.is_open`. This is not necessarily a security flaw: stock availability and store order acceptance are separate concepts. The UI/order-creation path should independently enforce store open/accepting-orders state. If product availability is intended to mean “currently orderable,” revise the contract explicitly and test closed stores.
- **Abuse/rate limiting:** the 100-ID bound prevents oversized single requests but does not limit repeated calls. Apply rate limiting at the API gateway or application layer if public scraping/traffic abuse becomes material.
- **Observability:** monitor invocation volume and error rates without logging unnecessary user data.
- **Function exposure:** Supabase recommends preferring SECURITY INVOKER and tightly restricting EXECUTE on SECURITY DEFINER functions. This function is an exception justified by the need to read protected inventory and emit a minimal public projection. Keep the explicit role ACL and empty search path; do not widen it to PUBLIC.
- **Regression tests:** cover empty input, 100 IDs, 101 IDs, null elements, duplicate IDs, unpublished/archived products, missing balance rows, multiple fulfillment locations, reserved/blocked stock, and anonymous caller behavior.

## Current live data note

At the time of inspection there was one published, non-archived product. This count is an observation, not a test fixture or a product mutation.

## Conclusion

No immediate authorization bypass or sensitive-data disclosure was identified in this RPC's current implementation. The advisor warning is valid because the function is SECURITY DEFINER and executable by `anon`, but the function is deliberately public, bounded, and returns only a minimal availability projection. Preserve its narrow access contract and verify that the order path independently checks whether the store can accept an order.

## Non-actions

No SQL writes, grants/revokes, product edits, inventory changes, test orders, payment operations, migrations, or Edge Function deployments occurred.
