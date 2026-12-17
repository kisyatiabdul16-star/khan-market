# PayIn Provider Contract Audit — Public API Documentation

**Date:** 2026-12-17  
**Repository:** Khan Market  
**Scope:** Public PayIn API documentation and existing Khan Market payment initiation code. Read-only review.  
**Safety:** No PayIn credentials requested or accessed, no API calls to PayIn, no payment initiated, no database/configuration changes, no production deployment.

## Executive summary

PayIn's public API documentation describes the collection, status lookup, transaction lookup, webhook, HMAC signature, status lifecycle, idempotency and sandbox surfaces required for a possible Khan Market adapter.

This is materially more complete than the public AzamPay contract information reviewed earlier. It is sufficient to design a sandbox adapter, but **not yet sufficient to activate it in Khan Market production**. First obtain a PayIn sandbox merchant account/credentials and confirm operational/commercial details directly with PayIn. Then implement and test in isolation.

Official sources:
- [PayIn API documentation](https://docs.payin.co.tz/)
- [PayIn official website and contact information](https://www.payin.co.tz/)

## 1. Contract documented by PayIn

### Environments and authentication
- Sandbox base URL: `https://api.sandbox.payin.co.tz/api/v1`
- Production base URL: `https://api.payin.co.tz/api/v1`
- API authentication uses `X-API-Key` and `X-API-Secret` headers.
- Documentation says API keys are generated in dashboard Settings → API Keys; webhook secret is configured in dashboard settings.
- Secrets must remain server-side and must never enter browser code or public repository.
- Sandbox signup is linked from the docs at `https://sandbox.payin.co.tz`.

### Collection
- Method: `POST /v1/collection`
- Fields documented: `phone`, `amount`, optional `operator`, `reference`, `description`, `currency`, `callback_url`.
- Tanzania operator codes listed: `mpesa`, `airtel`, `tigopesa`, `halopesa`.
- Example response includes `request_ref`, `operator_ref`, `status=processing`, phone, amount and operator.
- Docs describe the collection as USSD push and say confirmation arrives asynchronously through webhook.
- Docs warn that an open collection session can return HTTP 409 and must not be blindly retried; wait/poll the existing reference. The expanded docs specify a 120-second TZS collection session timeout.

### Status and transaction lookup
- `GET /v1/status/{request_ref}` checks collection, invoice or disbursement.
- `GET /v1/transaction/{ref}` can look up by PayIn request reference, merchant external reference or receipt number.
- The example status response contains request_ref, external_ref, operator_ref, type, phone, amount, currency, operator, status and timestamps.
- `GET /v1/webhooks/{ref}` reports webhook delivery attempts.
- Docs say poll no more frequently than once every five seconds.

### Webhooks and signatures
- Events include `payin.completed` and `payin.failed`.
- Completion payload example includes request_ref, external_ref, operator_ref, receipt_number, type, phone, gross_amount, platform_charge, operator_charge, net_amount, currency, operator, status and timestamp.
- Signature headers: `X-Payin-Signature` and `X-Payin-Timestamp`.
- Documented signature: HMAC-SHA256 over `timestamp + "." + raw_request_body`, keyed by the merchant webhook secret.
- Docs recommend constant-time comparison and say callback endpoint should return HTTP 2xx within 15 seconds; otherwise PayIn retries.
- The exact retry schedule, timestamp tolerance, replay window, duplicate-event identifier and key-rotation procedure are not clearly specified in the public docs reviewed. Confirm with PayIn before production.

### Status lifecycle
Docs mark:
- Non-final: `waiting`, `pending`, `processing`, `pending_approval`.
- Final success: `completed`.
- Final non-success: `failed`, `expired`, `rejected`.

Do not treat `processing` as success. Only accept `completed` after server-side signature validation and independent status lookup / exact transaction matching.

### Idempotency
- `X-Idempotency-Key` for POST collection/invoice/disbursement.
- Docs state same key replays original response for 24 hours.
- Khan Market must preserve its own durable idempotency longer than provider key expiry and must not create a new checkout after uncertain provider response without reconciliation.

## 2. Existing Khan Market code compatibility

The deployed `initiate-payment` function currently:
- calls the database `route_payment_provider` for TZ/TZS/sandbox/payin and the selected method;
- explicitly rejects any selected provider except `azampay` with `PROVIDER_ADAPTER_NOT_READY`;
- implements only AzamPay token and checkout request flow.

Therefore PayIn routing metadata exists, but **a PayIn checkout adapter is not implemented**. Enabling PayIn in provider configuration before an adapter and webhook verifier are deployed would cause checkout to be rejected and is not a valid activation path.

## 3. Integration blockers and design requirements

1. **Merchant onboarding:** Obtain sandbox account and sandbox API key, API secret and webhook secret through official dashboard/onboarding. Do not send secrets through chat or commit them.
2. **Confirm API URL consistency:** The docs show a base URL ending in `/api/v1` and endpoint paths such as `/v1/collection`, while examples use `/api/v1/collection`. Confirm exact path composition with PayIn or a sandbox OpenAPI spec before coding. Do not accidentally produce `/api/v1/v1/collection`.
3. **Webhook hardening:** Verify HMAC against the exact raw request bytes before parsing/trusting payload. Validate timestamp format and enforce a documented tolerance; reject stale/replayed requests. Confirm how timestamp is encoded and whether signature is hex/lowercase.
4. **Idempotency:** Send stable server-generated provider idempotency key. Persist request_ref and external reference before any retry. Handle 409 open-session response as existing in-flight attempt.
5. **Amount matching:** Compare provider transaction gross amount with Khan Market's immutable expected amount and currency TZS. Do not compare `net_amount` to customer gross order amount; PayIn's platform/operator fees are separate.
6. **Reference matching:** Bind provider request_ref, merchant external reference, payment attempt, payment ID, order ID and provider deployment. Quarantine mismatches and duplicate/conflicting receipts.
7. **Settlement:** After a valid `completed` event, perform a server-side status lookup and invoke Khan Market's guarded `settle_verified_payment_v2` only after all exact matches and the journal constraint mismatch is repaired through a reviewed migration.
8. **Webhook response:** Acknowledge validly authenticated events quickly after durable storage; do not perform long provider calls or settlement work before returning 2xx. Use durable idempotent worker/reconciliation for final resolution.
9. **Uncertain results:** Network timeout, HTTP 5xx, `pending`, `processing`, unknown or conflicting status must remain unresolved and be reconciled; never create a duplicate checkout automatically.
10. **Fees and commercial terms:** Confirm PayIn charges, settlement schedule, reserves/holds, refund/dispute process, merchant-of-record and marketplace/sub-merchant rules, payout capabilities, supported operators, KYC and platform/marketplace eligibility. Do not assume their PSP license or aggregator service automatically authorizes Khan Market's intended marketplace funds flow.

## 4. Important issue in the published documentation

The page's stated base URL ends with `/api/v1`, but endpoint headings are written as `/v1/collection`, `/v1/status/{request_ref}`, etc. The cURL examples compose the URL as `https://api.payin.co.tz/api/v1/collection` (not `/api/v1/v1/collection`). Use the cURL-composed path as a clue only; obtain an official OpenAPI file or written confirmation before implementing.

The public documentation appears recently updated/crawled, but public docs are not a substitute for sandbox tests and signed provider onboarding.

## 5. Recommended next steps

1. Contact PayIn through the contact details on its official website and request sandbox merchant onboarding / technical support.
2. Request OpenAPI/Swagger or Postman collection, webhook retry and timestamp/replay policy, exact endpoint path composition, and written confirmation of marketplace/sub-merchant use.
3. Create sandbox credentials directly in PayIn's dashboard and store them only in Supabase Edge Function secrets / approved secret storage.
4. Build a separate PayIn adapter and callback endpoint behind feature flags; do not replace AzamPay or enable PayIn routing yet.
5. Run sandbox tests for success, failure, timeout, 409 open session, duplicate idempotency key, duplicate webhook, invalid HMAC, stale timestamp, wrong amount/currency/reference, webhook retry and provider status lookup outage.
6. Repair the known journal source_type constraint mismatch using a reviewed migration before attempting settlement.
7. Only after successful sandbox tests and commercial approval should the provider be considered for production.

## 6. Official contact information shown on PayIn website

The public website lists:
- Phone: `+255 758 460 813`
- Office: Masaki, Haile Selassie Road, Dar es Salaam
- Hours: Monday–Friday 08:00–18:00; Saturday 09:00–13:00
- Website: [PayIn](https://www.payin.co.tz/)

Confirm current contact routing and business hours on the official website before relying on them.

## Conclusion

PayIn's public documentation covers the technical primitives needed for a secure sandbox integration, including a collection status endpoint and HMAC-signed webhook design. Khan Market still needs a dedicated PayIn adapter, raw-body HMAC verification, provider status reconciliation, sandbox credentials and tests, plus the previously identified journal constraint migration. No production settings should be enabled until these are complete.
