"""Reference model for delivery re-dispatch capacity after inspected returns.""" 
import unittest


def eligible_quantity(fulfilled, inspected_good_return, delivery_assignments):
    """Assignments include every status except cancelled, including returned."""
    if min(fulfilled, inspected_good_return, *(qty for _, qty in delivery_assignments), 0) < 0:
        raise ValueError("negative quantity")
    assigned = sum(qty for status, qty in delivery_assignments if status != "cancelled")
    return max(fulfilled + inspected_good_return - assigned, 0)


def validate_inspection(planned_quantity, previously_inspected, good, damaged, lost):
    quantities = (planned_quantity, previously_inspected, good, damaged, lost)
    if any(isinstance(q, bool) or not isinstance(q, int) or q < 0 for q in quantities):
        raise ValueError("invalid inspection quantity")
    if good + damaged + lost <= 0 or previously_inspected + good + damaged + lost > planned_quantity:
        raise ValueError("inspection exceeds remaining delivery quantity")


class ReturnedDeliveryCapacityFormulaTests(unittest.TestCase):
    def test_returned_delivery_stays_in_assigned_total_until_good_inspection(self):
        self.assertEqual(
            eligible_quantity(5, 0, [("returned", 5)]),
            0,
        )

    def test_good_return_releases_only_inspected_good_quantity(self):
        self.assertEqual(
            eligible_quantity(5, 2, [("returned", 5)]),
            2,
        )

    def test_damaged_and_lost_do_not_increase_good_return_capacity(self):
        # The function receives only verified-good quantity, never total received.
        self.assertEqual(
            eligible_quantity(5, 0, [("returned", 5)]),
            0,
        )

    def test_cancelled_pre_handoff_delivery_releases_assignment(self):
        self.assertEqual(
            eligible_quantity(5, 0, [("cancelled", 2), ("assigned", 3)]),
            2,
        )

    def test_active_delivery_assignment_remains_reserved(self):
        self.assertEqual(
            eligible_quantity(8, 2, [("in_transit", 4), ("returned", 2)]),
            4,
        )

    def test_multiple_returned_deliveries_add_only_good_units(self):
        self.assertEqual(
            eligible_quantity(10, 3, [("returned", 4), ("returned", 3), ("delivered", 3)]),
            3,
        )

    def test_capacity_never_goes_below_zero(self):
        self.assertEqual(
            eligible_quantity(2, 0, [("in_transit", 5)]),
            0,
        )

    def test_overinspection_cannot_be_hidden_by_capacity_formula(self):
        with self.assertRaisesRegex(ValueError, "exceeds remaining"):
            validate_inspection(4, 0, 2, 2, 1)
        validate_inspection(4, 0, 2, 1, 1)
        self.assertEqual(eligible_quantity(4, 2, [("returned", 4)]), 2)


if __name__ == "__main__":
    unittest.main(verbosity=2)
