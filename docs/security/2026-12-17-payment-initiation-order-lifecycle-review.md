# Payment Initiation & Order-to-Payment Lifecycle Review

**Date:** 2026-12-17  
**Scope:** Read-only review of the deployed `initiate-payment` Edge Function, its tracked GitHub source, payment/order schema constraints, indexes, triggers, RLS and provider deployment configuration.  
**Project:** `idkeuyhlzhpqugbpntxk`  
**Result:** Strong baseline controls are present. No production data or provider settings were changed. No real provider request was sent.

## 1. Deployed source and authentication

- Deployed Edge Function: `initiate-payment`, ACTIVE, version 9, `verify_jwt=true`.
- Deployed `index.ts` is byte-for-byte identical to `supabase/functions/initiate-payment/index.ts` on GitHub `main` (27,796 characters).
- The function requires a Bearer token, constructs a user-scoped client, calls `auth.getUser()`, and derives the customer ID from the verified Auth user rather than trusting a customer ID supplied in the request.
- The function then uses a service-role client for privileged reads/writes. Service-role use is confined to server-side function code; no service key is returned to the caller.
- CORS is restricted to `https://kisyatiabdul16-star.github.io`; allowed methods are POST/OPTIONS and allowed headers include Authorization, apikey, content-type and idempotency-key.

**Assessment:** Good authentication and server-side trust boundary. The deployed function and repository source are in sync.

## 2. Order ownership and payment amount

- The function loads the order by ID and requires `order.customer_id === auth user.id`; mismatches return 404.
- Only `pending` and `accepted` orders are eligible; a missing store association is rejected.
- The amount is derived server-side from `orders.total_amount` plus the immutable checkout delivery quote returned by the service-role-only `payment_order_delivery_quote_guard` RPC. Client-supplied amount is not trusted.
- Currency is currently restricted to TZS, amounts must be whole safe integers, and total payment is capped at TSh 5,000,000.
- The order table has RLS enabled. `anon` and `authenticated` do not have direct UPDATE table privilege; authenticated store-member UPDATE policy alone cannot bypass the missing table privilege. Customer SELECT is scoped to their own orders.
- The order status trigger enforces allowed status transitions. Payment-attempt INSERT triggers lock the order row and reject orders outside pending/accepted.

**Assessment:** Strong ownership and amount-validation pattern for the current TZS checkout. The current function deliberately does not support guest-order payment because it requires a non-null matching customer ID.

## 3. Idempotency and concurrency

- The request requires a UUID idempotency key and rejects conflicting body/header keys.
- A reused key is checked against order, method, account suffix, amount, product subtotal, delivery charge and delivery quote ID.
- Database uniqueness exists on `payment_attempts.idempotency_key`.
- A partial unique index permits only one attempt per order in active states `created`, `initiating`, `pending`, or `succeeded`.
- A payment-attempt INSERT trigger locks the associated order row; the status guard also locks and checks the order. This serializes concurrent attempt creation against order-state changes.
- A unique partial index permits only one succeeded payment per order. Provider references and payment-attempt provider references also have uniqueness constraints.
- The function reserves the attempt before contacting AzamPay, then moves it through created → initiating → pending/terminal states. Database transition protection prevents terminal states from being reopened and requires verified evidence before an attempt can become succeeded.

**Assessment:** Good database-backed duplicate prevention; it does not rely only on a JavaScript pre-check.

**Improvement:** Idempotency compares only the last four digits of the normalized mobile number. This avoids storing the full number but allows two different numbers with the same suffix to be treated as identical for a reused key. Prefer storing a keyed digest of the normalized number (or an equivalent privacy-preserving full-value comparison) and compare that digest on replay.

## 4. Provider interaction and uncertain outcomes

