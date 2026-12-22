"""Isolated return/reversal and damaged-stock reclassification models.

Pure in-memory reference tests only. No Supabase connection or production writes.
"""
from dataclasses import dataclass, field
from decimal import Decimal


@dataclass
class DispatchReturnModel:
    dispatched_qty: int
    unit_cost: Decimal
    in_transit_qty: int = field(init=False)
    transferred_qty: int = 0
    returned_saleable_qty: int = 0
    cogs: Decimal = Decimal("0")
    revenue: Decimal = Decimal("0")
    events: dict[str, tuple] = field(default_factory=dict)

    def __post_init__(self):
        if self.dispatched_qty <= 0 or self.unit_cost < 0:
            raise ValueError("INVALID_DISPATCH_INPUT")
        self.in_transit_qty = self.dispatched_qty

    def _idempotent(self, event_id, payload):
        if event_id in self.events:
            if self.events[event_id] != payload:
                raise ValueError("IDEMPOTENCY_PAYLOAD_MISMATCH")
            return True
        return False

    def transfer_control(self, event_id: str, qty: int, revenue: Decimal):
        payload = ("transfer", qty, revenue)
        if self._idempotent(event_id, payload):
            return False
        if qty <= 0 or qty > self.in_transit_qty or revenue < 0:
            raise ValueError("INVALID_CONTROL_TRANSFER")
        self.in_transit_qty -= qty
        self.transferred_qty += qty
        self.cogs += self.unit_cost * qty
        self.revenue += revenue
        self.events[event_id] = payload
        return True

    def return_before_transfer(self, event_id: str, qty: int, saleable: bool):
        payload = ("pre_transfer_return", qty, saleable)
        if self._idempotent(event_id, payload):
            return False
        if qty <= 0 or qty > self.in_transit_qty:
            raise ValueError("INVALID_RETURN_QUANTITY")
        self.in_transit_qty -= qty
        if saleable:
            self.returned_saleable_qty += qty
        self.events[event_id] = payload
        return True

    def reverse_transferred_return(self, event_id: str, qty: int,
                                   revenue_reversal: Decimal, saleable: bool):
        payload = ("post_transfer_return", qty, revenue_reversal, saleable)
        if self._idempotent(event_id, payload):
            return False
        if qty <= 0 or qty > self.transferred_qty or revenue_reversal < 0:
            raise ValueError("INVALID_TRANSFERRED_RETURN")
        self.transferred_qty -= qty
        self.cogs -= self.unit_cost * qty
        self.revenue -= revenue_reversal
        if saleable:
            self.returned_saleable_qty += qty
        self.events[event_id] = payload
        return True


@dataclass
class StockQualityModel:
    on_hand: int
    blocked: int
    events: dict[str, tuple] = field(default_factory=dict)

    @property
    def available(self):
        return self.on_hand - self.blocked

    def reclassify_damaged_as_good(self, event_id: str, qty: int):
        payload = ("reclassify_damaged_as_good", qty)
        if event_id in self.events:
            if self.events[event_id] != payload:
                raise ValueError("IDEMPOTENCY_PAYLOAD_MISMATCH")
            return False
        if qty <= 0 or qty > self.blocked:
            raise ValueError("INVALID_RECLASSIFICATION_QUANTITY")
        # Units were already included in on_hand at receipt. Only blocked status changes.
        self.blocked -= qty
        self.events[event_id] = payload
        return True


