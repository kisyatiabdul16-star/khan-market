"""Pure model tests for refund caps, idempotency and reconciliation batch uniqueness.

These tests do not exercise PostgreSQL, RPCs, locks, RLS or journal posting.
"""
import unittest
from dataclasses import dataclass, field


class Reject(ValueError):
    pass


@dataclass
class CreditLedger:
    recognized_revenue: dict
    credited: dict = field(default_factory=dict)
    events: dict = field(default_factory=dict)
    receipts: dict = field(default_factory=dict)

    def credit(self, event_id, sale_id, amount_minor, physical_receipt_id=None):
        if not event_id or not sale_id or not isinstance(amount_minor, int) or amount_minor <= 0:
            raise Reject("invalid credit")
        payload = (sale_id, amount_minor, physical_receipt_id)
        if event_id in self.events:
            if self.events[event_id] != payload:
                raise Reject("idempotency payload mismatch")
            return "replay"
        if sale_id not in self.recognized_revenue:
            raise Reject("unknown sale")
        if self.credited.get(sale_id, 0) + amount_minor > self.recognized_revenue[sale_id]:
            raise Reject("credit exceeds recognized revenue")
        if physical_receipt_id:
            if physical_receipt_id in self.receipts:
                raise Reject("physical return receipt already consumed")
            self.receipts[physical_receipt_id] = event_id
        self.events[event_id] = payload
        self.credited[sale_id] = self.credited.get(sale_id, 0) + amount_minor
        return "posted"


@dataclass
class ReconciliationRegistry:
    batches: dict = field(default_factory=dict)
    source_ids: set = field(default_factory=set)

    def post(self, seller_id, period, batch_key, source_ids, amount_minor):
        if not seller_id or not period or not batch_key or not source_ids:
            raise Reject("missing batch identity")
        if not isinstance(amount_minor, int) or amount_minor < 0:
            raise Reject("amount must be non-negative minor units")
        identity = (seller_id, period, batch_key)
        payload = (tuple(sorted(source_ids)), amount_minor)
        if identity in self.batches:
            if self.batches[identity] != payload:
                raise Reject("batch idempotency mismatch")
            return "replay"
        if len(set(source_ids)) != len(source_ids):
            raise Reject("duplicate source inside batch")
        if self.source_ids.intersection(source_ids):
            raise Reject("source already reconciled")
        self.batches[identity] = payload
        self.source_ids.update(source_ids)
        return "posted"


class RefundIdempotencyAndCapsTests(unittest.TestCase):
    def setUp(self):
        self.ledger = CreditLedger({"sale-1": 10000})

    def test_partial_credits_cannot_exceed_original_revenue(self):
        self.ledger.credit("r1", "sale-1", 4000)
        self.ledger.credit("r2", "sale-1", 6000)
        with self.assertRaisesRegex(Reject, "exceeds"):
            self.ledger.credit("r3", "sale-1", 1)

    def test_exact_event_replay_does_not_double_credit(self):
        self.assertEqual(self.ledger.credit("r1", "sale-1", 2500), "posted")
        self.assertEqual(self.ledger.credit("r1", "sale-1", 2500), "replay")
        self.assertEqual(self.ledger.credited["sale-1"], 2500)

    def test_same_event_with_changed_payload_fails_closed(self):
        self.ledger.credit("r1", "sale-1", 2500)
        with self.assertRaisesRegex(Reject, "payload mismatch"):
            self.ledger.credit("r1", "sale-1", 2600)

    def test_duplicate_physical_return_receipt_rejected(self):
        self.ledger.credit("r1", "sale-1", 1000, "receipt-9")
        with self.assertRaisesRegex(Reject, "already consumed"):
            self.ledger.credit("r2", "sale-1", 1000, "receipt-9")

    def test_zero_negative_and_non_integer_credits_rejected(self):
        for amount in (0, -1, 1.5):
            with self.subTest(amount=amount), self.assertRaises(Reject):
                self.ledger.credit("r" + str(amount), "sale-1", amount)

    def test_unknown_sale_rejected(self):
        with self.assertRaisesRegex(Reject, "unknown sale"):
            self.ledger.credit("r1", "missing", 100)


class ReconciliationBatchIdempotencyTests(unittest.TestCase):
    def setUp(self):
        self.registry = ReconciliationRegistry()

    def test_exact_batch_replay_is_idempotent(self):
        args = ("seller-1", "2026-12", "batch-1", ["p1", "p2"], 7500)
        self.assertEqual(self.registry.post(*args), "posted")
        self.assertEqual(self.registry.post(*args), "replay")
        self.assertEqual(len(self.registry.source_ids), 2)

    def test_same_batch_key_changed_payload_rejected(self):
        self.registry.post("seller-1", "2026-12", "batch-1", ["p1"], 100)
        with self.assertRaisesRegex(Reject, "idempotency mismatch"):
            self.registry.post("seller-1", "2026-12", "batch-1", ["p1"], 101)

    def test_source_cannot_be_counted_in_two_batches(self):
        self.registry.post("seller-1", "2026-12", "batch-1", ["p1"], 100)
        with self.assertRaisesRegex(Reject, "already reconciled"):
            self.registry.post("seller-1", "2026-12", "batch-2", ["p1"], 100)

    def test_duplicate_source_within_batch_rejected(self):
        with self.assertRaisesRegex(Reject, "inside batch"):
            self.registry.post("seller-1", "2026-12", "batch-1", ["p1", "p1"], 200)

    def test_batch_identity_is_seller_and_period_scoped(self):
        self.registry.post("seller-1", "2026-12", "batch-1", ["p1"], 100)
        self.assertEqual(
            self.registry.post("seller-2", "2026-12", "batch-1", ["p2"], 200),
            "posted",
        )

    def test_missing_identity_and_invalid_amount_rejected(self):
        with self.assertRaises(Reject):
            self.registry.post("", "2026-12", "b", ["p1"], 100)
        with self.assertRaises(Reject):
            self.registry.post("seller-1", "2026-12", "b", ["p1"], -1)


if __name__ == "__main__":
    unittest.main(verbosity=2)
