# Payment Reconciliation Automation Readiness Review

**Date:** 2026-12-17  
**Project:** `idkeuyhlzhpqugbpntxk`  
**Scope:** Read-only inspection of deployed Edge Functions, scheduled-job extensions/tables, reconciliation views and RPCs.  
**Safety:** No schema or configuration changes, no payment rows created/updated, no provider HTTP requests, and no provider activation.

## Executive result

Khan Market has **manual payment exception detection and admin review**, but no verified automated payment reconciliation worker or scheduler is deployed.

The current design correctly avoids treating an AzamPay callback or provider checkout acceptance as proof of payment. The missing piece is a trusted provider-status verification path and a controlled worker that can resolve stale attempts using authoritative evidence.

## 1. Deployed Edge Functions

The project currently lists five active functions:

| Function | Version | verify_jwt | Observed purpose/state |
|---|---:|---:|---|
| `azampay-callback` | 5 | true | Receives, matches and stores callback as unverified |
| `initiate-payment` | 9 | true | Initiates sandbox checkout |
| `azampay-auth` | 7 | true | Provider authentication helper |
| `azampay-payment-partners` | 1 | true | Provider partner information |
| `verify-payment` | 8 | false | Returns HTTP 503 `PAYMENT_PROVIDER_NOT_CONFIGURED` for POST |

No deployed function in the list is a reconciliation worker.

The callback handler:
- validates basic callback fields and matches the external reference against a payment attempt;
- checks provider deployment identity and exact TZS amount;
- stores the event with `verification_status='not_verified'`;
- does not update payment status, attempt success, seller wallet, commission, or journal;
- explicitly leaves RSA/signature verification to a separate trusted verifier.

The callback function has `verify_jwt=true`. Do not turn JWT verification off merely to make a third-party webhook work. First implement and independently test the provider's cryptographic callback verification and replay protection, then design the public webhook boundary.

The `verify-payment` function is currently a safe stub. Although `verify_jwt=false`, it only accepts POST and returns 503; it does not perform provider lookup or settlement. Do not expose verification functionality by simply replacing the stub with an unauthenticated status-changing endpoint.

## 2. Scheduler and extension check

The live database's installed extension list includes:
- pg_stat_statements
- pgcrypto
- plpgsql
- supabase_vault
- uuid-ossp

It does **not** include `pg_cron`, `pg_net`, or `pgmq`. No tables were found in the `cron`, `net`, or `pgmq_public` schemas. No scheduler configuration was verified through this database inspection.

This means there is no evidence of a database-scheduled reconciliation job in the current project. This review does not rule out an external scheduler outside Supabase; no such external scheduler was connected or evidenced.

## 3. Existing reconciliation detection and admin review

The following objects already exist:

- `public.azampay_stale_payment_attempts`: detects `initiating` and `pending` attempts older than five minutes and exposes their attempt ID, order ID, payment ID, provider reference, state and waiting duration.
- `public.azampay_callback_review_queue`: surfaces callbacks that are unverified or have unresolved matching/processing states.
- `public.admin_get_azampay_reconciliation_report()`: requires an authenticated user present in `public.admins` and combines stale-attempt and callback-review information.
- `public.admin_record_payment_exception_review(...)`: requires admin membership, validates notes, checks the exception remains in the relevant queue and writes an audit-log entry.
- `public.admin_list_payment_exception_reviews(...)`: returns bounded, newest-first admin review notes.
- `public.get_azampay_reconciliation_report()`: service-role-only read RPC.

These are useful detection and human-review primitives. They do not query AzamPay, cryptographically verify callbacks, expire attempts, repair orphan payment links, change payment/attempt state, or settle a payment.

The service-role-only report RPC is distinct from the admin report. The latter is explicitly guarded by an `admins` membership check. Preserve this distinction.

## 4. Critical safety boundaries

