# PayIn Tanzania API & Provider Readiness Audit

**Date:** 2026-12-17  
**Repository:** kisyatiabdul16-star/khan-market  
**Scope:** Public PayIn Tanzania API documentation, public company claims, Bank of Tanzania public annual-report annex search, and read-only inspection of Khan Market's deployed payment initiation function.  
**Safety:** No credentials accessed or printed; no provider API calls; no sandbox or live transactions; no production database/configuration changes; no deployment.

## Executive summary

PayIn's public API documentation describes a Tanzania mobile-money collection API, a payment-status endpoint, transaction lookup, idempotency headers, and HMAC-SHA256 webhook signatures. The documentation is sufficiently detailed to design a sandbox adapter, but not enough to authorize production use without account onboarding, legal-entity/licensing confirmation, fee/settlement clarification, and sandbox verification.

Khan Market's current deployed `initiate-payment` function has a routing engine but explicitly implements only the AzamPay adapter. If routing selects PayIn, it returns `PROVIDER_ADAPTER_NOT_READY`. No PayIn credentials or live/sandbox configuration were inspected or changed.

**Recommendation:** PayIn is a viable candidate for the next sandbox integration phase, not yet approved for production. Obtain a sandbox merchant account and confirm the provider's legal entity/licensing, fee model, webhook details and settlement behavior first.

## 1. Public API contract found

