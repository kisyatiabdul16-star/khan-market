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


@dataclass
class CostLayer:
    layer_id: str
    received_sequence: int
    remaining_quantity: int
    unit_cost: int


class FIFOAllocator:
    """Pure model: deterministic FIFO allocation over supplied cost layers."""
    def __init__(self, layers):
        self.layers = sorted(layers, key=lambda layer: (layer.received_sequence, layer.layer_id))
        self.events = {}
        self.allocations = {}

    def allocate(self, dispatch_id: str, event_id: str, quantity: int):
        payload = (dispatch_id, quantity)
        if event_id in self.events:
            if self.events[event_id] != payload:
                raise ValueError("IDEMPOTENCY_PAYLOAD_MISMATCH")
            return self.allocations[event_id]
        if quantity <= 0:
            raise ValueError("INVALID_QUANTITY")
        if sum(layer.remaining_quantity for layer in self.layers) < quantity:
            raise ValueError("INSUFFICIENT_COSTED_STOCK")

        remaining = quantity
        slices = []
        for layer in self.layers:
            if remaining == 0:
                break
            take = min(layer.remaining_quantity, remaining)
            if take:
                slices.append((layer.layer_id, take, layer.unit_cost, take * layer.unit_cost))
                layer.remaining_quantity -= take
                remaining -= take

        allocation = tuple(slices)
        self.events[event_id] = payload
        self.allocations[event_id] = allocation
        return allocation


class FIFOAllocationTests(unittest.TestCase):
    def setUp(self):
        self.fifo = FIFOAllocator([
            CostLayer("L1", 1, 2, 10000),
            CostLayer("L2", 2, 3, 12000),
            CostLayer("L3", 3, 5, 15000),
        ])

    def test_consumes_oldest_layer_first(self):
        self.assertEqual(
            self.fifo.allocate("D1", "E1", 3),
            (("L1", 2, 10000, 20000), ("L2", 1, 12000, 12000)),
        )

    def test_partial_layer_balance_is_preserved(self):
        self.fifo.allocate("D1", "E1", 3)
        self.assertEqual(
            [(layer.layer_id, layer.remaining_quantity) for layer in self.fifo.layers],
            [("L1", 0), ("L2", 2), ("L3", 5)],
        )

    def test_separate_dispatches_consume_remaining_fifo(self):
        first = self.fifo.allocate("D1", "E1", 2)
        second = self.fifo.allocate("D2", "E2", 2)
        self.assertEqual((first[0][0], second[0][0]), ("L1", "L2"))
        self.assertEqual((sum(row[3] for row in first), sum(row[3] for row in second)), (20000, 24000))

    def test_duplicate_event_replays_identical_allocation(self):
        first = self.fifo.allocate("D1", "E1", 3)
        replay = self.fifo.allocate("D1", "E1", 3)
        self.assertEqual(first, replay)
        self.assertEqual(sum(layer.remaining_quantity for layer in self.fifo.layers), 7)

    def test_event_key_cannot_be_reused_with_different_payload(self):
        self.fifo.allocate("D1", "E1", 2)
        with self.assertRaisesRegex(ValueError, "IDEMPOTENCY_PAYLOAD_MISMATCH"):
            self.fifo.allocate("D1", "E1", 3)

    def test_insufficient_costed_stock_has_no_partial_mutation(self):
        before = [layer.remaining_quantity for layer in self.fifo.layers]
        with self.assertRaisesRegex(ValueError, "INSUFFICIENT_COSTED_STOCK"):
            self.fifo.allocate("D1", "E1", 11)
        self.assertEqual([layer.remaining_quantity for layer in self.fifo.layers], before)
        self.assertNotIn("E1", self.fifo.events)

    def test_zero_or_negative_quantity_is_rejected(self):
        for quantity in (0, -1):
            with self.assertRaisesRegex(ValueError, "INVALID_QUANTITY"):
                self.fifo.allocate("D1", f"E{quantity}", quantity)

    def test_equal_receipt_sequence_uses_deterministic_tiebreak(self):
        fifo = FIFOAllocator([
            CostLayer("Z", 7, 1, 900),
            CostLayer("A", 7, 1, 800),
        ])
        self.assertEqual(fifo.allocate("D1", "E1", 1)[0][0], "A")