A reconciliation worker must never:
1. Mark a payment successful because a callback says `success` or because checkout initiation returned success.
2. Trust callback amount, transaction ID, or external reference without matching them to the persisted attempt and payment.
3. Retry checkout with a new external reference while the original provider result is unknown.
4. Change a payment to failed solely because a local timeout elapsed.
5. Credit seller wallet, commission, delivery payable, or journal directly from the worker without calling the established verified settlement transaction.
6. Accept arbitrary provider URLs, secret names, provider IDs, or payment IDs from an untrusted caller.
7. Allow a public/unauthenticated caller to trigger privileged reconciliation or settlement.

## 5. Recommended target architecture

### A. Trusted provider verification adapter
Implement a server-only AzamPay status lookup adapter based on the provider's current official API contract. Confirm authentication, lookup endpoint, request fields, response schema, signature/transport requirements, rate limits and retry rules from authoritative AzamPay documentation or provider confirmation. These details were not established by this review and must not be guessed.

### B. Reconciliation claim and work record
Use a durable, idempotent work record with:
- payment_attempt_id and payment_id;
- provider deployment and original external reference;
- issue classification and detection timestamp;
- lease/claim owner and expiry;
- attempt count and next retry time;
- last provider lookup result hash/status;
- terminal resolution and actor/source;
- append-only audit events.

Enforce one active reconciliation job per payment attempt and serialize state changes with row locks. Avoid storing raw provider secrets or unnecessary personal data in work records.

### C. Deterministic state machine
Suggested outcomes:
- **Provider confirms paid:** verify exact external reference, transaction ID, amount, currency, deployment/provider and payment linkage; persist verification evidence; invoke `settle_verified_payment_v2` once using its service-role-only contract.
- **Provider confirms failed/cancelled:** transition attempt/payment only through a guarded, idempotent resolution path, after checking provider's finality semantics.
- **Provider says pending / not found / timeout / unavailable:** keep unresolved; schedule bounded retry with backoff and alert/manual review. “Not found” must not be treated as final unless the official provider contract guarantees it.
- **Conflicting or mismatched evidence:** quarantine for admin review; never settle automatically.

### D. Scheduler
Choose one supported scheduler only after deciding operational ownership and deployment controls. Options to evaluate include Supabase Cron invoking a private Edge Function, or an external authenticated scheduler. A scheduled worker must use a dedicated secret, be rate-limited, claim jobs safely, and never expose service-role credentials to clients. Do not install extensions or enable a scheduler as part of this read-only audit.

### E. Observability and operations
Track oldest unresolved attempt, count by state, provider lookup success/failure, duplicate/replayed events, orphan payments, settlement failures, retry exhaustion and manual-review backlog. Alert before unresolved attempts accumulate. Provide an admin action that records who resolved an exception, why, what evidence was checked, and the resulting state.

## 6. Blocking dependencies before implementation

1. Obtain and verify the official AzamPay transaction-status lookup and callback signature-verification contracts.
2. Repair the already documented settlement journal constraint mismatch through a reviewed migration and test it in an isolated environment.
3. Build an idempotent transaction for verification-evidence persistence and guarded settlement invocation.
4. Design orphan-attempt/payment repair that cannot reopen or duplicate checkout.
5. Test concurrency, timeouts, provider inconsistency, replay, callback poisoning, stale attempts and settlement retries in a sandbox project with test-only credentials.
6. Only then deploy a scheduler and enable a provider in a controlled sandbox rollout.

## 7. Verification limits

This review inspected deployed function metadata/source and live database catalogs. It did not make provider requests, execute a reconciliation, create payment fixtures, change database objects, or test a scheduled job. The absence of an internal scheduler is supported by the current function list and extension/schema inventory; external scheduling outside the connected project remains unknown.

## Conclusion

**Reconciliation readiness: detection and manual review exist; automated verification and resolution do not.**

The next engineering task should be to confirm the official AzamPay status-query and callback-verification contract, then design the trusted verifier and idempotent reconciliation state machine. Do not implement guessed provider API calls or activate live payments before that contract and the settlement blockers are resolved.
