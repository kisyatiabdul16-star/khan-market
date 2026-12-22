"""Return inspection/restock model: only inspected-good units restore dispatch capacity.

Pure in-memory design tests. These do not exercise PostgreSQL or Supabase RPCs.
"""
import unittest
from dataclasses import dataclass


class ReturnRejected(ValueError):
    pass


@dataclass(frozen=True)
class ReturnInspectionEvent:
    request_id: str
    delivery_id: str
    good: int
    damaged: int
    lost: int


class ReturnInspectionLedger:
    def __init__(self, fulfilled_quantity):
        if isinstance(fulfilled_quantity, bool) or not isinstance(fulfilled_quantity, int) or fulfilled_quantity < 0:
            raise ReturnRejected("fulfilled quantity must be a non-negative integer")
        self.fulfilled_quantity = fulfilled_quantity
        self.deliveries = {}
        self.events = []
        self.requests = {}

    def create_delivery(self, delivery_id, quantity):
        if delivery_id in self.deliveries:
            raise ReturnRejected("delivery already exists")
        if isinstance(quantity, bool) or not isinstance(quantity, int) or quantity <= 0:
            raise ReturnRejected("delivery quantity must be positive")
        if quantity > self.available_capacity:
            raise ReturnRejected("delivery exceeds available fulfilled capacity")
        self.deliveries[delivery_id] = {
            "quantity": quantity,
            "status": "planned",
            "good": 0,
            "damaged": 0,
            "lost": 0,
        }

    @property
    def assigned_quantity(self):
        return sum(
            d["quantity"] for d in self.deliveries.values()
            if d["status"] != "cancelled"
        )

    @property
    def inspected_good_restock(self):
        return sum(e.good for e in self.events)

    @property
    def available_capacity(self):
        return self.fulfilled_quantity + self.inspected_good_restock - self.assigned_quantity

    def set_status(self, delivery_id, status):
        d = self.deliveries.get(delivery_id)
        if d is None:
            raise ReturnRejected("unknown delivery")
        allowed = {
            "planned": {"assigned", "cancelled"},
            "assigned": {"handed_over", "cancelled"},
            "handed_over": {"in_transit", "delivery_failed", "returned", "delivered"},
            "in_transit": {"out_for_delivery", "delivery_failed", "returned", "delivered"},
            "out_for_delivery": {"delivery_failed", "returned", "delivered"},
            "delivery_failed": {"in_transit", "returned"},
            "returned": set(),
            "delivered": set(),
            "cancelled": set(),
        }
        if status not in allowed[d["status"]]:
            raise ReturnRejected("invalid delivery status transition")
        d["status"] = status

    def inspect_return(self, delivery_id, good, damaged, lost, request_id):
        d = self.deliveries.get(delivery_id)
        if d is None:
            raise ReturnRejected("unknown delivery")
        quantities = (good, damaged, lost)
        if any(isinstance(q, bool) or not isinstance(q, int) or q < 0 for q in quantities):
            raise ReturnRejected("inspection quantities must be non-negative integers")
        if sum(quantities) <= 0:
            raise ReturnRejected("inspection must account for at least one unit")
        if not isinstance(request_id, str) or not request_id.strip():
            raise ReturnRejected("request id required")
        payload = (delivery_id, *quantities)
        previous = self.requests.get(request_id)
        if previous:
            if previous[0] != payload:
                raise ReturnRejected("idempotency payload mismatch")
            return previous[1]
        if d["status"] != "returned":
            raise ReturnRejected("delivery must be returned before inspection")
        already_inspected = d["good"] + d["damaged"] + d["lost"]
        if already_inspected + sum(quantities) > d["quantity"]:
            raise ReturnRejected("inspection exceeds returned delivery quantity")
        event = ReturnInspectionEvent(request_id, delivery_id, *quantities)
        self.events.append(event)
        self.requests[request_id] = (payload, event)
        d["good"] += good
        d["damaged"] += damaged
        d["lost"] += lost
        return event


