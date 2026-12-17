# Khan Market Payment Verification Engine — Safe Architecture and Implementation Plan

**Date:** 2026-12-17  
**Status:** Design specification only — not deployed  
**Scope:** Provider-independent verification boundary for AzamPay, PayIn, Selcom, and future payment providers.

## 1. Goal and non-negotiable invariant

A customer payment is successful only after Khan Market independently verifies provider evidence against the exact expected payment. A browser response, redirect, callback payload, screenshot, SMS, or customer claim is never sufficient.

Only the trusted verification service may call `settle_verified_payment_v2`. The callback intake function must never credit a seller wallet, post commission, or change an order to paid.

## 2. Existing verified foundation

- `payments` requires verification evidence fields whenever status becomes `succeeded`.
- `payment_attempts` already has an idempotency key, provider deployment reference, status, and request/response metadata.
- `payment_commission_snapshots` stores immutable commission calculation inputs for settlement.
- `settle_verified_payment_v2(uuid,uuid,text,jsonb)` is SECURITY DEFINER with empty search_path and EXECUTE restricted to postgres/service_role.
- `post_journal_entry(uuid)` is also restricted to postgres/service_role.
- Provider routing is through `route_payment_provider(...)`; provider activation remains disabled pending onboarding.
- The callback event table has RLS enabled, no direct anon/authenticated grants, and a unique partial index on provider + provider transaction ID.
- No payment attempts, payments, wallet transactions, or journal entries existed at the time of the earlier readiness audit.

## 3. Target architecture

### A. Provider adapter layer

Each provider adapter implements a narrow internal contract:

- `initiatePayment(input)` — create provider-side collection request.
- `verifyPayment(input)` — query provider using a server-derived provider reference.
- `verifyWebhook(rawBody, headers)` — authenticate a provider webhook using the exact documented scheme.
- `normalizeStatus(response)` — map provider-specific statuses to a strict internal enum.
- `normalizeEvidence(response)` — return provider transaction ID, amount, currency, reference, event time, and evidence metadata.

Adapters must not write wallet or journal rows. They return evidence to the verification orchestrator. Provider base URLs must be fixed/allowlisted per deployment; caller input must never select an arbitrary URL.

### B. Webhook intake

- Public gateway access is allowed only after the provider's authentication contract is implemented.
- Verify the exact raw body/signature before trusting any field.
- Enforce body-size limits, content type, timestamp/replay policy, and provider-specific header rules.
- Store authenticated event evidence separately from rejected/unauthenticated requests.
- Do not reserve the canonical provider transaction ID until the evidence has passed authentication and payment matching.
- Return success to the provider only after durable event storage; duplicate delivery must be idempotent.

Until AzamPay confirms its callback signature and replay contract, keep the existing callback in its current unverified intake role and do not disable JWT verification as a shortcut.

### C. Verification orchestrator

For a payment attempt, the trusted verifier must:

1. Load payment and attempt by internal IDs; never accept amount, currency, store, or provider deployment as authoritative caller input.
2. Lock the payment and attempt rows to serialize concurrent verification.
3. Confirm attempt belongs to payment/order and is not cancelled, expired, or linked to another payment.
4. Load provider deployment and confirm provider code, environment, and active/allowed state.
5. Call the provider's official status endpoint using a server-derived reference and bounded timeout.
6. Validate provider response authenticity (TLS plus provider-defined response authentication where documented).
7. Compare exact amount and currency to the server-side payment record; do not round or infer.
8. Require provider status to be an explicitly documented final-success state; pending/unknown/ambiguous states remain pending.
9. Enforce global uniqueness of provider transaction IDs for verified transactions.
10. Persist verification evidence and call settlement in the same trusted state-transition path, with idempotency and concurrency protection.
11. Record all failed/mismatched outcomes without changing wallet balances.
12. Emit an auditable result with correlation IDs, never secrets or full sensitive payloads.

### D. Settlement

The existing settlement RPC remains the sole posting boundary. It must verify service-role execution, payment/attempt association, provider transaction identity, exact gross amount/currency, commission snapshot, and idempotency before writing payment status, wallet transactions, and balanced journal entries.

A known blocker remains: `journal_entries_source_type_check` currently excludes `payment_settlement`, while settlement v2 inserts that source type. This needs a reviewed migration and validation before any settlement test. No schema change has been made in this work.

