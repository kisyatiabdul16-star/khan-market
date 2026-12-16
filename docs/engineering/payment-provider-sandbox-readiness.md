# Payment Provider Sandbox Readiness

**Project:** Khan Market  
**Last audited:** 2026-12-16  
**Scope:** AzamPay Tanzania sandbox pay-in, callback verification, and payment settlement.

## Current verified state

The following was inspected directly in the connected Supabase project:

- Three provider records exist (AzamPay, PayIn, Selcom); all are inactive.
- Three sandbox deployment records exist; all are inactive.
- The AzamPay sandbox deployment has the sandbox API base URL configured, but no credentials secret reference.
- All AzamPay sandbox provider-method mappings are disabled.
- All AzamPay sandbox pay-in capabilities are disabled.
- No payment attempts or payment rows exist.
- One historical AzamPay callback event exists. It is not evidence of a verified or settled payment.
- Provider routing for Tanzania / TZS / sandbox / Airtel returned no eligible route.

No provider was activated and no credentials, real payment, or live configuration was changed during this audit.

## Edge Function audit

### `initiate-payment`

- JWT verification is enabled.
- Requires `AZAMPAY_APP_NAME`, `AZAMPAY_CLIENT_ID`, and `AZAMPAY_CLIENT_SECRET`.
- Selects a provider route and requires an active sandbox deployment.
- Supports AzamPay method codes: `Airtel`, `Halopesa`, `Tigo`, `Mpesa`, and `Azampesa`.
- Treats a successful checkout response as pending, not as proof of received funds.
- Handles uncertain checkout outcomes without automatically retrying the charge.

### `azampay-callback`

- JWT verification is currently enabled. A provider webhook cannot be assumed to carry a Supabase user JWT; callback authentication must be deliberately designed before changing this setting.
- The function validates callback fields, matches external reference and amount, sanitizes sensitive fields, and stores the event as `not_verified`.
- It does not verify a provider signature, mark a payment successful, credit a wallet, or post a journal entry.
- Do not disable JWT verification until a provider-authenticity control is implemented and tested.

### `verify-payment`

- Currently a deliberate placeholder returning `PAYMENT_PROVIDER_NOT_CONFIGURED`.
- Must not be enabled by trusting the callback payload alone.

## Required implementation gates

1. Obtain AzamPay's current Tanzania sandbox integration specification from its official developer portal or support. Confirm the exact callback signature algorithm, signed fields, public-key retrieval/rotation procedure, callback status values, and payment-status lookup endpoint. Do not infer these from unofficial SDKs or examples.
2. Store sandbox credentials only in Supabase Edge Function secrets. Never commit credentials or place them in browser code.
3. Implement a callback verifier against the confirmed provider specification. Verify the signature over the exact raw/canonical data required by AzamPay; reject missing, malformed, invalid, or stale/replayed proof as appropriate. Keep callback storage separate from settlement.
4. Implement server-side payment verification using an authenticated provider status lookup or the provider's verified cryptographic callback, matched to the exact attempt, payment, external reference, amount, currency, and provider deployment.
5. Ensure the settlement RPC is called only after verified success. Keep idempotency and reconciliation checks intact; never settle on checkout acceptance alone.
6. Enable only the selected AzamPay sandbox deployment, method mapping, and capability after credentials and configuration are verified. Do not enable live mode during sandbox QA.

## Sandbox acceptance checklist

- [ ] Sandbox credentials are present as Edge Function secrets (values never logged).
- [ ] Provider confirms the callback contract and cryptographic verification details.
- [ ] Callback endpoint can receive a provider request without a user JWT while still rejecting unauthenticated/unverified events.
- [ ] Valid signature is accepted; invalid signature, missing signature, altered signed fields, wrong amount, wrong currency, wrong external reference, and replay are rejected or safely quarantined.
- [ ] Initiation creates exactly one attempt/payment for a stable idempotency key.
- [ ] Provider checkout acceptance leaves payment pending.
- [ ] Provider-confirmed success settles exactly once.
- [ ] Failed, cancelled, pending, timeout, and uncertain outcomes do not credit wallets.
- [ ] Seller payable, delivery partner payable, product commission, delivery commission, and journal entries reconcile exactly.
- [ ] Duplicate callbacks and duplicate verification requests do not create duplicate settlement entries.
- [ ] Refund/reversal and late-callback scenarios are tested.
- [ ] All test data is isolated and reconciled; no test secrets or customer personal data are committed.

## Official starting point

- AzamPay developer portal: https://azampay.com/developers

**Safety rule:** Until all required gates pass, keep the provider disabled and do not accept production payments through this integration.
