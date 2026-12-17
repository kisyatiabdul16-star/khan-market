# AzamPay Auth and Payment-Partners Edge Function Security Review

**Date:** 2026-12-17  
**Project:** `idkeuyhlzhpqugbpntxk`  
**Scope:** Read-only review of deployed `azampay-auth` v7 and `azampay-payment-partners` v1, their recovered GitHub source, and exposed request/response behavior visible in source.

## Executive summary

Both deployed functions currently have Supabase JWT verification enabled. The tracked GitHub source matches the deployed function source after removing the repository's recovery-note header. Neither function was changed or redeployed during this review.

The functions are sandbox-only and do not initiate a customer payment or settle a payment. However, they make outbound provider-authentication calls on demand and have no explicit application-level rate limit, upstream timeout, or response-size bound. The auth endpoint also has wildcard CORS and returns a small amount of provider-configuration status information. These are hardening issues; CORS is not an authorization boundary.

## Verified deployment and source alignment

| Function | Deployed version | Supabase JWT verification | Source alignment |
|---|---:|---|---|
| `azampay-auth` | 7 | Enabled | Tracked source matches deployed source after removing recovery header |
| `azampay-payment-partners` | 1 | Enabled | Tracked source matches deployed source after removing recovery header |

The deployed bundle `ezbr_sha256` is recorded in deployment metadata, but it is not treated as a source-file SHA-256 comparison. This review does not claim a bundle-hash equivalence.

## Findings

### 1. No application-level rate limiting — medium

Both endpoints can be called repeatedly by any caller who can present a valid Supabase JWT. Each call can trigger a new request to the AzamPay sandbox authentication endpoint. The partners endpoint then makes a second upstream request.

**Risk:** unnecessary provider traffic, resource consumption, and possible provider throttling or credential lockout under repeated calls.

**Recommendation:** add server-side rate limiting keyed by authenticated user and/or trusted operational role, with a global provider-call budget. Consider caching the partner directory for a short, documented period. Do not rely on CORS or frontend hiding.

### 2. Missing explicit upstream timeouts — medium

The two `fetch` calls in each function do not pass an `AbortSignal` or another explicit timeout.

**Risk:** slow or stalled provider responses can keep function invocations occupied longer than necessary.

**Recommendation:** use bounded timeouts for both authentication and partner retrieval, classify timeout errors separately, and never retry credential-bearing requests without a deliberate retry policy.

### 3. Missing response-size and content-type bounds — medium

Both functions call `response.json()` without first checking that the upstream content type is JSON or limiting the response body size.

**Risk:** malformed or unexpectedly large upstream responses can cause unnecessary memory/CPU use or confusing error handling.

**Recommendation:** check expected content types, impose a conservative maximum response size, and validate the minimal response schema before using or returning it.

### 4. Auth endpoint has wildcard CORS and exposes configuration-presence checks — low

`azampay-auth` returns `Access-Control-Allow-Origin: *` and reports booleans indicating whether the app name, client ID, and client secret are configured.

**Risk:** CORS does not bypass JWT verification, but wildcard CORS allows browser origins to read responses when a caller has valid credentials. The `checks` object also provides a small configuration oracle.

**Recommendation:** restrict CORS to the actual deployed frontend origins and remove the `checks` response unless there is a documented operational need. Never return the provider token or credential values.

### 5. Repeated provider authentication; no token caching — low/medium

The partners endpoint obtains a new AzamPay access token for every request. The separate auth endpoint independently performs the same authentication call.

**Risk:** duplicated provider load and increased exposure to provider throttling. It also creates two operational routes for essentially the same credential check.

**Recommendation:** consolidate provider authentication behind one internal helper and use a short-lived, server-side token cache only if AzamPay's documented expiry and rotation behavior support it. Never cache tokens in browser storage or return them to clients.

### 6. Fixed sandbox upstream hosts — positive control, with a deployment caveat

Both functions use hard-coded AzamPay sandbox hosts. This prevents caller-controlled upstream URLs and avoids a straightforward SSRF parameter.

**Recommendation:** preserve strict host allowlisting. Do not switch to production endpoints or introduce a caller-supplied base URL until AzamPay has confirmed the production contract and the project has completed sandbox verification and explicit activation approval.

## Controls that are present

- Supabase gateway JWT verification is enabled for both deployed functions.
- Only POST is accepted, apart from OPTIONS preflight.
- Provider credentials are read from server-side environment variables.
- Provider access tokens are not returned in the HTTP response.
- Upstream URLs are fixed constants, not caller-controlled.
- Error responses do not include credential values or raw provider response bodies.
- The partners endpoint identifies its response as sandbox.
- The functions do not directly update payment rows, wallets, journal entries, or order state.

## Not established by this source review

- Whether the JWT caller is restricted to a trusted Khan Market operator role. Gateway JWT verification proves token validity, not business-role authorization.
- Whether provider credentials are currently present, valid, or sandbox-only. No secret values were read.
- Whether AzamPay permits the exact partner endpoint and authentication response shape in the current account.
- Whether the provider imposes its own rate limits or token expiry guarantees.
- Runtime behavior under malformed, oversized, delayed, or adversarial upstream responses. No live provider calls or load tests were performed.

## Priority remediation plan

1. Confirm the intended caller role for both endpoints; enforce a server-side role/permission check if these are operational-only functions.
2. Add bounded upstream timeouts, content-type checks, response-size limits, and minimal schema validation.
3. Add per-user and global rate limiting; cache the partner directory where contractually safe.
4. Restrict auth endpoint CORS to the real frontend origin(s), and remove configuration-presence details from client responses.
5. Consolidate authentication logic and document token expiry/cache behavior from official AzamPay guidance.
6. Run sandbox tests with approved credentials, then review logs and provider throttling behavior before any production activation.

## Change and safety record

- No database schema or rows changed.
- No Supabase secrets or provider configuration read or changed.
- No payment initiated and no wallet/journal/order data changed.
- No Edge Function redeployed.
- This is a source-level security review, not a penetration test or runtime certification.