- Routing is delegated to `route_payment_provider` with fixed `TZ`, `TZS`, `payin`, `sandbox`, and the requested method.
- Only the AzamPay adapter is implemented. Other selected providers are rejected as not ready.
- The AzamPay base URL is constrained to HTTPS and the exact sandbox hostname. Credentials are read from server-side environment variables.
- Checkout uses a generated `KM-<UUID>` external reference.
- A network timeout or unreadable/non-2xx response leaves the attempt in an initiating/reconciliation-required state. The function explicitly tells the caller not to retry or pay again until reconciled.
- A provider response with `success=true` only moves the attempt to pending. The code correctly states that provider acceptance is not proof of money received; successful payment requires separate verification/settlement.

**Assessment:** Conservative treatment of uncertain provider responses is correct and helps prevent duplicate charges.

**Improvement:** The function uses environment variables `AZAMPAY_APP_NAME`, `AZAMPAY_CLIENT_ID`, and `AZAMPAY_CLIENT_SECRET`, while deployment rows contain `credentials_secret_ref` (currently NULL). The current single-provider sandbox setup can work with project-level secrets, but multi-provider and multi-environment operation needs an explicit, allow-listed secret-reference resolver. Never allow a database value to become an arbitrary environment-variable name or secret lookup path.

## 5. Recovery and operational gaps

The workflow spans multiple independent database requests and an external HTTP call; it is not one database transaction. The function has compensating updates for common failures, but process termination can occur between steps.

Examples:
- A process crash after attempt reservation can leave a `created` attempt holding the active-per-order slot.
- A crash after payment row creation but before linking it to the attempt can leave an unlinked pending payment.
- A crash after provider acceptance but before the pending-state update can leave an initiating attempt even though the provider has accepted the checkout.

The code intentionally avoids automatic retry for uncertain outcomes. This is safer than blindly resubmitting, but it requires an operational reconciliation path with bounded age thresholds, provider lookup by external reference, and audited resolution. The stale-attempt/admin reconciliation mechanisms should be tested end-to-end before enabling any provider.

## 6. Current provider readiness

The live configuration inspected during this review shows:
- AzamPay, PayIn and Selcom provider records are sandbox and inactive.
- Their sandbox deployments are inactive.
- All three deployment rows have `credentials_secret_ref = NULL`.
- The route/method capability configuration reviewed in the preceding provider audit is disabled.

Therefore this function currently cannot initiate a real provider checkout through the configured routing engine. This is a protective state, not a payment-ready state. Do not activate a provider until the callback signature-verification gap, settlement constraint mismatch, secret management, method mapping and reconciliation workflow have been resolved and tested.

## 7. Prioritized actions

1. **P1 — Finish payment verification before activation.** Resolve the previously documented callback signature-verification gap and the journal `payment_settlement` source-type constraint mismatch through reviewed migrations and tests.
2. **P1 — Prove reconciliation.** Build and test deterministic recovery for stale created/initiating attempts, orphan pending payments and provider-accepted/local-update-failed cases. Never auto-resubmit an uncertain checkout.
3. **P2 — Strengthen idempotency data comparison.** Replace the last-four-only phone comparison with a keyed digest of the normalized number.
4. **P2 — Formalize secrets by deployment.** Implement a tightly allow-listed secret resolver for provider/environment deployments before enabling more than one provider or any live environment.
5. **P2 — Add abuse controls.** Add per-user/order rate limits and monitoring for repeated checkout attempts and authentication prompts. Keep the existing per-order unique constraint as the final database guard.
6. **P3 — Add automated negative and concurrency tests.** Cover wrong customer, guest order, invalid state, wrong currency, altered delivery quote, same key/different payload, same order/different keys, concurrent requests, provider timeout, malformed provider response and replay after settlement.

## 8. Test status and limitations

- Completed: deployed-source retrieval; exact comparison with GitHub `main`; schema/constraint/index/trigger inspection; RLS/table privilege inspection; provider deployment status inspection; Supabase Edge Function authentication documentation review.
- Not performed: no live checkout, no synthetic production payment, no database mutation, no provider activation, no concurrency test against production, no sandbox HTTP request, and no full integration test.
- This is a static and catalog-based review, not a penetration test or proof that every failure mode is handled.

## Overall conclusion

