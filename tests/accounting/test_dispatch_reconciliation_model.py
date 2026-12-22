"""Pure in-memory dispatch quantity/value reconciliation tests.

This is a reference model only; it does not call Supabase or write production data.
"""
from dataclasses import dataclass
from decimal import Decimal


@dataclass(frozen=True)
class DispatchSlice:
    dispatched: int
    delivered_good: int = 0
    damaged: int = 0
    lost: int = 0
    in_transit: int = 0
    returned: int = 0
    fifo_cost: Decimal = Decimal("0")
    allocated_cost: Decimal = Decimal("0")


def reconcile_dispatch(item: DispatchSlice) -> None:
    quantities = (
        item.dispatched,
        item.delivered_good,
        item.damaged,
        item.lost,
        item.in_transit,
        item.returned,
    )
    if any(q < 0 for q in quantities):
        raise ValueError("dispatch quantities cannot be negative")
    if item.dispatched == 0:
        raise ValueError("dispatched quantity must be positive")
    classified = (
        item.delivered_good + item.damaged + item.lost
        + item.in_transit + item.returned
    )
    if classified != item.dispatched:
        raise ValueError("dispatch quantity is not fully and exclusively classified")
    if item.fifo_cost < 0 or item.allocated_cost < 0:
        raise ValueError("cost values cannot be negative")
    if item.allocated_cost != item.fifo_cost:
        raise ValueError("allocated dispatch cost does not reconcile to FIFO cost")


if __name__ == "__main__":
    import unittest

    class DispatchReconciliationTests(unittest.TestCase):
        def test_fully_delivered(self):
            reconcile_dispatch(DispatchSlice(5, delivered_good=5,
                                             fifo_cost=Decimal("125"),
                                             allocated_cost=Decimal("125")))

        def test_mixed_delivery_damage_loss_and_transit(self):
            reconcile_dispatch(DispatchSlice(
                10, delivered_good=5, damaged=1, lost=1, in_transit=3,
                fifo_cost=Decimal("250"), allocated_cost=Decimal("250")))

        def test_returned_units_are_a_separate_partition(self):
            reconcile_dispatch(DispatchSlice(
                8, delivered_good=4, returned=4,
                fifo_cost=Decimal("80"), allocated_cost=Decimal("80")))

        def test_unclassified_quantity_fails(self):
            with self.assertRaisesRegex(ValueError, "not fully"):
                reconcile_dispatch(DispatchSlice(5, delivered_good=4))

        def test_overclassified_quantity_fails(self):
            with self.assertRaisesRegex(ValueError, "not fully"):
                reconcile_dispatch(DispatchSlice(5, delivered_good=5, lost=1))

        def test_negative_quantity_fails(self):
            with self.assertRaisesRegex(ValueError, "negative"):
                reconcile_dispatch(DispatchSlice(5, delivered_good=6, lost=-1))

        def test_fifo_cost_mismatch_fails(self):
            with self.assertRaisesRegex(ValueError, "FIFO"):
                reconcile_dispatch(DispatchSlice(
                    2, delivered_good=2, fifo_cost=Decimal("30"),
                    allocated_cost=Decimal("29.99")))

        def test_negative_cost_fails(self):
            with self.assertRaisesRegex(ValueError, "negative"):
                reconcile_dispatch(DispatchSlice(
                    1, delivered_good=1, fifo_cost=Decimal("-1"),
                    allocated_cost=Decimal("-1")))

        def test_zero_dispatch_fails(self):
            with self.assertRaisesRegex(ValueError, "positive"):
                reconcile_dispatch(DispatchSlice(0))

    unittest.main()
