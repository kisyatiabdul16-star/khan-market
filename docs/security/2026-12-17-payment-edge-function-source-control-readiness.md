# Payment Edge Function Source-Control Readiness Review

**Date:** 2026-12-17  
**Scope:** Compare deployed payment-related Supabase Edge Functions with the payment function source files present on GitHub `main`. Read-only review.  
**Safety:** No credentials or secret values accessed; no database/configuration changes; no Edge Function deployed; no payment initiated.

## Findings

### Deployed functions inspected

The connected Supabase project reports these payment-related functions as active:

- `initiate-payment` — ACTIVE, version 9, JWT verification enabled.
- `verify-payment` — ACTIVE, version 8, JWT verification disabled.
- `azampay-callback` — ACTIVE, version 5, JWT verification enabled.

The deployed source for `initiate-payment` was retrieved and reviewed. It authenticates the customer, derives order amount and delivery charge server-side, creates an idempotent attempt, resolves the provider through `route_payment_provider`, and currently rejects any provider other than `azampay` with `PROVIDER_ADAPTER_NOT_READY`.

The deployed `verify-payment` function remains a 503 stub. The deployed `azampay-callback` stores callbacks as unverified and does not settle payments.

### GitHub main source inventory

The `supabase/functions` directory on GitHub `main` currently contains only:

- `supabase/functions/initiate-payment/`

The following expected source paths are not present on `main`:

- `supabase/functions/verify-payment/index.ts`
- `supabase/functions/azampay-callback/index.ts`

No PayIn callback function source exists on `main`.

This means the deployed payment Edge Functions are not fully reproducible from the repository. A production function can be active in Supabase while its source is unavailable in the version-controlled project.

## Impact

1. A future change to payment verification or callbacks cannot be safely reviewed, tested, reproduced, or rolled back from GitHub source alone.
2. Implementing PayIn only in the deployed function would deepen source drift.
3. Deploying a replacement verifier or callback before recovering and reviewing current deployed sources could accidentally remove existing safeguards.
4. The PayIn adapter must not be activated until both checkout and callback/status-verification source are committed, reviewed, and sandbox-tested.

## Required next steps

1. Recover the complete deployed source files for `verify-payment` and `azampay-callback` into their canonical GitHub paths, clearly labelling any recovered source as reconstructed from the live deployment rather than original authored source.
2. Compare repository source with deployed source and record hashes/versions.
3. Add the PayIn adapter to the tracked `initiate-payment` source only after PayIn confirms endpoint path composition and provides sandbox onboarding.
4. Add a separate PayIn webhook endpoint that verifies HMAC over the exact raw request bytes, enforces timestamp/replay controls, durably records events, and never directly credits wallets.
5. Add provider status lookup/reconciliation and invoke the existing guarded settlement path only after exact provider/order/payment/reference/amount/currency checks.
6. Repair the known journal `source_type` constraint mismatch through a reviewed migration before any settlement test.
7. Run isolated sandbox tests, then verify deployed versions and source hashes.

## Conclusion

The PayIn adapter is not the only remaining blocker. Payment Edge Function source control must be brought back into alignment first. This review is read-only and makes no claim that the live payment flow is production-ready.
