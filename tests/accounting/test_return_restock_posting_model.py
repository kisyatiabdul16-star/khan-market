"""Return restock inventory posting math and idempotency model.

Pure Python reference model; not a PostgreSQL integration test.
"""
import unittest
from dataclasses import dataclass


class PostingRejected(ValueError):
    pass


@dataclass(frozen=True)
class StockMovement:
    movement_type: str
    on_hand_delta: int
    blocked_delta: int
    request_id: str


class ReturnRestockPostingModel:
    def __init__(self, store_id, on_hand, reserved=0, blocked=0):
        if min(on_hand, reserved, blocked) < 0 or reserved + blocked > on_hand:
            raise PostingRejected("invalid opening stock balance")
        self.store_id = store_id
        self.on_hand = on_hand
        self.reserved = reserved
        self.blocked = blocked
        self.events = {}
        self.movements = []

    @property
    def available(self):
        return self.on_hand - self.reserved - self.blocked

    def post_inspection(self, actor_store, delivery_store, good, damaged, lost, request_id):
        if actor_store != self.store_id or delivery_store != self.store_id:
            raise PostingRejected("cross-store reference rejected")
        quantities = (good, damaged, lost)
        if any(isinstance(q, bool) or not isinstance(q, int) or q < 0 for q in quantities):
            raise PostingRejected("quantities must be non-negative integers")
        if sum(quantities) <= 0:
            raise PostingRejected("at least one inspected unit required")
        if not request_id:
            raise PostingRejected("request id required")
        payload = (good, damaged, lost, self.store_id)
        if request_id in self.events:
            old_payload, old_result = self.events[request_id]
            if old_payload != payload:
                raise PostingRejected("idempotency payload mismatch")
            return old_result

        on_hand_delta = good + damaged
        blocked_delta = damaged
        after_on_hand = self.on_hand + on_hand_delta
        after_blocked = self.blocked + blocked_delta
        if after_on_hand > 9223372036854775807:
            raise PostingRejected("stock overflow")
        if self.reserved + after_blocked > after_on_hand:
            raise PostingRejected("stock allocation invariant failed")

        movement = None
        if on_hand_delta:
            movement = StockMovement(
                "return", on_hand_delta, blocked_delta, request_id
            )
            self.movements.append(movement)
            self.on_hand = after_on_hand
            self.blocked = after_blocked

        result = {
            "good_restocked": good,
            "damaged_quarantined": damaged,
            "lost_recorded": lost,
            "movement": movement,
            "available_delta": good,
        }
        self.events[request_id] = (payload, result)
        return result


class ReturnRestockPostingTests(unittest.TestCase):
    def test_good_units_increase_saleable_available_stock(self):
        m = ReturnRestockPostingModel("store-a", on_hand=10, reserved=2, blocked=1)
        result = m.post_inspection("store-a", "store-a", 3, 0, 0, "req-1")
        self.assertEqual(m.on_hand, 13)
        self.assertEqual(m.available, 10)
        self.assertEqual(result["available_delta"], 3)
        self.assertEqual(m.movements[0].movement_type, "return")

    def test_damaged_units_increase_on_hand_and_blocked_not_available(self):
        m = ReturnRestockPostingModel("store-a", on_hand=10, reserved=2, blocked=1)
        result = m.post_inspection("store-a", "store-a", 0, 3, 0, "req-2")
        self.assertEqual(m.on_hand, 13)
        self.assertEqual(m.blocked, 4)
        self.assertEqual(m.available, 7)
        self.assertEqual(result["available_delta"], 0)
        self.assertEqual(m.movements[0].blocked_delta, 3)

    def test_mixed_good_damaged_lost_preserves_quantity_disposition(self):
        m = ReturnRestockPostingModel("store-a", on_hand=20, reserved=4, blocked=2)
        result = m.post_inspection("store-a", "store-a", 2, 1, 2, "req-3")
        self.assertEqual((m.on_hand, m.blocked, m.available), (23, 3, 16))
        self.assertEqual(
            (result["good_restocked"], result["damaged_quarantined"], result["lost_recorded"]),
            (2, 1, 2),
        )

    def test_lost_only_creates_inspection_record_not_stock_movement(self):
        m = ReturnRestockPostingModel("store-a", on_hand=8)
        result = m.post_inspection("store-a", "store-a", 0, 0, 2, "req-4")
        self.assertEqual((m.on_hand, m.blocked, m.available), (8, 0, 8))
        self.assertIsNone(result["movement"])
        self.assertEqual(len(m.movements), 0)

    def test_exact_retry_does_not_duplicate_movement(self):
        m = ReturnRestockPostingModel("store-a", on_hand=5)
        first = m.post_inspection("store-a", "store-a", 2, 1, 0, "req-5")
        replay = m.post_inspection("store-a", "store-a", 2, 1, 0, "req-5")
        self.assertIs(first, replay)
        self.assertEqual(len(m.movements), 1)
        self.assertEqual(m.on_hand, 8)

    def test_same_request_key_with_changed_payload_is_rejected(self):
        m = ReturnRestockPostingModel("store-a", on_hand=5)
        m.post_inspection("store-a", "store-a", 2, 0, 0, "req-6")
        with self.assertRaisesRegex(PostingRejected, "payload mismatch"):
            m.post_inspection("store-a", "store-a", 1, 1, 0, "req-6")

    def test_cross_store_actor_or_delivery_is_rejected(self):
        m = ReturnRestockPostingModel("store-a", on_hand=5)
        with self.assertRaisesRegex(PostingRejected, "cross-store"):
            m.post_inspection("store-b", "store-a", 1, 0, 0, "req-7")
        with self.assertRaisesRegex(PostingRejected, "cross-store"):
            m.post_inspection("store-a", "store-b", 1, 0, 0, "req-8")

    def test_invalid_negative_or_boolean_quantities_are_rejected(self):
        m = ReturnRestockPostingModel("store-a", on_hand=5)
        for q in (-1, True, 1.5):
            with self.subTest(q=q):
                with self.assertRaises(PostingRejected):
                    m.post_inspection("store-a", "store-a", q, 0, 0, "bad-" + str(q))

    def test_stock_overflow_fails_before_any_mutation(self):
        m = ReturnRestockPostingModel("store-a", on_hand=9223372036854775807)
        with self.assertRaisesRegex(PostingRejected, "overflow"):
            m.post_inspection("store-a", "store-a", 1, 0, 0, "req-9")
        self.assertEqual(m.on_hand, 9223372036854775807)
        self.assertEqual(len(m.events), 0)
        self.assertEqual(len(m.movements), 0)

    def test_zero_quantity_inspection_is_rejected(self):
        m = ReturnRestockPostingModel("store-a", on_hand=5)
        with self.assertRaisesRegex(PostingRejected, "at least one"):
            m.post_inspection("store-a", "store-a", 0, 0, 0, "req-10")


if __name__ == "__main__":
    unittest.main(verbosity=2)
