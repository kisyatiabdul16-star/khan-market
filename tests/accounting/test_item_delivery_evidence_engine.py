"""Pure model for immutable item-level delivery evidence; not live SQL tests."""
import unittest
from dataclasses import dataclass


class EvidenceRejected(ValueError):
    pass


@dataclass(frozen=True)
class EvidenceEvent:
    request_id: str
    event_type: str
    quantities: tuple


class ItemDeliveryEvidence:
    """One delivery-item quantity may be accepted and received in multiple slices."""

    def __init__(self, planned_quantity, control_policy):
        if isinstance(planned_quantity, bool) or not isinstance(planned_quantity, int) or planned_quantity <= 0:
            raise EvidenceRejected("planned quantity must be a positive integer")
        if control_policy not in ("carrier_acceptance", "customer_receipt"):
            raise EvidenceRejected("unknown control-transfer policy")
        self.planned_quantity = planned_quantity
        self.control_policy = control_policy
        self._events = []
        self._requests = {}

    @property
    def events(self):
        return tuple(self._events)

    def _replay(self, request_id, event_type, quantities):
        if not isinstance(request_id, str) or not request_id.strip():
            raise EvidenceRejected("request id required")
        payload = (event_type, tuple(quantities))
        prior = self._requests.get(request_id)
        if prior is None:
            return None
        if prior[0] != payload:
            raise EvidenceRejected("idempotency payload mismatch")
        return prior[1]

    def _append(self, request_id, event_type, quantities):
        event = EvidenceEvent(request_id, event_type, tuple(quantities))
        self._events.append(event)
        self._requests[request_id] = ((event_type, tuple(quantities)), event)
        return event

    @property
    def carrier_accepted(self):
        return sum(e.quantities[0] for e in self._events if e.event_type == "carrier_accepted")

    @property
    def customer_outcomes(self):
        totals = [0, 0, 0, 0]  # good, damaged, missing, refused
        for event in self._events:
            if event.event_type == "customer_outcome":
                totals = [a + b for a, b in zip(totals, event.quantities)]
        return tuple(totals)

    @property
    def customer_accounted(self):
        return sum(self.customer_outcomes)

    @property
    def customer_unresolved(self):
        return self.carrier_accepted - self.customer_accounted

    @property
    def not_handed_over(self):
        return self.planned_quantity - self.carrier_accepted

    @property
    def cogs_quantity(self):
        if self.control_policy == "carrier_acceptance":
            return self.carrier_accepted
        return self.customer_outcomes[0]

    def record_carrier_acceptance(self, quantity, request_id):
        if isinstance(quantity, bool) or not isinstance(quantity, int) or quantity <= 0:
            raise EvidenceRejected("event quantities must be positive integers")
        replay = self._replay(request_id, "carrier_accepted", (quantity,))
        if replay is not None:
            return replay
        if self.carrier_accepted + quantity > self.planned_quantity:
            raise EvidenceRejected("carrier acceptance exceeds planned quantity")
        return self._append(request_id, "carrier_accepted", (quantity,))

    def record_customer_outcome(self, good, damaged, missing, refused, request_id):
        quantities = (good, damaged, missing, refused)
        if any(isinstance(q, bool) or not isinstance(q, int) or q < 0 for q in quantities):
            raise EvidenceRejected("outcome quantities must be non-negative integers")
        if sum(quantities) <= 0:
            raise EvidenceRejected("at least one outcome quantity is required")
        replay = self._replay(request_id, "customer_outcome", quantities)
        if replay is not None:
            return replay
        if self.customer_accounted + sum(quantities) > self.carrier_accepted:
            raise EvidenceRejected("customer outcomes exceed carrier accepted quantity")
        return self._append(request_id, "customer_outcome", quantities)


