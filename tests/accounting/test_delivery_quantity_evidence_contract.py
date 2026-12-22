"""Pure model checks for per-delivery-item quantity evidence.

These are contract tests only; they do not execute live delivery RPCs or SQL.
"""
import unittest


class Reject(ValueError):
    pass


def reconcile_delivery_item(planned, carrier_accepted, customer_good,
                            customer_damaged, customer_missing):
    values = (planned, carrier_accepted, customer_good, customer_damaged, customer_missing)
    if any(not isinstance(x, int) or x < 0 for x in values):
        raise Reject("quantities must be non-negative integers")
    if planned <= 0:
        raise Reject("planned quantity must be positive")
    if carrier_accepted > planned:
        raise Reject("carrier accepted exceeds planned")
    if customer_good + customer_damaged + customer_missing > carrier_accepted:
        raise Reject("customer outcome exceeds carrier accepted")
    if customer_good + customer_damaged + customer_missing < carrier_accepted:
        raise Reject("customer outcome leaves accepted units unresolved")
    return {
        "in_carrier_custody": carrier_accepted,
        "customer_good": customer_good,
        "customer_damaged": customer_damaged,
        "customer_missing": customer_missing,
        "not_handed_over": planned - carrier_accepted,
    }


def cogs_recognition_quantity(policy, evidence):
    # Damage/loss after carrier custody is a separate exception/claim path.
    # Under customer-receipt terms, only verified good units enter sales COGS.
    if policy == "carrier_acceptance":
        return evidence["in_carrier_custody"]
    if policy == "customer_receipt":
        return evidence["customer_good"]
    raise Reject("unknown control-transfer policy")


class DeliveryQuantityEvidenceTests(unittest.TestCase):
    def test_full_delivery_all_good(self):
        result = reconcile_delivery_item(10, 10, 10, 0, 0)
        self.assertEqual(result["not_handed_over"], 0)
        self.assertEqual(cogs_recognition_quantity("customer_receipt", result), 10)

    def test_partial_handoff_keeps_unhanded_units_out(self):
        result = reconcile_delivery_item(10, 6, 6, 0, 0)
        self.assertEqual(result["not_handed_over"], 4)
        self.assertEqual(cogs_recognition_quantity("carrier_acceptance", result), 6)

    def test_customer_damage_is_separate_from_good_quantity(self):
        result = reconcile_delivery_item(8, 8, 6, 2, 0)
        self.assertEqual(result["customer_good"], 6)
        self.assertEqual(result["customer_damaged"], 2)
        self.assertEqual(cogs_recognition_quantity("customer_receipt", result), 6)

    def test_missing_customer_units_are_not_good_sales(self):
        result = reconcile_delivery_item(8, 8, 6, 0, 2)
        self.assertEqual(cogs_recognition_quantity("customer_receipt", result), 6)

    def test_customer_outcome_cannot_exceed_carrier_custody(self):
        with self.assertRaisesRegex(Reject, "exceeds"):
            reconcile_delivery_item(5, 4, 4, 1, 0)

    def test_unresolved_carrier_accepted_units_fail_closed(self):
        with self.assertRaisesRegex(Reject, "unresolved"):
            reconcile_delivery_item(5, 5, 3, 0, 1)

    def test_negative_float_and_zero_planned_quantities_rejected(self):
        for args in ((5, -1, 0, 0, 0), (5, 1.5, 1, 0, 0), (0, 0, 0, 0, 0)):
            with self.subTest(args=args), self.assertRaises(Reject):
                reconcile_delivery_item(*args)

    def test_unknown_contract_policy_rejected(self):
        result = reconcile_delivery_item(1, 1, 1, 0, 0)
        with self.assertRaisesRegex(Reject, "unknown"):
            cogs_recognition_quantity("assume_delivered", result)


if __name__ == "__main__":
    unittest.main(verbosity=2)