class ReturnInspectionLedgerTests(unittest.TestCase):
    def returned_delivery(self, quantity=5):
        ledger = ReturnInspectionLedger(fulfilled_quantity=quantity)
        ledger.create_delivery("delivery-1", quantity)
        ledger.set_status("delivery-1", "assigned")
        ledger.set_status("delivery-1", "handed_over")
        ledger.set_status("delivery-1", "returned")
        return ledger

    def test_return_status_alone_does_not_restore_capacity(self):
        ledger = self.returned_delivery(5)
        self.assertEqual(ledger.available_capacity, 0)
        with self.assertRaisesRegex(ReturnRejected, "exceeds available"):
            ledger.create_delivery("delivery-2", 1)

    def test_only_inspected_good_units_restore_capacity(self):
        ledger = self.returned_delivery(5)
        ledger.inspect_return("delivery-1", 2, 1, 1, "inspect-1")
        self.assertEqual(ledger.available_capacity, 2)
        ledger.create_delivery("delivery-2", 2)
        with self.assertRaisesRegex(ReturnRejected, "exceeds available"):
            ledger.create_delivery("delivery-3", 1)

    def test_partial_inspection_restores_only_confirmed_good_slice(self):
        ledger = self.returned_delivery(5)
        ledger.inspect_return("delivery-1", 1, 0, 0, "inspect-1")
        self.assertEqual(ledger.available_capacity, 1)
        ledger.inspect_return("delivery-1", 2, 1, 0, "inspect-2")
        self.assertEqual(ledger.available_capacity, 3)

    def test_uninspected_remainder_never_becomes_saleable(self):
        ledger = self.returned_delivery(5)
        ledger.inspect_return("delivery-1", 2, 0, 0, "inspect-1")
        self.assertEqual(ledger.available_capacity, 2)

    def test_inspection_before_return_is_rejected(self):
        ledger = ReturnInspectionLedger(3)
        ledger.create_delivery("d1", 3)
        with self.assertRaisesRegex(ReturnRejected, "must be returned"):
            ledger.inspect_return("d1", 3, 0, 0, "inspect")

    def test_cumulative_inspection_cannot_exceed_delivery_quantity(self):
        ledger = self.returned_delivery(4)
        ledger.inspect_return("delivery-1", 2, 0, 0, "inspect-1")
        with self.assertRaisesRegex(ReturnRejected, "exceeds returned"):
            ledger.inspect_return("delivery-1", 2, 1, 0, "inspect-2")

    def test_exact_inspection_replay_is_idempotent(self):
        ledger = self.returned_delivery(4)
        first = ledger.inspect_return("delivery-1", 2, 1, 0, "same-key")
        replay = ledger.inspect_return("delivery-1", 2, 1, 0, "same-key")
        self.assertIs(first, replay)
        self.assertEqual(len(ledger.events), 1)
        self.assertEqual(ledger.available_capacity, 2)

    def test_changed_inspection_payload_with_same_key_fails(self):
        ledger = self.returned_delivery(4)
        ledger.inspect_return("delivery-1", 2, 0, 0, "same-key")
        with self.assertRaisesRegex(ReturnRejected, "payload mismatch"):
            ledger.inspect_return("delivery-1", 1, 1, 0, "same-key")

    def test_damaged_and_lost_units_never_restore_capacity(self):
        ledger = self.returned_delivery(4)
        ledger.inspect_return("delivery-1", 0, 2, 2, "inspect")
        self.assertEqual(ledger.inspected_good_restock, 0)
        self.assertEqual(ledger.available_capacity, 0)

    def test_inspection_events_are_immutable(self):
        ledger = self.returned_delivery(2)
        event = ledger.inspect_return("delivery-1", 1, 0, 0, "inspect")
        with self.assertRaises((AttributeError, TypeError)):
            event.good = 2

    def test_pre_handoff_cancellation_releases_capacity(self):
        ledger = ReturnInspectionLedger(3)
        ledger.create_delivery("d1", 3)
        ledger.set_status("d1", "assigned")
        ledger.set_status("d1", "cancelled")
        self.assertEqual(ledger.available_capacity, 3)

    def test_post_handoff_cannot_be_cancelled_to_release_capacity(self):
        ledger = ReturnInspectionLedger(3)
        ledger.create_delivery("d1", 3)
        ledger.set_status("d1", "assigned")
        ledger.set_status("d1", "handed_over")
        with self.assertRaisesRegex(ReturnRejected, "invalid"):
            ledger.set_status("d1", "cancelled")


if __name__ == "__main__":
    unittest.main(verbosity=2)
