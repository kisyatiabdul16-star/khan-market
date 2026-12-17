# Khan Market Refund Engine — Architecture Design

Status: design baseline only. This document does not represent a deployed database change.

## Goals

Implement auditable, idempotent refunds for verified payments while preserving the original payment, wallet, partner-payable, and journal history. Support product-only refunds, delivery-only refunds, and mixed refunds. Support partial and full refunds in TZS first, while keeping currency explicit.

## Existing settlement contract

- `payments.amount` is the full captured checkout amount.
- `orders.total_amount` is the product subtotal.
- `payment_commission_snapshots.gross_amount` is the product subtotal only.
- `payment_commission_snapshots` is the immutable source for product commission rate, commission amount, and seller net amount.
- `private.payment_delivery_settlement_snapshots` separates product subtotal, delivery charge, seller net, product commission, partner payable, and delivery commission.
- Seller wallet available balance is calculated from sale credits less commission, refund, withdrawal, and adjustment debits.
- Delivery partner payable is tracked separately from seller wallet accounting.
- Posted journal entries are immutable; corrections must be new journal entries.

## Accounting invariants

1. A refund can only be initiated against a payment whose provider settlement is verified and whose payment status is `succeeded` or `partially_refunded`.
2. Sum of reserved, processing, provider-confirmed, and completed refund amounts must never exceed the original captured amount. Enforce this while holding a row lock on the payment, not with a standalone CHECK constraint.
3. Every request has a client idempotency key unique within its payment. Reuse with a different payload must fail.
4. Product refund allocation uses the immutable commission snapshot, never the current commission configuration.
5. For product refund amount P, calculate the commission reversal proportionally from the original product subtotal and snapshot commission. Calculate seller reversal as P minus commission reversal. Use deterministic currency rounding; the final full refund must reconcile exactly to the snapshot totals.
6. Delivery refund allocation uses the immutable delivery settlement snapshot. Reverse partner payable and delivery commission only for the amount of delivery charge actually approved for refund and only according to the delivery service/payout state.
7. Do not debit seller wallet by the gross product refund. The seller originally received seller-net only. Reverse seller-net in the seller wallet and reverse platform commission separately in the journal.
8. If seller or delivery partner proceeds were already paid out, preserve the payout record and create an explicit recovery/receivable balance. Do not erase or rewrite the original payout.
9. Never edit or delete posted journal entries. Post a new balanced journal entry for each refund.
10. Provider callback data is not proof by itself. Verify provider signature/authenticity and correlate provider, environment, original transaction, amount, and currency before posting a refund as complete.

## Proposed private data model

- `private.refund_requests`: one request per payment/idempotency key; requested amount, currency, reason, requester, lifecycle status, timestamps.
- `private.refund_components`: product and/or delivery component amounts and their calculated seller, commission, and partner reversals. Initially one aggregate row per component type per request; item-level returns require a later normalized return-line model.
- `private.refund_approvals`: append-only admin decisions; reviewer identity must come from `auth.uid()`, never from a caller-supplied reviewer ID.
- `private.refund_provider_verifications`: provider/environment/external refund reference, verified amount/currency, evidence digest, verification timestamp, and verification state. Do not store provider secrets or unnecessary raw callback payloads.
- `private.refund_ledger_entries`: unique link from each refund component to its wallet, partner recovery/payable, and journal posting effects.

Add explicit `refund_id` and `refund_component_id` linkage to wallet refund debit rows (or enforce an equivalent unique refund ledger table) so each component can be posted at most once. Add a unique idempotency constraint for each component/ledger effect.

## Lifecycle

`requested -> approved -> submitted -> provider_confirmed -> posted`

Terminal or exception states: `rejected`, `cancelled`, `failed`, `needs_review`.

Only approved/submitted/provider-confirmed refunds reserve refundable capacity. A failed, cancelled, or rejected request releases its reservation. State transitions must occur through narrowly scoped RPCs; clients must not update status columns directly.

## Journal posting

Use `source_type = 'refund'` and a unique `source_reference` based on the refund request ID. This allows multiple distinct partial refunds against one payment while preventing duplicate posting for the same refund. Each refund journal must balance exactly.

For a product-only full refund of a 100,000 TZS product with a 5% commission snapshot:
- Debit seller payable: 95,000 TZS
- Debit commission revenue: 5,000 TZS
- Credit payment clearing/provider cash: 100,000 TZS

The seller wallet `refund_debit` is 95,000 TZS, not 100,000 TZS.

Delivery reversals are separate journal components. Do not reverse delivery partner payable automatically for a product-only refund. If partner payable has already been paid, record a partner recovery receivable instead of deleting payout history.

## Security model

- Keep refund tables in the non-exposed `private` schema; no direct client table grants.
- Enable RLS as defense in depth. No blanket client policies for internal financial tables.
- Use `SECURITY DEFINER` only where necessary, with `SET search_path = ''`, fully qualified object names, strict EXECUTE grants, and explicit in-function authorization.
- Admin review RPCs follow the existing pattern: derive actor from `auth.uid()`, verify membership in `public.admins`, validate bounded inputs, and write an audit event.
- Provider verification and final financial posting are service-role operations only.
- Guest orders have nullable `customer_id`; a phone number alone is insufficient to authorize a refund claim. Require OTP/verified claim or admin-mediated handling.

## Required migration sequence

1. Reconcile migration history: the live database records migration versions that are not present in the current `main` migration directory. Recover the exact source migrations or document and resolve the drift before adding more migrations.
2. Repair `journal_entries_source_type_check` to permit the already-used `payment_settlement` source type, with a validated constraint.
3. Add refund tables, constraints, indexes, private-schema privileges, and audit structures.
4. Add admin approval and read RPCs.
5. Add service-role provider verification and idempotent posting RPCs.
6. Add seller and delivery-partner recovery ledgers and withdrawal-offset rules.
7. Add pgTAP tests for concurrency, over-refund prevention, duplicate callbacks, partial/full refunds, guest claims, delivery-only/mixed refunds, already-paid seller/partner proceeds, and balanced journals.
8. Deploy to a dedicated test project first. Only promote after tests and advisors pass.

## Current blockers

- The journal source-type CHECK currently rejects `payment_settlement`, while settlement functions attempt to insert it. This can make settlement fail transactionally.
- The live migration history and GitHub `main` migration directory are not fully aligned. Do not push new schema migrations until the exact missing source files and naming history are reconciled.
- No production refund tables/functions have been deployed yet.
