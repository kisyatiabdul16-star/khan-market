# Payment Provider Routing and Environment Isolation Review — 2026-12-17

## Scope

Read-only review of the live provider configuration model and routing RPC in project `idkeuyhlzhpqugbpntxk`:
- `payment_providers`
- `payment_provider_deployments`
- `payment_provider_methods`
- `payment_provider_capabilities`
- `payment_methods`
- `route_payment_provider(text,text,text,text,text)`
- Admin provider configuration RPCs and their execute privileges.

No provider settings, credentials, secrets, grants, rows, or schema were changed. No live payment was initiated.

## Executive result

**All configured providers are currently disabled.** The live database contains three provider records — AzamPay, PayIn, and Selcom — each marked inactive and configured as sandbox. Their sandbox deployments are inactive, their secret references are missing, and every listed payment method and routing capability is disabled.

No live-environment provider deployment, live provider method, or live routing capability was found in the inspected configuration. This is a safe fail-closed posture, but it also means payment collection and payout routing are not ready to operate.

## Current configuration observed

### Providers

| Provider | Provider environment | Active |
|---|---|---|
| AzamPay | sandbox | false |
| PayIn | sandbox | false |
| Selcom | sandbox | false |

### Deployments

| Provider | Environment | Active | API base URL | Secret reference |
|---|---|---:|---|---|
| AzamPay | sandbox | false | HTTPS sandbox URL | Missing |
| PayIn | sandbox | false | HTTPS sandbox URL | Missing |
| Selcom | sandbox | false | Not configured | Missing |

Only the presence/absence of `credentials_secret_ref` was inspected. Secret values were not retrieved.

### Methods and routing capabilities

- 12 provider-method mappings exist (four mobile money methods per provider).
- All 12 mappings are disabled.
- All 12 capabilities are disabled.
- All 12 capabilities are Tanzania (TZ), TZS, `payin`, sandbox, priority 100.
- No payout capability was found.
- No live-environment capability was found.
- One AzamPay M-Pesa mapping has a NULL provider-specific method code; other mappings have codes. Confirm the correct value against current provider documentation before enabling it.

## Routing RPC review

`public.route_payment_provider(country,currency,direction,environment,method)`:
- Is `STABLE SECURITY DEFINER` with an empty search_path.
- Joins capability, deployment, provider, provider-method mapping, and payment-method records.
- Requires capability enabled, deployment active, provider active, provider-method enabled, and payment method active.
- Filters the requested country, currency, direction, environment, and method.
- Orders matching providers by ascending priority, then provider code.
- EXECUTE is granted to `service_role`; neither `anon` nor `authenticated` can execute it.

A read-only routing invocation for Tanzania/TZS/sandbox M-Pesa returned zero rows, as expected because all matching records are disabled. A payout invocation also returned zero rows, consistent with no payout capabilities configured.

**Important:** this was a configuration-state check, not a positive provider-routing test. No provider is currently eligible to receive traffic.

## Admin RPC review

- `admin_get_provider_methods` checks `auth.uid()` and membership in `public.admins`; it returns provider/method configuration fields, not secret values.
- `admin_set_payment_provider_status` checks admin membership and only updates a provider whose provider-level environment is sandbox.
- `admin_set_provider_method_status` checks admin membership and only updates mappings where both provider and mapping environment are sandbox.
- These RPCs have `search_path=''`; execute is granted to authenticated and service_role, not anon.

The two status mutation RPCs are sandbox-only by design. Do not broaden them to live environments as part of routine testing.

## Structural observations and follow-up questions

1. `payment_providers` has a unique constraint on `provider_code` and a provider-level `environment` field, while `payment_provider_deployments` separately has one row per provider and environment. This mixes provider identity with deployment environment. Before enabling production, decide whether the provider-level environment column is legacy metadata or an intentional hard boundary. Ensure live and sandbox routing cannot be confused by joins or admin controls.
2. The routing RPC accepts an environment argument and joins deployment/capability on environment. That is a good separation point, but it should be backed by negative tests proving a sandbox request can never return a live deployment and vice versa.
3. Deployment secret references are missing for all three providers. Keep actual API secrets in Edge Function secrets or a dedicated secret manager; never put credential values in public tables, frontend code, logs, or GitHub.
4. Provider URLs must be official and environment-specific. The database currently enforces HTTPS when a URL is present, but HTTPS alone does not establish that a host is the legitimate provider host. Validate exact host allowlists in the trusted server-side adapter.
5. Do not activate the AzamPay M-Pesa mapping until its provider method code is confirmed by official current documentation.
6. No payout capability exists. Do not infer that seller withdrawals are integrated with a payment provider merely because withdrawal request/accounting tables exist.

## Required implementation sequence

1. Confirm the provider's official sandbox and production API hosts, auth flows, callback verification, and method identifiers from current provider documentation.
2. Store credentials only as managed secrets and use non-secret references in configuration.
3. Resolve provider identity versus deployment environment semantics and document a strict sandbox/live routing invariant.
4. Add automated negative routing tests for cross-environment isolation, inactive provider, inactive deployment, disabled method, disabled capability, unsupported currency/country/direction, and priority fallback.
5. Add provider-specific health checks that do not initiate real payments.
6. Implement provider verification and settlement only after callback signature verification and the previously identified journal constraint migration are complete.
7. Keep payout routing disabled until a separate payout-provider integration, verification, reconciliation, and recovery model is implemented.

## Verification limits

- Catalog/schema/configuration inspection only.
- No provider API credentials were read.
- No HTTP request was sent to a provider.
- No sandbox or live transaction was initiated.
- No positive routing path was tested because all capabilities are disabled.
- No automated cross-environment test suite was run.
- The review does not establish provider contractual approval or production account readiness.

## Final assessment

Provider routing is currently fail-closed. That is the correct state while callback cryptographic verification, settlement constraint repair, provider secrets, and positive/negative integration tests remain incomplete. Keep all providers and capabilities disabled until the listed prerequisites are met.
