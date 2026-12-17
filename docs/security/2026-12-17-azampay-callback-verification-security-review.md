# AzamPay Callback and Payment Verification Edge Function Security Review

**Date:** 2026-12-17  
**Project:** `idkeuyhlzhpqugbpntxk`  
**Scope:** Read-only source review of deployed `azampay-callback` v5 and `verify-payment` v8, tracked source comparison, and read-only inspection of callback-event schema, indexes, grants, and RLS.

## Executive summary

The callback function is a bounded intake-and-storage endpoint, not a payment verifier. It matches callback fields against an existing payment attempt and stores the event with `verification_status = not_verified`. It explicitly does not update payment status, credit wallets, post commission, or create journal entries. This fail-closed separation is an important control.

However, the callback does not cryptographically authenticate AzamPay as the sender. It is deployed with Supabase JWT verification enabled, which means a normal provider-to-provider webhook request without a valid Supabase JWT will be rejected at the gateway. Whether AzamPay can supply such a JWT is not established by the official contract evidence reviewed so far. The current endpoint therefore has an unresolved authentication/availability mismatch and must not be treated as a production-ready provider webhook.

The separate `verify-payment` function is a 503 stub with JWT verification disabled. It performs no verification or settlement. This is currently fail-closed, but it is publicly callable and must remain a no-op until a trusted verification design is implemented.

## Verified deployment and source alignment

| Function | Deployed version | Supabase JWT verification | Tracked source alignment |
|---|---:|---|---|
| `azampay-callback` | 5 | Enabled | Exact source match after removing recovery header |
| `verify-payment` | 8 | Disabled | Exact source match after removing recovery header |

Deployment bundle `ezbr_sha256` metadata was recorded but was not treated as a source-file hash.

## Callback implementation controls present

- Only POST is accepted, apart from OPTIONS.
- Request body is capped at 64 KiB, including streamed-body enforcement.
- JSON root must be an object.
- External reference format is constrained to the Khan Market UUID-style `KM-...` reference.
- Transaction ID, utility reference, status length, and amount are bounded/validated.
- Payment attempt, deployment, provider, payment reference, TZS currency, and exact amount are checked before marking the callback as matched.
- Callback is stored as `not_verified`; matching does not imply verification.
- Duplicate provider transaction IDs are handled through a unique index and duplicate/conflict response path.
- Service-role key is used server-side only and is not returned.
- Sensitive-looking fields are removed from stored callback payloads.
- No payment, order, wallet, commission, or journal mutation occurs in this function.

## Database facts verified

- `public.azampay_callback_events` has RLS enabled (not forced).
- Direct table grants returned only `postgres` and `service_role`; no direct `anon` or `authenticated` table grants were returned.
- The table has a unique partial index on `(provider, provider_transaction_id)` where provider transaction ID is not null.
- Other indexes support lookup by external reference, payment, payment attempt, received time, and transaction ID.
- Event records carry `verification_status`, `processing_status`, payload, and matched payment/attempt references.

## Findings and risks

### 1. Callback sender is not cryptographically authenticated — high

The function accepts callback fields and matches them to payment records, but the reviewed source contains no signature, MAC, certificate, or provider-authentication verification. Matching a known external reference and amount is not proof that AzamPay sent the callback.

**Risk:** a caller able to reach the endpoint and learn/obtain a valid payment reference and amount could submit fabricated callback events. Events remain unverified and do not settle funds, but forged records can pollute the audit trail and may interfere with later processing if downstream code treats matching as trustworthy.

**Recommendation:** implement verification only after AzamPay confirms the exact callback authentication contract, including raw-body/signature format, key distribution/rotation, canonicalization, and replay/timestamp rules. Until then, do not transition any callback to verified and do not settle from callback contents.

### 2. Supabase JWT gateway setting may prevent provider webhook delivery — high operational risk

The deployed callback has `verify_jwt = true`. A provider webhook normally does not possess a Khan Market Supabase user JWT. No reviewed official AzamPay evidence establishes that it can send one.

