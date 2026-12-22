"""Isolated arithmetic model for per-dispatch COGS; no database access required."""
from dataclasses import dataclass, field
import unittest


@dataclass
class Dispatch:
    dispatch_id: str
    unit_costs: list[int]
    transit: list[int] = field(default_factory=list)
    event_payloads: dict[str, tuple] = field(default_factory=dict)
    revenue: int = 0
    cogs: int = 0
    writeoff: int = 0
    journals: list[tuple[int, int]] = field(default_factory=list)

    def __post_init__(self):
        self.transit = list(self.unit_costs)

    def _journal(self, debit: int, credit: int):
        if debit != credit:
            raise ValueError("unbalanced journal")
        self.journals.append((debit, credit))

    def transfer(self, event_id: str, quantity: int, revenue: int):
        payload = ("transfer", quantity, revenue)
        if event_id in self.event_payloads:
            if self.event_payloads[event_id] != payload:
                raise ValueError("idempotency payload mismatch")
            return False
        if quantity <= 0 or quantity > len(self.transit):
            raise ValueError("invalid transfer quantity")
        costs = self.transit[:quantity]
        del self.transit[:quantity]
        cost = sum(costs)
        self.cogs += cost
        self.revenue += revenue
        self.event_payloads[event_id] = payload
        self._journal(cost + revenue, cost + revenue)
        return True

    def exception(self, event_id: str, quantity: int, kind: str):
        payload = ("exception", quantity, kind)
        if event_id in self.event_payloads:
            if self.event_payloads[event_id] != payload:
                raise ValueError("idempotency payload mismatch")
            return False
        if kind not in ("damaged", "lost") or quantity <= 0 or quantity > len(self.transit):
            raise ValueError("invalid exception")
        costs = self.transit[:quantity]
        del self.transit[:quantity]
        amount = sum(costs)
        self.writeoff += amount
        self.event_payloads[event_id] = payload
        self._journal(amount, amount)
        return True


class DispatchAccountingTests(unittest.TestCase):
    def test_dispatch_waits_in_transit_until_control_transfer(self):
        d = Dispatch("D1", [30000, 30000, 30000])
        self.assertEqual(sum(d.transit), 90000)
        self.assertEqual((d.revenue, d.cogs), (0, 0))
        d.transfer("R1", 3, 150000)
        self.assertEqual((d.revenue, d.cogs, sum(d.transit)), (150000, 90000, 0))

    def test_duplicate_transfer_is_idempotent_and_payload_mismatch_rejected(self):
        d = Dispatch("D2", [20000])
        self.assertTrue(d.transfer("R1", 1, 50000))
        self.assertFalse(d.transfer("R1", 1, 50000))
        self.assertEqual((d.revenue, d.cogs), (50000, 20000))
        with self.assertRaisesRegex(ValueError, "payload mismatch"):
            d.transfer("R1", 1, 60000)

    def test_partial_dispatches_keep_their_own_fifo_costs(self):
        first = Dispatch("D3-A", [20000, 40000])
        second = Dispatch("D3-B", [60000])
        second.transfer("R-B", 1, 100000)
        first.transfer("R-A", 2, 100000)
        self.assertEqual(first.cogs, 60000)
        self.assertEqual(second.cogs, 60000)

    def test_damaged_and_lost_are_not_sales_cogs(self):
        d = Dispatch("D4", [10000, 20000, 30000])
        d.transfer("GOOD", 1, 50000)
        d.exception("DAMAGE", 1, "damaged")
        d.exception("LOSS", 1, "lost")
        self.assertEqual(d.cogs, 10000)
        self.assertEqual(d.writeoff, 50000)
        self.assertEqual(d.revenue, 50000)
        self.assertEqual(sum(d.transit), 0)

    def test_all_journals_balance(self):
        d = Dispatch("D5", [15000, 25000])
        d.transfer("R", 1, 40000)
        d.exception("L", 1, "lost")
        self.assertTrue(all(debit == credit for debit, credit in d.journals))

    def test_over_transfer_is_rejected_without_mutation(self):
        d = Dispatch("D6", [10000])
        with self.assertRaisesRegex(ValueError, "invalid transfer"):
            d.transfer("R", 2, 50000)
        self.assertEqual((len(d.transit), d.revenue, d.cogs), (1, 0, 0))


if __name__ == "__main__":
    unittest.main()