The payment initiation design has a sound foundation: verified customer identity, server-derived amounts, strict sandbox routing, database-enforced idempotency/concurrency controls, and conservative handling of uncertain provider outcomes. It is **not ready for provider activation** yet. The highest-priority work is end-to-end reconciliation, callback verification, settlement schema repair and privacy-preserving idempotency comparison.


## 9. Additional database-level verification (2026-12-17 follow-up)

A second read-only inspection of the live catalog and deployed v9 source independently confirmed the following:

- `payment_attempts_one_active_per_order` is a unique partial index over `order_id` for `created`, `initiating`, `pending`, and `succeeded`.
- `payment_attempts_idempotency_key_key`, `payment_attempts_provider_reference_unique`, `uq_payment_attempts_payment_id`, `payments_one_success_per_order`, and `payments_provider_reference_unique` are present.
- `guard_payment_attempt_order_status` locks the order row `FOR UPDATE` and accepts only pending/accepted status. `private.guard_payment_attempt_delivery_quote` also locks the parent order row. The status guard therefore serializes attempt insertion against concurrent order status updates.
- `payment_order_delivery_quote_guard` is SECURITY DEFINER, uses an empty search_path, and rejects callers unless `auth.role() = 'service_role'`. It reads the immutable checkout quote record and returns its ID, currency and customer charge; it does not itself lock the quote row.
- The attempt transition trigger protects immutable IDs, forbids terminal-state reversal, validates state transitions, and only permits succeeded when the linked payment already has verified timestamp, verification source, provider transaction ID, and matching provider reference.
- The order cancellation RPCs inspected for pending/accepted customer cancellation check for unresolved payment rows and active payment attempts before releasing inventory and changing order status.
- The payment and payment-attempt tables contained zero rows at the time of this follow-up inspection. No historical attempt was available to exercise recovery.

### Additional operational note

The deployed function checks only the last four digits of the normalized phone number when comparing an idempotency replay. Two different mobile numbers sharing the same final four digits can therefore pass that part of the replay comparison. This is not a payment amount or ownership bypass, but it weakens exact request-payload identity. Replace the suffix with a keyed digest of the normalized number; do not store the full phone number in request metadata.

### Follow-up conclusion

The database's partial unique index and order-row locking provide stronger concurrency protection than the Edge Function's preliminary reads alone. The remaining key gap is not duplicate-attempt insertion; it is durable recovery of reserved attempts and payments after interruption, plus runtime failure-injection testing. The quote guard's reliance on the quote immutability contract should also be verified against the quote table's own mutation controls before changing that contract.


## 10. Delivery quote immutability and stale-payment review queue

A further catalog inspection confirmed that `private.order_checkout_delivery_quotes` is append-only:
- A BEFORE UPDATE OR DELETE trigger calls `private.prevent_order_checkout_delivery_quote_mutation()`, which rejects all updates and deletes.
- A BEFORE INSERT trigger locks the parent order row and rejects quote creation if an active payment attempt already exists.
- The payment-attempt insert/update trigger locks the same parent order row. The two trigger paths serialize quote creation against attempt creation, preventing a new quote from racing into an already-reserved checkout.
- This confirms the immutability contract relied upon by the payment guard for existing quote rows.

A stale-attempt view already exists:
- `public.azampay_stale_payment_attempts` exposes `initiating` and `pending` attempts older than five minutes, including attempt/order/payment IDs, provider reference, creation time and waiting duration.
- `admin_record_payment_exception_review` lets an authenticated admin with an `admins` membership add an audited review note only for a currently queued stale attempt or callback exception.
- `admin_list_payment_exception_reviews` returns bounded, newest-first review notes for authorized admins.

**Important distinction:** this is a detection and manual-review queue, not an automated reconciliation worker. The view does not resolve provider status, expire attempts, repair orphan payment links, or transition payment/attempt records. The admin note RPC records a review note; it does not itself perform a financial or payment-state correction. The operational gap therefore remains: stale attempts are detectable after five minutes, but deterministic provider lookup and audited resolution still need to be implemented and tested.

No rows were created or changed during this inspection.
