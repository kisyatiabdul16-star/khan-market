"""Regression model for delivery allocation capacity after carrier returns.

This is a pure model of the required invariant, not a live SQL integration test.
A returned parcel does not restore inventory or fulfilled allocation capacity by itself.
"""
import unittest


class AllocationCapacityError(ValueError):
    pass


class DeliveryAllocationCapacity:
    def __init__(self, fulfilled_quantity):
        if isinstance(fulfilled_quantity, bool) or not isinstance(fulfilled_quantity, int) or fulfilled_quantity < 0:
            raise AllocationCapacityError("fulfilled quantity must be a non-negative integer")
        self.fulfilled_quantity = fulfilled_quantity
        self.deliveries = {}
        self.verified_return_restock = 0

    @property
    def assigned_quantity(self):
        # Only a pre-handoff cancellation releases assignment capacity.
        # A carrier return remains consumed until inspected stock is restocked
        # and the allocation's eligible quantity is explicitly restored.
        return sum(
            q for status, q in self.deliveries.values()
            if status != "cancelled"
        )

    @property
    def available_capacity(self):
        return self.fulfilled_quantity + self.verified_return_restock - self.assigned_quantity

    def create_delivery(self, delivery_id, quantity):
        if delivery_id in self.deliveries:
            raise AllocationCapacityError("delivery already exists")
        if isinstance(quantity, bool) or not isinstance(quantity, int) or quantity <= 0:
            raise AllocationCapacityError("delivery quantity must be positive")
        if quantity > self.available_capacity:
            raise AllocationCapacityError("delivery quantity exceeds eligible fulfilled capacity")
        self.deliveries[delivery_id] = ("planned", quantity)

    def transition(self, delivery_id, status):
        if delivery_id not in self.deliveries:
            raise AllocationCapacityError("unknown delivery")
        _, quantity = self.deliveries[delivery_id]
        if status not in ("assigned", "handed_over", "in_transit", "out_for_delivery",
                          "delivery_failed", "returned", "cancelled", "delivered"):
            raise AllocationCapacityError("unknown status")
        if status == "cancelled" and self.deliveries[delivery_id][0] not in ("planned", "assigned"):
            raise AllocationCapacityError("post-handoff cancellation is not allowed")
        self.deliveries[delivery_id] = (status, quantity)

    def record_inspected_return_restock(self, quantity):
        if isinstance(quantity, bool) or not isinstance(quantity, int) or quantity <= 0:
            raise AllocationCapacityError("restock quantity must be positive")
        returned_unrestocked = sum(
            q for status, q in self.deliveries.values() if status == "returned"
        ) - self.verified_return_restock
        if quantity > returned_unrestocked:
            raise AllocationCapacityError("restock exceeds inspected returned quantity")
        self.verified_return_restock += quantity


class DeliveryAllocationCapacityTests(unittest.TestCase):
    def test_returned_delivery_does_not_free_capacity(self):
        m = DeliveryAllocationCapacity(5)
        m.create_delivery("d1", 5)
        m.transition("d1", "handed_over")
        m.transition("d1", "out_for_delivery")
        m.transition("d1", "returned")
        self.assertEqual(m.available_capacity, 0)
        with self.assertRaisesRegex(AllocationCapacityError, "exceeds"):
            m.create_delivery("d2", 5)

    def test_pre_handoff_cancel_releases_capacity(self):
        m = DeliveryAllocationCapacity(5)
        m.create_delivery("d1", 5)
        m.transition("d1", "cancelled")
        self.assertEqual(m.available_capacity, 5)
        m.create_delivery("d2", 5)

    def test_partial_return_restock_releases_only_inspected_quantity(self):
        m = DeliveryAllocationCapacity(5)
        m.create_delivery("d1", 5)
        m.transition("d1", "handed_over")
        m.transition("d1", "delivery_failed")
        m.transition("d1", "returned")
        m.record_inspected_return_restock(2)
        self.assertEqual(m.available_capacity, 2)
        m.create_delivery("d2", 2)
        with self.assertRaisesRegex(AllocationCapacityError, "exceeds"):
            m.create_delivery("d3", 1)

    def test_uninspected_return_cannot_be_restocked(self):
        m = DeliveryAllocationCapacity(3)
        m.create_delivery("d1", 3)
        m.transition("d1", "handed_over")
        m.transition("d1", "returned")
        with self.assertRaisesRegex(AllocationCapacityError, "inspected returned"):
            m.record_inspected_return_restock(4)

    def test_delivered_quantity_remains_consumed(self):
        m = DeliveryAllocationCapacity(4)
        m.create_delivery("d1", 4)
        m.transition("d1", "handed_over")
        m.transition("d1", "delivered")
        self.assertEqual(m.available_capacity, 0)

    def test_post_handoff_cancel_cannot_release_capacity(self):
        m = DeliveryAllocationCapacity(2)
        m.create_delivery("d1", 2)
        m.transition("d1", "handed_over")
        with self.assertRaisesRegex(AllocationCapacityError, "post-handoff"):
            m.transition("d1", "cancelled")


if __name__ == "__main__":
    unittest.main(verbosity=2)