**Risk:** legitimate server-to-server callbacks may be rejected before the function runs. Turning JWT verification off alone would be unsafe because the handler currently lacks cryptographic provider authentication.

**Recommendation:** keep the current setting until the provider contract and a secure webhook authentication mechanism are confirmed. Then design a dedicated webhook endpoint with provider-authenticated requests, not a customer-session JWT. Do not simply disable JWT verification as a workaround.

### 3. Unique transaction ID can be reserved by an unverified event — medium/high

The callback inserts the provider transaction ID into a table protected by a unique `(provider, provider_transaction_id)` index before cryptographic verification. A later event with the same ID is treated as a duplicate/conflict.

**Risk:** if an attacker can submit a fabricated event using a genuine transaction ID, the unverified event may occupy that unique key and cause a later legitimate callback to be ignored or classified as a conflict. The risk depends on whether the attacker can obtain or predict a real provider transaction ID.

**Recommendation:** do not let unauthenticated/unverified payloads reserve the canonical provider transaction ID namespace. Separate raw callback intake from verified transaction identity, or use a provisional event key until cryptographic verification succeeds. Preserve all attempts in an append-only audit trail.

### 4. Callback has no application-level rate limit — medium

Body size is limited, but the handler can still perform several privileged database reads and an insert for each accepted request.

**Risk:** repeated authenticated requests can consume Edge Function and database resources and create event noise.

**Recommendation:** apply edge/WAF and application-level rate limits, with monitoring and alerting. Rate limiting must not silently discard legitimate provider retries.

### 5. Transaction status is only length-checked — low/medium

The callback checks that `transactionstatus` is non-empty and at most 50 characters, but does not validate it against an official AzamPay status enum.

**Risk:** arbitrary values can enter the audit trail and complicate later processing.

**Recommendation:** after the official contract is confirmed, normalize accepted statuses into a strict internal enum while preserving the raw value as untrusted evidence.

### 6. Payload sanitizer is a best-effort denylist — low/medium

The sanitizer removes several sensitive-looking field names, but it is not a complete PII allowlist. New or differently named provider fields may be stored. The transaction ID is deliberately retained and indexed.

**Recommendation:** prefer an explicit allowlist of fields required for reconciliation, with size/depth limits, and retain raw payload only in a tightly restricted encrypted evidence store if legally and operationally required.

### 7. `verify-payment` is publicly callable but currently a safe 503 stub — low now, high if expanded unsafely

The function has `verify_jwt = false`, but source only returns `PAYMENT_PROVIDER_NOT_CONFIGURED` with HTTP 503. It does not read the request body, call the provider, write to the database, or settle.

**Recommendation:** keep it non-mutating until an explicit trusted caller/authentication model is designed. Before adding behavior, require strict provider allowlisting, server-derived payment references and amounts, cryptographic/provider status verification, idempotency, concurrency protection, and service-role-only settlement.

## Required architecture before enabling payment verification

1. Obtain AzamPay's written callback and transaction-status verification contract.
2. Define a webhook authentication scheme that works for provider-to-server delivery and verifies the exact raw request bytes.
3. Add replay protection and durable event deduplication without allowing unverified payloads to claim canonical provider transaction IDs.
4. Make verification server-to-server and derive expected amount, currency, provider deployment, and payment association from Khan Market records.
5. Only verified provider evidence may call the restricted settlement RPC; callbacks themselves must never credit wallets.
6. Fix and test the known journal source-type constraint incompatibility before any settlement test.
7. Run duplicate, replay, wrong-amount, wrong-currency, wrong-provider, concurrent callback, timeout, and retry tests in sandbox before activation.

## Change and safety record

- No Edge Function source was modified or redeployed.
- No database schema or rows changed.
- No secrets or provider credentials read or changed.
- No payment initiated and no wallet, order, or journal data changed.
- SQL used for schema inspection was read-only.
- No live callback, provider status request, or payment test was sent.
- This is a source/schema review, not a penetration test or runtime certification.
