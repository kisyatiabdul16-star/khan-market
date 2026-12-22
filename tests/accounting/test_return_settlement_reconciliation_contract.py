"""Return slice and seller settlement bridge contract tests; pure in-memory only."""
from dataclasses import dataclass
from decimal import Decimal
import unittest


@dataclass(frozen=True)
class FifoSlice:
    layer_id: str
    quantity: int
    unit_cost_minor: int


def reverse_original_slices(slices, return_qty):
    if return_qty <= 0:
        raise ValueError("RETURN_QTY_INVALID")
    remaining = return_qty
    reversed_rows = []
    for item in slices:
        if item.quantity <= 0 or item.unit_cost_minor < 0:
            raise ValueError("ORIGINAL_SLICE_INVALID")
        take = min(remaining, item.quantity)
        if take:
            reversed_rows.append(
                (item.layer_id, take, take * item.unit_cost_minor)
            )
            remaining -= take
        if remaining == 0:
            break
    if remaining:
        raise ValueError("RETURN_EXCEEDS_ORIGINAL_SLICES")
    return reversed_rows


def settlement_expected(components):
    required = (
        "gross_sales", "approved_refunds", "commission", "delivery_fees",
        "payment_fees", "reserves_held", "reserve_releases", "adjustments",
    )
    if set(components) != set(required):
        raise ValueError("SETTLEMENT_COMPONENTS_INCOMPLETE")
    if any(not isinstance(v, int) for v in components.values()):
        raise ValueError("SETTLEMENT_MINOR_UNITS_REQUIRED")
    if any(v < 0 for v in components.values()):
        raise ValueError("NEGATIVE_COMPONENT_NOT_ALLOWED")
    if components["approved_refunds"] > components["gross_sales"]:
        raise ValueError("REFUNDS_EXCEED_GROSS")
    deductions = sum(components[k] for k in (
        "approved_refunds", "commission", "delivery_fees",
        "payment_fees", "reserves_held",
    ))
    additions = components["reserve_releases"] + components["adjustments"]
    result = components["gross_sales"] - deductions + additions
    if result < 0:
        raise ValueError("NEGATIVE_SELLER_PAYABLE")
    return result


def compare_platform_payable(expected, ledger_amount):
    if ledger_amount < 0:
        raise ValueError("PLATFORM_PAYABLE_INVALID")
    return {"expected": expected, "ledger": ledger_amount,
            "difference": expected - ledger_amount,
            "reconciled": expected == ledger_amount}


class ReturnSettlementContractTests(unittest.TestCase):
    def setUp(self):
        self.original = [
            FifoSlice("layer-A", 2, 100),
            FifoSlice("layer-B", 3, 125),
        ]
        self.components = {
            "gross_sales": 20000, "approved_refunds": 2000,
            "commission": 1000, "delivery_fees": 500,
            "payment_fees": 200, "reserves_held": 1000,
            "reserve_releases": 300, "adjustments": 100,
        }

    def test_partial_return_reverses_oldest_original_slice(self):
        self.assertEqual(
            reverse_original_slices(self.original, 1),
            [("layer-A", 1, 100)],
        )

    def test_return_spanning_layers_preserves_exact_cost(self):
        self.assertEqual(
            reverse_original_slices(self.original, 3),
            [("layer-A", 2, 200), ("layer-B", 1, 125)],
        )

    def test_return_cannot_exceed_original_allocated_quantity(self):
        with self.assertRaisesRegex(ValueError, "EXCEEDS"):
            reverse_original_slices(self.original, 6)

    def test_zero_return_quantity_rejected(self):
        with self.assertRaisesRegex(ValueError, "INVALID"):
            reverse_original_slices(self.original, 0)

    def test_expected_settlement_accounts_for_all_explicit_components(self):
        self.assertEqual(settlement_expected(self.components), 15700)

    def test_missing_settlement_component_fails_closed(self):
        incomplete = dict(self.components)
        del incomplete["payment_fees"]
        with self.assertRaisesRegex(ValueError, "INCOMPLETE"):
            settlement_expected(incomplete)

    def test_floating_point_amounts_rejected(self):
        invalid = dict(self.components)
        invalid["gross_sales"] = 200.50
        with self.assertRaisesRegex(ValueError, "MINOR_UNITS"):
            settlement_expected(invalid)

    def test_refunds_cannot_exceed_gross_sales(self):
        invalid = dict(self.components)
        invalid["approved_refunds"] = 20001
        with self.assertRaisesRegex(ValueError, "REFUNDS_EXCEED"):
            settlement_expected(invalid)

    def test_negative_component_rejected(self):
        invalid = dict(self.components)
        invalid["adjustments"] = -1
        with self.assertRaisesRegex(ValueError, "NEGATIVE_COMPONENT"):
            settlement_expected(invalid)

    def test_platform_payable_mismatch_is_reported_not_plugged(self):
        result = compare_platform_payable(15700, 15600)
        self.assertFalse(result["reconciled"])
        self.assertEqual(result["difference"], 100)

    def test_exact_platform_payable_reconciles(self):
        self.assertTrue(compare_platform_payable(15700, 15700)["reconciled"])

    def test_negative_expected_payable_fails_closed(self):
        invalid = dict(self.components)
        invalid.update(gross_sales=100, approved_refunds=0, commission=100,
                       delivery_fees=100, payment_fees=100, reserves_held=100,
                       reserve_releases=0, adjustments=0)
        with self.assertRaisesRegex(ValueError, "NEGATIVE_SELLER_PAYABLE"):
            settlement_expected(invalid)


if __name__ == "__main__":
    unittest.main(verbosity=2)
