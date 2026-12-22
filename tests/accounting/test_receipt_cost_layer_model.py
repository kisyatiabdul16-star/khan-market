"""Pure receipt valuation model; no database access or writes."""
from dataclasses import dataclass
from decimal import Decimal, ROUND_HALF_UP
import unittest


@dataclass(frozen=True)
class ReceiptValuation:
    receipt_item_id: str
    product_id: str
    received: int
    accepted_good: int
    accepted_damaged: int
    rejected: int
    purchase_currency: str
    purchase_unit_price: Decimal
    landed_cost_total: Decimal
    functional_currency: str
    fx_to_functional: Decimal

    def validate(self):
        quantities = (self.received, self.accepted_good, self.accepted_damaged, self.rejected)
        if any(q < 0 for q in quantities):
            raise ValueError("NEGATIVE_RECEIPT_QUANTITY")
        if self.accepted_good + self.accepted_damaged + self.rejected != self.received:
            raise ValueError("RECEIPT_QUANTITY_MISMATCH")
        if not self.purchase_currency or not self.functional_currency:
            raise ValueError("CURRENCY_REQUIRED")
        if self.purchase_unit_price < 0 or self.landed_cost_total < 0 or self.fx_to_functional <= 0:
            raise ValueError("INVALID_COST_INPUT")

    def good_stock_layer(self):
        self.validate()
        if self.accepted_good == 0:
            return None
        accepted_total = self.accepted_good + self.accepted_damaged
        # Allocate receipt-level landed cost proportionally over accepted units;
        # rejected units are excluded. Damaged accepted units retain value but
        # are not sellable FIFO quantity; only good quantity creates this layer.
        if accepted_total == 0:
            landed_per_unit = Decimal("0")
        else:
            landed_per_unit = self.landed_cost_total / Decimal(accepted_total)
        purchase_plus_landed = self.purchase_unit_price + landed_per_unit
        functional_unit_cost = (purchase_plus_landed * self.fx_to_functional).quantize(
            Decimal("0.01"), rounding=ROUND_HALF_UP
        )
        return {
            "quantity": self.accepted_good,
            "unit_cost": functional_unit_cost,
            "total_cost": (functional_unit_cost * self.accepted_good).quantize(
                Decimal("0.01"), rounding=ROUND_HALF_UP
            ),
            "functional_currency": self.functional_currency,
        }


class ReceiptCostLayerTests(unittest.TestCase):
    def test_only_accepted_good_quantity_creates_sellable_layer(self):
        r = ReceiptValuation("RI1", "P1", 12, 8, 2, 2, "TZS",
                             Decimal("1000"), Decimal("1000"), "TZS", Decimal("1"))
        layer = r.good_stock_layer()
        self.assertEqual(layer["quantity"], 8)

    def test_damaged_accepted_quantity_is_excluded_from_fifo_quantity(self):
        r = ReceiptValuation("RI2", "P1", 10, 6, 3, 1, "TZS",
                             Decimal("2000"), Decimal("900"), "TZS", Decimal("1"))
        self.assertEqual(r.good_stock_layer()["quantity"], 6)

    def test_rejected_quantity_does_not_receive_landed_cost_allocation(self):
        r = ReceiptValuation("RI3", "P1", 10, 5, 0, 5, "TZS",
                             Decimal("1000"), Decimal("500"), "TZS", Decimal("1"))
        self.assertEqual(r.good_stock_layer()["unit_cost"], Decimal("1100.00"))

    def test_foreign_currency_is_converted_to_functional_cost(self):
        r = ReceiptValuation("RI4", "P1", 4, 4, 0, 0, "USD",
                             Decimal("2"), Decimal("4"), "TZS", Decimal("2500"))
        self.assertEqual(r.good_stock_layer()["unit_cost"], Decimal("7500.00"))
        self.assertEqual(r.good_stock_layer()["functional_currency"], "TZS")

    def test_quantity_mismatch_rejected_before_layer_creation(self):
        r = ReceiptValuation("RI5", "P1", 10, 5, 2, 2, "TZS",
                             Decimal("1000"), Decimal("0"), "TZS", Decimal("1"))
        with self.assertRaisesRegex(ValueError, "RECEIPT_QUANTITY_MISMATCH"):
            r.good_stock_layer()

    def test_invalid_fx_rejected(self):
        r = ReceiptValuation("RI6", "P1", 1, 1, 0, 0, "USD",
                             Decimal("1"), Decimal("0"), "TZS", Decimal("0"))
        with self.assertRaisesRegex(ValueError, "INVALID_COST_INPUT"):
            r.good_stock_layer()

    def test_all_damaged_receipt_creates_no_sellable_layer(self):
        r = ReceiptValuation("RI7", "P1", 3, 0, 3, 0, "TZS",
                             Decimal("1000"), Decimal("0"), "TZS", Decimal("1"))
        self.assertIsNone(r.good_stock_layer())


if __name__ == "__main__":
    unittest.main()
