# AzamPay Callback and Payment Provider Security Review — 2026-12-17

## Scope and method

Read-only review of the deployed Supabase Edge Functions:
- `azampay-callback` — ACTIVE, version 5, `verify_jwt=true`
- `initiate-payment` — ACTIVE, version 9, `verify_jwt=true`
- `azampay-auth` — ACTIVE, version 7, `verify_jwt=true`
- `verify-payment` — ACTIVE, version 8, `verify_jwt=false`

Also inspected the live schemas, constraints, and indexes for `azampay_callback_events`, `payment_attempts`, and `payments`. No production rows, secrets, settings, functions, grants, or schema were changed.

## Executive summary

The current design correctly separates callback receipt from payment verification and settlement: `azampay-callback` does not update payment status, credit seller wallet, calculate commission, or post journals. The deployed `verify-payment` function is currently a safe 503 stub and cannot settle anything.

However, the current callback endpoint has two integration/security blockers and one event-poisoning risk that must be addressed before enabling live payment collection.

## Findings

### P0 — Callback endpoint requires a Supabase JWT

The deployed `azampay-callback` Edge Function has platform `verify_jwt=true`. A third-party provider webhook normally does not possess a Khan Market Supabase user JWT. Unless AzamPay is explicitly configured to attach a valid Supabase JWT (not established by this audit), the provider callback will be rejected at the Edge gateway before the handler runs.

**Required design:** the provider callback endpoint may be configured with `verify_jwt=false` only after the handler itself verifies AzamPay's cryptographic signature before trusting or recording the event. Do not simply disable JWT verification on the current unverified handler.

### P0 — Callback handler accepts and persists unverified claims

The current handler parses callback JSON, checks required fields and amount shape, matches `externalreference` to a payment attempt, and compares the callback amount to the stored payment amount. It then stores the event with `verification_status='not_verified'`.

The code explicitly does not settle the payment. This is an important boundary and must remain.

However, matching a callback reference and amount is not proof that the callback came from AzamPay. A caller who can reach the endpoint can submit a fabricated transaction status and transaction ID. Such events must never be treated as provider evidence until a valid signature (or an independent provider status query authenticated with server credentials) confirms them.

### P1 — Unverified callback can reserve a provider transaction ID

The table has a partial unique index on `(provider, provider_transaction_id)`. The callback handler inserts the event before any cryptographic verification. On a duplicate-key error it returns “duplicate callback safely ignored” if the external reference matches, without checking whether the incoming payload is identical or whether the existing event is verified.

This creates an event-poisoning / denial-of-service risk: a forged callback that claims a transaction ID and matching external reference can occupy the unique key before the genuine provider event arrives. The genuine callback may then be treated as a duplicate and not stored for later verification.

**Required design:** verify the signature before consuming the authoritative provider transaction ID uniqueness slot. If unverified traffic must be retained for diagnostics, store it separately or use a non-authoritative intake key; never let an unverified event suppress a later verified event. Duplicate handling must compare the canonical signed fields and preserve the verified event as authoritative.

### P1 — RSA callback verification is not implemented in the deployed handler

The handler validates field presence, UUID-like external reference, and positive integer amount, but contains no RSA signature verification or trusted public-key retrieval. The source comment says RSA verification must occur in a separate trusted verifier, but the currently deployed `verify-payment` function is only a 503 stub. No active verification path was established in this review.

Third-party integration references describe AzamPay callback signatures as RSA signatures over concatenated `utilityref + externalreference + transactionstatus + operator`, verified using an AzamPay public key endpoint. This was not confirmed from accessible official AzamPay documentation in this audit; treat the exact signed message, algorithm, key endpoint, key rotation, and sandbox/live differences as **unconfirmed** until AzamPay's current official developer docs or support confirms them. Do not implement based solely on third-party examples.

### P1 — Verification endpoint is intentionally unavailable

`verify-payment` has `verify_jwt=false`, but its handler returns HTTP 503 with `PAYMENT_PROVIDER_NOT_CONFIGURED` for every POST. It currently performs no database lookup, provider verification, or settlement. This is safe as a disabled stub, but payment verification is not production-ready.

### Positive controls observed

- Callback body size is bounded to 64 KiB, and the handler rejects empty, malformed, non-object JSON.
- External reference has a strict `KM-<UUID>` shape.
- Transaction ID and utility reference lengths are bounded.
- Callback amount must be a positive safe integer.
- Callback is matched to a stored attempt and deployment; the provider must be AzamPay.
- Payment reference, currency TZS, and exact amount are compared with the stored payment.
- Callback is stored as `not_verified`.
- Callback handler does not update payments, wallets, commissions, or journals.
- The callback table has a unique partial index on provider + provider transaction ID and indexes for reference, payment, attempt, and received time.
- The `payments` table enforces that `succeeded` status requires verification timestamp, verification source, and provider transaction ID.
- The `settle_verified_payment_v2` RPC checks service-role execution and performs row locking, attempt/payment matching, provider deployment environment matching, amount/currency checks, settlement snapshots, wallet posting, journal balancing, and replay consistency checks. It remains blocked by the separately documented journal source-type constraint mismatch until a migration is safely created and deployed.

## Required safe implementation sequence

1. Obtain current official AzamPay callback documentation and confirm the signature algorithm, canonical signed string/byte encoding, public-key URL, key format, and key rotation procedure for both sandbox and production.
2. Build a standalone signature-verification routine with test vectors from AzamPay. Verify against the raw request body / exact signed fields before trusting callback status, transaction ID, or amount.
3. Only then set callback Edge Function `verify_jwt=false`, with strict method, content-type, body-size, rate-limit, signature, timestamp/replay (if provider supports it), and origin-independent webhook controls. CORS is not authentication.
4. Redesign event ingestion so unverified callbacks cannot occupy the authoritative unique transaction ID or block a verified callback. Persist verification outcome and cryptographic evidence.
5. On verified callback, re-read payment/attempt/provider deployment from the database, verify amount and currency, and call only `settle_verified_payment_v2` with the service-role context. Never trust client-supplied payment IDs or status.
6. Add tests for invalid signature, missing signature, altered amount, altered status, unknown reference, duplicate exact callback, same transaction ID with different payload, forged callback arriving before real callback, out-of-order callbacks, sandbox/live key separation, and concurrent duplicate deliveries.
7. Resolve the journal source-type constraint mismatch through a reviewed migration before any real settlement test.

## Deployment and test status

- No production code changed.
- No production settings or secrets changed.
- No real payment or callback was sent.
- No RSA verification test was possible because authoritative official signature details and test vectors were not available.
- Live payment verification and settlement are **not ready**.

## Evidence references

- Deployed Edge Function source/configuration retrieved from Supabase on 2026-12-17.
- Live table schema, constraints, and indexes retrieved from PostgreSQL catalogs on 2026-12-17.
- Supabase changelog index: https://supabase.com/changelog.md
- AzamPay developer portal: https://www.azampay.com/developers
- Third-party callback signature examples (not authoritative): https://borapesa.dev/docs/api/azampay/classes/AzamPayPaymentProvider/ and https://github.com/alphaolomi/laravel-azampay

## Final assessment

Callback intake is deliberately non-settling, which is correct. But the current endpoint's JWT requirement, lack of cryptographic verification, and unverified-event uniqueness behavior mean the AzamPay callback path is not ready for production. Keep the payment provider disabled for real-money use until the official signature contract is confirmed and the full verification path is implemented and tested.
