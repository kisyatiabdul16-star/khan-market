# Refund Engine — pgTAP and Acceptance Test Plan

Status: planned test coverage; no refund implementation or production data changes have been made.

## Test fixture rules

- Run only in a dedicated Supabase test project or isolated local database.
- Never use live customer orders, Abas store, production products, seller wallets, provider credentials, or production payment records as fixtures.
- Use deterministic synthetic stores, sellers, customers, payment attempts, payments, commission snapshots, delivery snapshots, partner ledger entries, and chart accounts.
- Wrap database tests in transactions and roll back fixtures.
- Use independent database sessions for concurrency tests; a single-session test cannot prove row-lock serialization.

## A. Authorization and exposure

1. Anonymous role cannot read, insert, update, or delete any private refund table.
2. Authenticated non-admin cannot approve, reject, or list internal refund audit records.
3. A seller cannot create a provider-confirmed or posted refund by directly changing a table.
4. A seller cannot approve their own refund request unless an explicitly documented policy permits it; default policy is separation of duties.
5. Admin RPC derives reviewer identity from `auth.uid()`; caller-supplied reviewer IDs are ignored or rejected.
6. Service-role provider posting is not executable by anon/authenticated.
7. Guest customer claim cannot be authorized using phone number alone.
8. SECURITY DEFINER functions have empty search_path, fully qualified references, narrow EXECUTE grants, and explicit in-function authorization.
9. No provider secret, service_role key, or raw sensitive callback payload is stored in client-readable tables.

## B. Payment eligibility and request validation

10. Refund cannot be opened for pending, processing, failed, cancelled, disputed, reversed, or unverified payment.
11. Refund can be requested for succeeded or partially_refunded payment only.
12. Currency must match the original payment and all settlement snapshots.
13. Amount must be positive and within the remaining refundable amount.
14. Unknown component type, unsupported currency precision, malformed reason, or missing idempotency key is rejected.
15. Request key reused with identical payload returns the original request.
16. Request key reused with a different payload fails with an idempotency conflict.
17. A payment with inconsistent product/delivery snapshot totals is rejected for manual review, not silently recalculated.

## C. Commission and seller wallet accounting

18. Product-only full refund reverses seller net and product commission separately.
19. Product partial refund allocates commission from the immutable payment commission snapshot, not the current commission configuration.
20. Multiple partial refunds reconcile exactly to the original snapshot when the remaining balance is fully refunded.
21. Rounding at the smallest supported currency unit is deterministic and documented.
22. Seller wallet refund debit equals seller-net reversal, not gross customer refund.
23. A product-only refund does not debit delivery partner payable.
24. A refund cannot create duplicate wallet refund debit for the same refund component.
25. If seller proceeds were already withdrawn, a recovery receivable is created and future withdrawals are blocked/offset according to policy; original withdrawal remains immutable.
26. Seller wallet and journal postings are atomic: either all required ledger entries post, or none do.

## D. Delivery component accounting

27. Delivery-only refund uses the delivery settlement snapshot.
28. Mixed product + delivery refund creates distinct component allocations and balanced accounting.
29. Product-only refund leaves partner payable unchanged.
30. Delivery charge is not refunded when delivery was fulfilled and policy says it is non-refundable.
31. If delivery is cancelled before partner service, partner payable and delivery commission are reversed according to the approved delivery refund amount.
32. If partner payable was already paid, create partner recovery receivable; do not delete or rewrite payout.
33. Partner and seller recovery ledgers cannot be cross-posted to another store or partner.

## E. Provider verification and idempotency

34. Invalid provider signature is rejected.
35. Provider mismatch, environment mismatch, original transaction mismatch, amount mismatch, or currency mismatch is rejected.
36. Duplicate provider callback for the same external refund reference does not post twice.
37. Same provider reference with conflicting amount or currency is quarantined for review.
38. Provider timeout leaves refund in submitted/needs_review state and does not post financial entries.
39. A failed provider refund releases reserved refundable capacity.
40. Provider-confirmed refund is posted only once, using a stable idempotency key and unique ledger/journal linkage.

## F. Concurrency and limits

41. Two simultaneous refund requests whose sum is within the remaining amount both succeed.
42. Two simultaneous refund requests whose sum exceeds the remaining amount cannot both reserve successfully.
43. Two simultaneous callbacks for one refund produce exactly one financial posting.
44. A cancelled/rejected/failed request releases its reservation exactly once.
45. A request cannot transition backwards from posted to submitted or approved.
46. Total reserved + submitted + provider-confirmed + posted amounts never exceed original captured payment amount.

## G. Journal and reconciliation

47. Every posted refund journal entry balances to zero.
48. Journal source type is `refund`; source reference uniquely identifies the refund request.
49. Multiple partial refunds against one payment can each post as separate journal entries.
50. Duplicate journal posting for one refund is blocked.
51. Original posted settlement journal and journal lines remain unchanged.
52. Refund journal, seller wallet ledger, partner/recovery ledger, payment refunded amount, and provider verification reconcile exactly.
53. A full refund updates payment status to `refunded`; a partial refund updates it to `partially_refunded`.
54. Status is not marked refunded until provider verification and all required accounting postings commit atomically.

## H. Migration and release gates

- Resolve database/GitHub migration history drift before applying any new schema migration.
- Fix the existing journal source-type constraint mismatch in a dedicated migration.
- Run the full existing test suite before and after the refund migration.
- Run pgTAP authorization, idempotency, concurrency, accounting, and reconciliation tests.
- Run Supabase security and performance advisors; investigate every external-facing finding.
- Verify function grants and private-schema exposure from anon, authenticated, and service_role contexts.
- Deploy to a dedicated test project first; require a signed-off reconciliation report before production promotion.

## Acceptance criteria

A refund feature is not production-ready until all tests pass, provider verification is authenticated, refund capacity is concurrency-safe, all ledger/journal effects are atomic and idempotent, seller/partner recovery is explicit, and the migration history is reconciled. A UI status label alone is not evidence that a refund has been executed.