class ItemDeliveryEvidenceEngineTests(unittest.TestCase):
    def test_partial_carrier_acceptance_keeps_unhanded_remainder(self):
        e = ItemDeliveryEvidence(10, "carrier_acceptance")
        e.record_carrier_acceptance(6, "handoff-1")
        self.assertEqual((e.carrier_accepted, e.not_handed_over, e.cogs_quantity), (6, 4, 6))

    def test_split_carrier_handoffs_conserve_planned_quantity(self):
        e = ItemDeliveryEvidence(10, "carrier_acceptance")
        e.record_carrier_acceptance(6, "handoff-1")
        e.record_carrier_acceptance(4, "handoff-2")
        self.assertEqual(e.carrier_accepted + e.not_handed_over, 10)

    def test_split_customer_receipts_accumulate_good_units(self):
        e = ItemDeliveryEvidence(10, "customer_receipt")
        e.record_carrier_acceptance(10, "handoff")
        e.record_customer_outcome(3, 0, 0, 0, "receipt-1")
        e.record_customer_outcome(4, 0, 0, 0, "receipt-2")
        self.assertEqual((e.cogs_quantity, e.customer_unresolved), (7, 3))

    def test_good_damaged_missing_refused_are_separate(self):
        e = ItemDeliveryEvidence(8, "customer_receipt")
        e.record_carrier_acceptance(8, "handoff")
        e.record_customer_outcome(4, 1, 2, 1, "receipt")
        self.assertEqual(e.customer_outcomes, (4, 1, 2, 1))
        self.assertEqual(e.cogs_quantity, 4)

    def test_customer_outcomes_cannot_exceed_carrier_custody(self):
        e = ItemDeliveryEvidence(5, "customer_receipt")
        e.record_carrier_acceptance(4, "handoff")
        with self.assertRaisesRegex(EvidenceRejected, "exceed"):
            e.record_customer_outcome(4, 1, 0, 0, "receipt")

    def test_carrier_acceptance_cannot_exceed_planned_quantity(self):
        e = ItemDeliveryEvidence(5, "carrier_acceptance")
        with self.assertRaisesRegex(EvidenceRejected, "planned"):
            e.record_carrier_acceptance(6, "handoff")

    def test_partial_customer_receipt_does_not_mark_unresolved_units_good(self):
        e = ItemDeliveryEvidence(5, "customer_receipt")
        e.record_carrier_acceptance(5, "handoff")
        e.record_customer_outcome(2, 0, 0, 0, "receipt")
        self.assertEqual((e.customer_unresolved, e.cogs_quantity), (3, 2))

    def test_exact_idempotent_replay_does_not_append_twice(self):
        e = ItemDeliveryEvidence(5, "carrier_acceptance")
        first = e.record_carrier_acceptance(3, "same-key")
        replay = e.record_carrier_acceptance(3, "same-key")
        self.assertIs(first, replay)
        self.assertEqual(len(e.events), 1)

    def test_changed_carrier_payload_with_same_key_is_rejected(self):
        e = ItemDeliveryEvidence(5, "carrier_acceptance")
        e.record_carrier_acceptance(2, "same-key")
        with self.assertRaisesRegex(EvidenceRejected, "payload mismatch"):
            e.record_carrier_acceptance(3, "same-key")

    def test_customer_outcome_replay_does_not_double_count(self):
        e = ItemDeliveryEvidence(5, "customer_receipt")
        e.record_carrier_acceptance(5, "handoff")
        first = e.record_customer_outcome(2, 1, 0, 0, "receipt-key")
        replay = e.record_customer_outcome(2, 1, 0, 0, "receipt-key")
        self.assertIs(first, replay)
        self.assertEqual(e.customer_outcomes, (2, 1, 0, 0))

    def test_changed_customer_outcome_with_same_key_is_rejected(self):
        e = ItemDeliveryEvidence(5, "customer_receipt")
        e.record_carrier_acceptance(5, "handoff")
        e.record_customer_outcome(2, 0, 0, 0, "receipt-key")
        with self.assertRaisesRegex(EvidenceRejected, "payload mismatch"):
            e.record_customer_outcome(1, 1, 0, 0, "receipt-key")

    def test_zero_negative_float_and_boolean_quantities_are_rejected(self):
        e = ItemDeliveryEvidence(5, "carrier_acceptance")
        for q in (0, -1, 1.5, True):
            with self.subTest(quantity=q), self.assertRaises(EvidenceRejected):
                e.record_carrier_acceptance(q, f"key-{q}")

    def test_zero_total_customer_outcome_is_rejected(self):
        e = ItemDeliveryEvidence(5, "customer_receipt")
        e.record_carrier_acceptance(5, "handoff")
        with self.assertRaisesRegex(EvidenceRejected, "at least one"):
            e.record_customer_outcome(0, 0, 0, 0, "empty")

    def test_event_records_are_immutable(self):
        e = ItemDeliveryEvidence(3, "carrier_acceptance")
        event = e.record_carrier_acceptance(2, "handoff")
        with self.assertRaises((AttributeError, TypeError)):
            event.quantities = (3,)

    def test_unknown_control_policy_fails_closed(self):
        with self.assertRaisesRegex(EvidenceRejected, "unknown"):
            ItemDeliveryEvidence(2, "delivered_status")

    def test_missing_customer_units_do_not_become_good_cogs(self):
        e = ItemDeliveryEvidence(4, "customer_receipt")
        e.record_carrier_acceptance(4, "handoff")
        e.record_customer_outcome(2, 0, 2, 0, "receipt")
        self.assertEqual(e.cogs_quantity, 2)


if __name__ == "__main__":
    unittest.main(verbosity=2)