Official documentation pages reviewed:
- [PayIn API Documentation](https://docs.payin.co.tz/)
- [PayIn Sandbox API Documentation](https://docs.sandbox.payin.co.tz/)
- [PayIn official website](https://payin.co.tz/)

The public API documentation lists:
- Sandbox base URL: `https://api.sandbox.payin.co.tz/api/v1`
- Production base URL: `https://api.payin.co.tz/api/v1`
- Authentication headers: `X-API-Key` and `X-API-Secret`
- Collection: `POST /v1/collection`
- Payment status: `GET /v1/status/{request_ref}`
- Transaction lookup: `GET /v1/transaction/{ref}`
- Operators: `GET /v1/operators`
- Webhook delivery lookup: `GET /v1/webhooks/{ref}`

The collection request includes phone, amount, operator, reference, description, currency and optional callback URL. The documented Tanzanian operator codes include `mpesa`, `airtel`, `tigopesa`, and `halopesa`. TZS collection limits are documented as TSh 100 minimum and TSh 10,000,000 maximum.

Sources: PayIn API documentation, [docs.payin.co.tz](https://docs.payin.co.tz/).

## 2. Authentication and secrets

The documentation requires `X-API-Key` and `X-API-Secret` on server-side API requests. It explicitly says not to expose the secret in frontend code, public repositories, or browser applications. The dashboard reportedly provides API keys, IP allowlisting and webhook secrets.

Implementation requirement:
- Store PayIn API key, API secret and webhook secret as server-side Edge Function secrets / approved secret storage only.
- Never place any PayIn secret in GitHub source, frontend JavaScript, localStorage, public logs, or client responses.
- Use the sandbox base URL only in the sandbox deployment.
- Validate the exact expected HTTPS hostname before making provider requests.

## 3. Idempotency and duplicate protection

PayIn documents `X-Idempotency-Key` for POST collection/invoice/disbursement. It states that a repeated key returns the original response within 24 hours and that keys expire after 24 hours.

Khan Market should:
- Generate one stable provider idempotency key per payment attempt.
- Reuse it only for retries of that same request within the provider's documented retention window.
- Never issue a new collection after an uncertain timeout merely because 24 hours passed.
- First query the existing PayIn request by provider reference or merchant external reference.
- Keep Khan Market's own durable idempotency and one-active-attempt-per-order protections; provider idempotency is an additional layer, not a replacement.

Source: PayIn API documentation, Idempotency section.

## 4. Status lookup and payment finality

The docs describe `GET /v1/status/{request_ref}` and transaction lookup by request_ref/external_ref/receipt_number. They document these statuses:

- Non-final: `waiting`, `pending`, `processing`
- Final success: `completed`
- Final failure: `failed`, `expired`, `rejected`

The docs recommend polling no more frequently than once every five seconds. One newer search-indexed version describes a 120-second timeout for Tanzanian collections, but this should be confirmed with PayIn rather than hard-coded until the actual merchant account contract is confirmed.

Khan Market must independently match at least:
- PayIn request reference and Khan Market attempt/payment reference;
- transaction type = collection;
- exact expected amount and TZS currency;
- expected operator and merchant account;
- final status = completed;
- authoritative receipt/operator transaction reference.

A browser redirect, customer screenshot, or webhook body alone is not sufficient to settle funds.

## 5. Webhook signature and replay security

The public API reference specifies:
- `X-Payin-Signature`
- `X-Payin-Timestamp`
- HMAC-SHA256 over `timestamp + "." + raw_request_body`, keyed by the dashboard webhook secret.

The PHP sample correctly reads the raw request body before computing HMAC. The Node.js sample serializes the parsed JSON object; Khan Market should instead preserve and sign the exact raw bytes because JSON re-serialization can change whitespace, key order, escaping, or numeric representation.

The public reference does not clearly specify:
- acceptable timestamp age/tolerance;
- event ID or guaranteed unique webhook identifier;
- exact retry schedule, maximum retry count or retry horizon;
- ordering guarantees;
- whether every final failure emits a callback in every integration mode.

Implementation requirements:
- Verify HMAC against exact raw body bytes before trusting event fields.
- Use constant-time signature comparison.
- Enforce a provider-confirmed timestamp freshness window.
- Persist an immutable webhook event record and deduplicate safely.
- Acknowledge quickly with 2xx only after durable evidence is stored.
- Treat callback as a trigger for independent status lookup before settlement, at least until provider event guarantees are proven.
- Never credit wallet or journal directly from an unverified webhook.

Sources: PayIn API documentation, Webhook Events and Signature Verification sections.

## 6. Material fee and settlement accounting question

The documentation's example collection response/webhook includes:
- gross_amount;
- platform_charge;
- operator_charge;
- net_amount.

The example illustrates a TZS 5,000 collection with TZS 250 platform charge and TZS 75 operator charge, resulting in TZS 4,750 net. This is an illustrative example, not a confirmed Khan Market tariff.

Before integration, PayIn must clarify:
1. Are platform and operator fees deducted from the merchant's collection wallet, charged separately, or passed to the customer?
2. Are fees applied per transaction, by operator, by amount tier, or through a separate invoice?
3. Does the status lookup return the same gross, fee and net amounts as the callback?
4. What is the exact settlement amount credited to the merchant's bank and when?
5. Can PayIn provide a fee schedule and sample settlement/reconciliation statement?

Khan Market's accounting must not mistake the customer gross amount for the actual provider receivable/net wallet credit. Provider fees need explicit ledger treatment, separate from Khan Market's own seller commission. Do not change existing settlement logic until this is resolved.

## 7. Regulatory and legal-entity verification

PayIn's public website describes the business as a licensed Payment Service Provider in Tanzania and provides a Dar es Salaam office/contact section.

A Bank of Tanzania National Payment Systems Annual Report for 2025 contains an annex listing non-bank payment system providers. A text search of the accessible annex for the brand string “PayIn” returned no match, while the annex does list Azampay Tanzania Limited. This is **not proof that PayIn is unlicensed**: PayIn may operate under a different registered legal name, the brand may differ from the license holder, or the public annex may not be exhaustive/current for this purpose.

Before accepting customer funds, request:
- Full registered legal entity name and BRELA registration details;
- Bank of Tanzania PSP license number and licensed activity/category;
- confirmation whether PayIn is the license holder or an appointed technical/aggregation partner;
- settlement account name and beneficiary ownership;
- merchant agreement, fee schedule, settlement SLA, dispute/refund and complaint handling policy.

Verify the legal entity and license directly with the Bank of Tanzania if necessary. Do not rely solely on a website statement.

Sources:
- [PayIn official website](https://payin.co.tz/)
- [Bank of Tanzania National Payment Systems Annual Report 2025](https://www.bot.go.tz/Publications/Regular/Annual%20Report/en/2026060211494565.pdf)
- [Bank of Tanzania Payment Systems](https://www.bot.go.tz/PaymentSystem/)

## 8. Khan Market code compatibility

Read-only inspection of deployed Supabase Edge Function `initiate-payment` (ACTIVE v9):
- Authenticates the customer with Supabase Auth and verifies order ownership.
- Derives the amount from the trusted order and delivery quote.
- Requires TZS and enforces a current total maximum of TSh 5,000,000.
- Uses the database `route_payment_provider` routing function.
- Explicitly rejects any selected provider other than `azampay` with `PROVIDER_ADAPTER_NOT_READY`.
- Contains AzamPay-specific credential lookup, sandbox hostname validation, auth and checkout request logic.
- Treats provider checkout acceptance as pending, not payment success.
- Protects against duplicate attempts and uncertain checkout retries.

PayIn adapter work required (not implemented in this audit):
1. Add PayIn-specific server-side secrets and sandbox URL validation.
2. Map Khan Market payment methods to PayIn's exact operator codes.
3. Submit collection using trusted order amount, TZS, attempt-linked external reference and idempotency key.
4. Persist provider `request_ref` and response evidence on the same attempt.
5. Add signed webhook intake using raw-body HMAC verification.
6. Add provider status lookup and reconciliation worker.
7. Normalize PayIn statuses to Khan Market's internal payment state machine.
8. Extend settlement accounting to include provider fees and net receivable.
9. Add sandbox contract tests for duplicate requests, timeouts, callback forgery, replay, mismatched amount/currency/operator/reference, delayed status, failed status and settlement reconciliation.

Do not replace AzamPay code with PayIn code or mix provider secrets, URLs, status schemas, or callback formats. Keep one adapter per provider behind the existing routing engine.

## 9. Readiness decision

| Area | Result |
|---|---|
| Tanzania collection API described | Confirmed in public docs |
| TZS and four local operator codes described | Confirmed in public docs |
| Status and transaction lookup described | Confirmed in public docs |
| Idempotency documented | Confirmed; 24-hour retention stated |
| HMAC webhook signature documented | Confirmed; freshness/replay details incomplete |
| Exact fees and net settlement model for Khan Market | Requires written confirmation |
| Legal entity / BoT license holder verified | Not verified |
| Khan Market PayIn adapter deployed | Not implemented |
| Sandbox transaction tested | Not tested |
| Production approval | Not approved |

## 10. Recommended next actions

1. Create a PayIn sandbox merchant account and obtain test credentials through the official dashboard.
2. Ask PayIn for its legal entity/license number, fee schedule, settlement statement sample, webhook timestamp/retry contract and sandbox test scenarios.
3. Confirm the sandbox API's actual response schema and signature behavior with controlled test transactions.
4. Implement PayIn as a separate sandbox adapter only after these details are confirmed.
5. Test complete payment initiation → provider confirmation → status lookup → settlement v2 → journal reconciliation before any production activation.

**Final decision:** PayIn is a technically promising candidate for Khan Market's sandbox adapter. This audit does not establish that the provider is approved for Khan Market production use, does not verify its license, and does not authorize any live payment processing.
