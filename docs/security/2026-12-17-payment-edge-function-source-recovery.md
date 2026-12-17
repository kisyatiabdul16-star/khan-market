# Payment Edge Function Source Recovery

**Date:** 2026-12-17  
**Branch:** `main`  
**Scope:** Recover active deployed payment Edge Function sources into version control.  
**Safety:** Read-only against Supabase. GitHub source files were added. No Supabase configuration, secrets, database records, provider settings, or deployed functions were changed. No payment was initiated.

## Recovered files

The following active Supabase functions were retrieved through the Supabase Edge Function source endpoint and added to the matching canonical repository paths. Each file begins with a recovery note identifying its deployed version and bundle checksum.

| Function | Deployed version | JWT verification | Repository path |
|---|---:|---|---|
| `azampay-auth` | 7 | enabled | `supabase/functions/azampay-auth/index.ts` |
| `azampay-payment-partners` | 1 | enabled | `supabase/functions/azampay-payment-partners/index.ts` |
| `azampay-callback` | 5 | enabled | `supabase/functions/azampay-callback/index.ts` |
| `verify-payment` | 8 | disabled | `supabase/functions/verify-payment/index.ts` |

The existing `initiate-payment` repository source was also compared with the active deployed version 9 and matched exactly (27,796 source characters). It was not changed.

## Verification

After committing the four recovered files, each path was fetched again from GitHub `main` and confirmed to exist with its recovery note.

| Function | Verified Git blob SHA |
|---|---|
| `azampay-auth` | `6d35f491764ffe8d838c5d1e3fb413a1529edbb8` |
| `azampay-payment-partners` | `37e372fb96564ddb86ab423215821434f205fc2d` |
| `azampay-callback` | `259ba163d634cc6683a088c22539c9c73b6dc5cf` |
| `verify-payment` | `7ac86858e7f16180e8c6196be66a1de4a3cc2947` |

## Important limitations

- These are recovered deployed sources, not the original authored migration history. The recovery comments explicitly preserve that distinction.
- Recovery does not mean the functions are secure or production-ready. In particular, `verify-payment` remains a 503 stub and the AzamPay callback still records unverified events without settlement.
- The callback currently has JWT verification enabled. Do not disable it until a provider-authenticated callback contract and cryptographic verification are implemented and tested.
- The deployed `azampay-payment-partners` function has been restored to source control but has not been independently security-reviewed in this task.
- No PayIn adapter or PayIn callback was implemented in this recovery step.
- No function was deployed or redeployed.

## Next safe engineering steps

1. Review recovered source line-by-line and compare provider-facing behavior with official AzamPay documentation.
2. Resolve the journal `source_type` constraint mismatch through a proper reviewed migration before any settlement tests.
3. Design provider-specific callback verification and idempotent event storage.
4. Implement PayIn only after confirming its sandbox API contract and credentials through its official onboarding process.
5. Run isolated sandbox tests for signatures, replay, duplicates, amount mismatches, timeouts, retries, and settlement idempotency.
6. Deploy only after review, test evidence, and an explicit release decision.

## Supabase platform note

Supabase's December 14, 2026 changelog adds `source_sha256` metadata for source-level comparison and skips unchanged Edge Function deployments. Bundle `ezbr_sha256` is not equivalent to source SHA-256. Future source/deployment comparisons should use `source_sha256` when available.
