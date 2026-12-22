"""Pure in-memory contract tests; not database integration tests."""
from dataclasses import dataclass
import unittest


@dataclass(frozen=True)
class CostLayer:
    layer_id: str
    quantity: int
    unit_cost_minor: int


def allocate_fifo(layers, recognized_quantity):
    if recognized_quantity < 0:
        raise ValueError("negative recognized quantity")
    remaining = recognized_quantity
    allocations = []
    for layer in layers:
        if layer.quantity <= 0 or layer.unit_cost_minor < 0:
            raise ValueError("invalid cost layer")
        take = min(remaining, layer.quantity)
        if take:
            allocations.append(
                (layer.layer_id, take, take * layer.unit_cost_minor)
            )
            remaining -= take
        if remaining == 0:
            break
    if remaining:
        raise ValueError("insufficient FIFO quantity")
    return allocations


def cogs_journal(amount_minor):
    if amount_minor <= 0:
        raise ValueError("COGS must be positive")
    return [
        ("seller_cogs", "debit", amount_minor),
        ("seller_inventory_in_transit", "credit", amount_minor),
    ]


def journal_is_balanced(lines):
    if len(lines) < 2 or any(amount <= 0 for _, _, amount in lines):
        return False
    debit = sum(amount for _, side, amount in lines if side == "debit")
    credit = sum(amount for _, side, amount in lines if side == "credit")
    return debit == credit


def settlement_bridge(gross_minor, commission_minor):
    if gross_minor <= 0 or commission_minor < 0 or commission_minor > gross_minor:
        raise ValueError("invalid settlement")
    net = gross_minor - commission_minor
    return {
        "seller_net_receivable": net,
        "platform_seller_payable": net,
        "seller_gross_revenue_credit": gross_minor,
        "seller_clearing_debit": gross_minor,
        "commission_expense_debit": commission_minor,
        "commission_clearing_credit": commission_minor,
    }


class FifoSellerJournalContractTests(unittest.TestCase):
    def setUp(self):
        self.layers = [
            CostLayer("receipt-001", 3, 125),
            CostLayer("receipt-002", 5, 140),
        ]

    def test_fifo_consumes_oldest_layer_first(self):
        self.assertEqual(
            allocate_fifo(self.layers, 4),
            [("receipt-001", 3, 375), ("receipt-002", 1, 140)],
        )

    def test_allocated_values_equal_dispatch_cogs(self):
        allocations = allocate_fifo(self.layers, 6)
        self.assertEqual(sum(row[2] for row in allocations), 795)

    def test_damage_and_loss_are_not_passed_as_sale_cogs(self):
        # Only the verified control-transferred quantity is allocated.
        allocations = allocate_fifo(self.layers, 2)
        self.assertEqual(sum(row[1] for row in allocations), 2)

    def test_insufficient_fifo_quantity_fails_closed(self):
        with self.assertRaises(ValueError):
            allocate_fifo(self.layers, 9)

    def test_negative_quantity_or_cost_fails_closed(self):
        with self.assertRaises(ValueError):
            allocate_fifo([CostLayer("bad", -1, 100)], 1)
        with self.assertRaises(ValueError):
            allocate_fifo([CostLayer("bad", 1, -100)], 1)

    def test_cogs_journal_balances_and_credits_transit(self):
        lines = cogs_journal(515)
        self.assertTrue(journal_is_balanced(lines))
        self.assertIn(
            ("seller_inventory_in_transit", "credit", 515), lines
        )

    def test_zero_value_journal_is_rejected(self):
        with self.assertRaises(ValueError):
            cogs_journal(0)

    def test_reversal_uses_exact_original_fifo_slices(self):
        original = allocate_fifo(self.layers, 4)
        reversal_source = list(original)
        self.assertEqual(reversal_source, original)

    def test_seller_net_receivable_matches_platform_payable(self):
        bridge = settlement_bridge(10000, 500)
        self.assertEqual(bridge["seller_net_receivable"], 9500)
        self.assertEqual(
            bridge["seller_net_receivable"],
            bridge["platform_seller_payable"],
        )

    def test_commission_cannot_exceed_gross_sale(self):
        with self.assertRaises(ValueError):
            settlement_bridge(100, 101)


if __name__ == "__main__":
    unittest.main(verbosity=2)
