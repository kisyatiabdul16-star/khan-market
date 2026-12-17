# AzamPay Official API Contract Audit — Public Documentation Review

**Date:** 2026-12-17  
**Project:** Khan Market  
**Scope:** Publicly accessible AzamPay developer/product pages and publicly published SDK documentation, compared against the payment verification requirements in Khan Market.  
**Safety:** Research only. No credentials accessed, no provider API requests, no callback tests, no payment changes, and no production configuration changes.

## Executive conclusion

AzamPay publicly confirms that it provides REST APIs, a sandbox environment, developer documentation, payment collections and disbursements. However, the detailed developer portal at `developerdocs.azampay.co.tz` was not accessible to this review tool, and the public marketing pages do not expose the technical contract required to safely implement Khan Market's collection-payment reconciliation.

**Do not implement a guessed collection-status endpoint or callback signature verifier from third-party examples.** Obtain the current API specification and callback-signing instructions directly from the authenticated AzamPay developer portal or AzamPay technical support.

## 1. Official AzamPay information verified

AzamPay's official developer page states that it offers RESTful APIs, a sandbox environment, live API examples and developer support. It links to its developer documentation portal.  
Source: [AzamPay Developers](https://azampay.com/developers).

AzamPay's official Payment Gateway API page describes payment collection and disbursement, supported wallet/bank/card rails, and automated allocation/reconciliation. It also links to the same developer documentation portal.  
Source: [AzamPay Payment Gateway API](https://azampay.com/products/payment-gateway).

The linked developer portal hostname is `developerdocs.azampay.co.tz`. Direct access to that portal was unsuccessful in this research environment. Therefore no endpoint path, request body, response schema, authentication scope, signing algorithm, public-key URL, or transaction-finality rule is asserted here.

## 2. Important distinction: collection vs disbursement status

A publicly published Dart SDK documents a Tanzania `transactionStatus` operation at `GET /api/v1/azampay/transactionstatus`, requiring `pgReferenceId` and `bankName`, and describes it specifically as **disbursement transaction status**. This is not evidence that it can query a customer collection/MNO checkout payment.  
Source: [TzTransactionStatusEndpoint documentation](https://pub.dev/documentation/azampay/latest/azampay/TzTransactionStatusEndpoint-class.html).

The SDK also lists mobile-money checkout as a distinct operation from disbursement status.  
Source: [TanzaniaApi documentation](https://pub.dev/documentation/azampay/latest/azampay/TanzaniaApi-class.html).

**Implementation consequence:** do not use the documented disbursement status endpoint as the reconciliation lookup for Khan Market customer collections unless AzamPay explicitly confirms that the same endpoint supports collection references and specifies the correct request/response semantics.

The SDK is third-party documentation, not an authoritative replacement for AzamPay's current portal specification.

## 3. Callback signature contract remains unverified

The public official AzamPay pages reviewed do not publish:
- whether all collection callbacks are signed;
- exact callback signature header/body field;
- exact canonical message bytes and field ordering;
- signature algorithm and padding/digest;
- public-key retrieval endpoint, key format and rotation/cache policy;
- whether missing signatures are ever permitted;
- replay/duplicate delivery semantics and retry schedule;
- callback IP ranges or any additional transport authentication.

Third-party integration material describes possible RSA callback conventions, but it is not an authoritative source and must not be copied into production without provider confirmation.

Khan Market's deployed `azampay-callback` currently stores events as `not_verified` and deliberately does not settle funds. Keep this security boundary until the exact signature contract is confirmed and independently tested.

## 4. Questions to obtain from AzamPay before coding

Request the current collection/MNO checkout OpenAPI or Postman collection and written answers to:

1. What is the official **collection payment status lookup** endpoint for a transaction created through MNO checkout?
2. Does lookup use the merchant's `externalreference`, AzamPay `transid`, `utilityref`, or another identifier?
3. What authentication token audience/scope and environment-specific host are required?
4. What are the exact response fields and values for pending, successful, failed, cancelled, expired, reversed and unknown?
5. Which response field is the authoritative provider transaction ID?
6. Is the amount returned in TZS and represented as an integer, decimal, or string? What exact matching rules apply?
7. What is the official callback signature algorithm, canonical payload construction, signature encoding and header/body field?
8. What is the public-key URL, key format, key rotation procedure and cache/expiry guidance?
9. Are callbacks signed for every collection rail and every event status? Are unsigned callbacks possible?
10. What are callback retry, ordering and replay semantics? Is there a provider event ID?
11. What are sandbox test scenarios for delayed success, timeout, duplicate callback, invalid signature, unknown reference and conflicting amount?
12. What is the provider's finality rule for failed/not-found status, and how long can a pending transaction remain pending?

AzamPay's official public page lists `info@azampay.co.tz` and `+255 746 000 000` as contact details. Verify current support routing when requesting the developer contract. Source: [AzamPay Developers](https://azampay.com/developers).

## 5. Khan Market implementation decisions

Until AzamPay answers the questions above:

- Keep `verify-payment` fail-closed; do not change its 503 stub into a guessed provider call.
- Keep callback JWT configuration unchanged until a separately designed public webhook verifies the provider signature before trusting the payload.
- Store callbacks as unverified evidence only.
- Do not update payments, attempts, wallets, commissions or journals based solely on callback contents.
- Do not interpret provider checkout acceptance as payment success.
- Do not release an active attempt or create a second checkout while the original provider result is uncertain.
- Keep the admin exception-review queue available for manual investigation.
- Implement provider lookup only after confirming the collection-specific endpoint and finality semantics in the official contract.

## 6. Readiness assessment

| Capability | Current evidence |
|---|---|
| Official developer portal exists | Confirmed |
| Official sandbox is offered | Confirmed |
| Official collection API exists | Confirmed at product level |
| Exact collection status lookup contract | Not verified |
| Exact callback signature contract | Not verified |
| Public-key retrieval/rotation contract | Not verified |
| Callback replay/finality semantics | Not verified |
| Safe automated reconciliation implementation | Blocked pending contract |

## Conclusion

**The correct next step is provider-contract confirmation, not code deployment.** Once AzamPay supplies the current collection status and callback-signature specifications, Khan Market can implement a narrow server-side verifier, durable reconciliation worker and failure-injection tests without guessing critical payment-security behavior.

This document records what was publicly verifiable on 2026-12-17. It does not claim that the provider's authenticated developer documentation contains no such endpoints; the portal was not accessible during this review.