### E. Reconciliation worker

A separate scheduled worker should query stale `pending/processing` attempts and verify their status with the provider. It must:
- use the same verification orchestrator as callbacks/manual verification;
- never trust callback status alone;
- use bounded batches and provider rate budgets;
- use deterministic idempotency keys;
- avoid retrying terminal failures unless the provider contract explicitly permits it;
- distinguish provider timeout/unknown from definitive failure;
- alert on amount mismatch, orphan attempt, duplicate transaction ID, prolonged pending, and settlement failure.

Do not schedule the worker until provider status lookup and callback authentication are documented and sandbox-tested.

## 4. Internal state model

Suggested internal normalized states:

| State | Meaning | Permitted effect |
|---|---|---|
| `created` | Attempt created locally | No provider payment yet |
| `initiating` | Provider request in progress | No wallet effect |
| `pending` | Provider accepted request, final result unknown | No wallet effect |
| `verification_required` | Callback or reconciliation signal received | No wallet effect |
| `verified_succeeded` | Provider independently confirms exact payment | Eligible for settlement |
| `failed` | Provider confirms terminal failure | No wallet effect |
| `cancelled` | Provider/local cancellation confirmed | No wallet effect |
| `expired` | Provider contract supports terminal expiry | No wallet effect |
| `mismatch_review` | Amount/currency/reference/provider mismatch | Quarantine; no settlement |
| `settled` | Settlement transaction committed | Wallet and journal effects recorded |

Do not add these values directly to production constraints until the exact transition graph and migration have been reviewed. Existing table status constraints may require compatibility mapping.

## 5. Authentication boundaries

| Caller | Required authentication |
|---|---|
| Customer frontend → initiate payment | Supabase user JWT + ownership check |
| Provider → webhook intake | Provider's documented signature/authentication; no customer JWT assumption |
| Internal worker → verification | Dedicated Supabase secret/service-to-service identity, restricted to one purpose |
| Verifier → settlement RPC | service_role only, with in-function authorization guard |
| Seller frontend → payment status | RLS/ownership-scoped read only; never service_role |

Supabase's current Edge Function guidance distinguishes user JWTs, secret-key service calls, and unauthenticated webhook handlers. A webhook using `auth: 'none'` must verify the provider signature itself; disabling gateway JWT without implementing that verification would expose the endpoint. See https://supabase.com/docs/guides/functions/auth.

## 6. Required failure and concurrency tests

Before enabling any provider, sandbox tests must cover:

- exact success amount/currency/reference;
- wrong amount, wrong currency, wrong reference, wrong provider;
- pending and unknown provider statuses;
- forged callback and invalid signature;
- stale timestamp/replay;
- same callback delivered repeatedly;
- two concurrent verifier calls for one payment;
- same provider transaction ID attached to two payments;
- provider timeout and malformed/oversized response;
- callback arrives before initiate-payment finishes;
- provider succeeds but the client/network times out;
- settlement called twice;
- journal constraint rejection and full transaction rollback;
- worker and webhook race on the same attempt;
- provider deployment environment mismatch.

Acceptance criteria: at most one settlement per payment, at most one verified owner for a provider transaction ID, zero wallet/journal mutation for unverified or mismatched evidence, and every terminal decision has an auditable evidence record.

## 7. Implementation order

1. Obtain written AzamPay callback signature and status-lookup contract.
2. Obtain PayIn confirmation of base URL/path composition, raw-body HMAC procedure, timestamp/replay policy, and sandbox credentials.
3. Finalize the provider-neutral evidence interface and state-transition matrix.
4. Prepare and review the migration that fixes the journal source-type check and adds only the necessary idempotency/verification evidence constraints.
5. Implement one provider adapter in sandbox only.
6. Implement trusted verification orchestration and concurrency/idempotency tests.
7. Implement callback authentication and event intake.
8. Implement reconciliation worker only after status lookup is reliable.
9. Complete financial reconciliation and security review.
10. Obtain explicit approval before production credentials, provider activation, or live payments.

## 8. Safety record

This specification did not change deployed functions, database schema, data, secrets, provider settings, or payment state. It does not claim the verification engine is implemented. No payment was initiated and no live provider call was made.