if __name__ == "__main__":
    import unittest

    class ReturnReversalTests(unittest.TestCase):
        def test_pre_transfer_saleable_return_restores_original_stock_cost(self):
            d = DispatchReturnModel(5, Decimal("1200"))
            d.return_before_transfer("RET1", 2, True)
            self.assertEqual((d.in_transit_qty, d.returned_saleable_qty), (3, 2))
            self.assertEqual((d.cogs, d.revenue), (Decimal("0"), Decimal("0")))

        def test_pre_transfer_unsaleable_return_does_not_increase_saleable_stock(self):
            d = DispatchReturnModel(4, Decimal("500"))
            d.return_before_transfer("RET2", 1, False)
            self.assertEqual(d.returned_saleable_qty, 0)
            self.assertEqual(d.in_transit_qty, 3)

        def test_post_transfer_return_reverses_cogs_and_revenue(self):
            d = DispatchReturnModel(3, Decimal("1000"))
            d.transfer_control("SALE", 2, Decimal("3000"))
            d.reverse_transferred_return("CREDIT", 1, Decimal("1500"), True)
            self.assertEqual(d.cogs, Decimal("1000"))
            self.assertEqual(d.revenue, Decimal("1500"))
            self.assertEqual((d.transferred_qty, d.returned_saleable_qty), (1, 1))

        def test_post_transfer_unsaleable_return_reverses_accounts_but_not_saleable_stock(self):
            d = DispatchReturnModel(2, Decimal("700"))
            d.transfer_control("SALE", 2, Decimal("2000"))
            d.reverse_transferred_return("CREDIT", 1, Decimal("1000"), False)
            self.assertEqual(d.cogs, Decimal("700"))
            self.assertEqual(d.returned_saleable_qty, 0)

        def test_duplicate_return_is_idempotent(self):
            d = DispatchReturnModel(3, Decimal("400"))
            self.assertTrue(d.return_before_transfer("RET", 1, True))
            self.assertFalse(d.return_before_transfer("RET", 1, True))
            self.assertEqual(d.returned_saleable_qty, 1)

        def test_reused_return_key_with_changed_payload_is_rejected(self):
            d = DispatchReturnModel(3, Decimal("400"))
            d.return_before_transfer("RET", 1, True)
            with self.assertRaisesRegex(ValueError, "IDEMPOTENCY"):
                d.return_before_transfer("RET", 1, False)

        def test_return_quantity_cannot_exceed_in_transit(self):
            d = DispatchReturnModel(2, Decimal("100"))
            with self.assertRaisesRegex(ValueError, "INVALID_RETURN"):
                d.return_before_transfer("RET", 3, True)
            self.assertEqual(d.in_transit_qty, 2)

        def test_return_after_transfer_cannot_exceed_transferred_quantity(self):
            d = DispatchReturnModel(3, Decimal("100"))
            d.transfer_control("SALE", 1, Decimal("300"))
            with self.assertRaisesRegex(ValueError, "INVALID_TRANSFERRED_RETURN"):
                d.reverse_transferred_return("RET", 2, Decimal("600"), True)
            self.assertEqual(d.transferred_qty, 1)

    class DamagedReclassificationTests(unittest.TestCase):
        def test_reclassification_increases_available_without_double_increasing_on_hand(self):
            stock = StockQualityModel(on_hand=10, blocked=3)
            self.assertEqual(stock.available, 7)
            stock.reclassify_damaged_as_good("QC1", 2)
            self.assertEqual((stock.on_hand, stock.blocked, stock.available), (10, 1, 9))

        def test_duplicate_reclassification_does_not_change_stock_twice(self):
            stock = StockQualityModel(on_hand=8, blocked=4)
            stock.reclassify_damaged_as_good("QC2", 2)
            self.assertFalse(stock.reclassify_damaged_as_good("QC2", 2))
            self.assertEqual((stock.on_hand, stock.blocked, stock.available), (8, 2, 6))

        def test_reclassification_cannot_exceed_blocked_quantity(self):
            stock = StockQualityModel(on_hand=5, blocked=1)
            with self.assertRaisesRegex(ValueError, "INVALID_RECLASSIFICATION"):
                stock.reclassify_damaged_as_good("QC3", 2)
            self.assertEqual((stock.on_hand, stock.blocked), (5, 1))

        def test_reclassification_event_key_payload_mismatch_is_rejected(self):
            stock = StockQualityModel(on_hand=5, blocked=3)
            stock.reclassify_damaged_as_good("QC4", 1)
            with self.assertRaisesRegex(ValueError, "IDEMPOTENCY"):
                stock.reclassify_damaged_as_good("QC4", 2)

    unittest.main()
