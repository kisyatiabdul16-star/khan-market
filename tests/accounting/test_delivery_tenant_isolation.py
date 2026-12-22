"""Pure adversarial model for tenant-scoped delivery references; not live SQL tests."""
import unittest


class TenantAccessDenied(PermissionError):
    pass


class TenantReferenceRejected(ValueError):
    pass


class TenantDeliveryModel:
    def __init__(self):
        self.memberships = {"store-a": {"delivery.manage"}, "store-b": {"delivery.manage"}}
        self.orders = {
            "order-a": "store-a",
            "order-b": "store-b",
        }
        self.allocations = {
            "alloc-a": ("store-a", "order-a", 5),
            "alloc-b": ("store-b", "order-b", 5),
        }
        self.deliveries = {}

    def create(self, actor_store, order_id, allocation_id, quantity, delivery_id):
        if "delivery.manage" not in self.memberships.get(actor_store, set()):
            raise TenantAccessDenied("delivery.manage permission required")
        if self.orders.get(order_id) != actor_store:
            raise TenantReferenceRejected("order does not belong to actor store")
        allocation = self.allocations.get(allocation_id)
        if allocation is None or allocation[:2] != (actor_store, order_id):
            raise TenantReferenceRejected("allocation store/order scope mismatch")
        if isinstance(quantity, bool) or not isinstance(quantity, int) or quantity <= 0:
            raise TenantReferenceRejected("invalid quantity")
        if quantity > allocation[2]:
            raise TenantReferenceRejected("quantity exceeds fulfilled allocation")
        self.deliveries[delivery_id] = (actor_store, order_id, allocation_id, quantity)
        return delivery_id

    def read(self, actor_store, delivery_id):
        delivery = self.deliveries.get(delivery_id)
        if delivery is None or delivery[0] != actor_store:
            raise TenantAccessDenied("delivery not visible to actor store")
        return delivery


class DeliveryTenantIsolationTests(unittest.TestCase):
    def setUp(self):
        self.model = TenantDeliveryModel()

    def test_store_a_cannot_use_store_b_order(self):
        with self.assertRaisesRegex(TenantReferenceRejected, "order"):
            self.model.create("store-a", "order-b", "alloc-b", 1, "d-a")

    def test_store_a_cannot_substitute_store_b_allocation(self):
        with self.assertRaisesRegex(TenantReferenceRejected, "scope mismatch"):
            self.model.create("store-a", "order-a", "alloc-b", 1, "d-a")

    def test_store_b_cannot_use_store_a_allocation(self):
        with self.assertRaisesRegex(TenantReferenceRejected, "scope mismatch"):
            self.model.create("store-b", "order-b", "alloc-a", 1, "d-b")

    def test_valid_same_store_order_allocation_is_accepted(self):
        self.assertEqual(
            self.model.create("store-a", "order-a", "alloc-a", 3, "d-a"),
            "d-a",
        )

    def test_store_b_cannot_read_store_a_delivery_by_id(self):
        self.model.create("store-a", "order-a", "alloc-a", 1, "d-a")
        with self.assertRaisesRegex(TenantAccessDenied, "not visible"):
            self.model.read("store-b", "d-a")

    def test_missing_permission_fails_closed(self):
        self.model.memberships["store-a"] = set()
        with self.assertRaisesRegex(TenantAccessDenied, "permission"):
            self.model.create("store-a", "order-a", "alloc-a", 1, "d-a")

    def test_over_fulfilled_quantity_is_rejected(self):
        with self.assertRaisesRegex(TenantReferenceRejected, "exceeds fulfilled"):
            self.model.create("store-a", "order-a", "alloc-a", 6, "d-a")


if __name__ == "__main__":
    unittest.main(verbosity=2)
