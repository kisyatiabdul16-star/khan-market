"""Static delivery SQL contract checks for COGS evidence integration.

Run from repository root:
    python -m unittest -v tests.accounting.test_delivery_sql_evidence_contract
"""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
MIG = ROOT / "supabase/migrations"
FOUNDATION = (MIG / "20261213081235_seller_delivery_handoff_tracking_foundation.sql").read_text().lower()
CREATE = (MIG / "20261213084500_seller_delivery_creation_rpc.sql").read_text().lower()
STATUS = (MIG / "20261213085000_seller_delivery_status_rpc.sql").read_text().lower()
PROOF = (MIG / "20261213090300_seller_delivery_proof_idempotency_fix.sql").read_text().lower()


def section(source, start, end):
    a = source.index(start)
    b = source.index(end, a + len(start))
    return source[a:b]


class DeliverySqlEvidenceContractTests(unittest.TestCase):
    def test_delivery_items_store_planned_quantity_only(self):
        items = section(FOUNDATION, "create table private.order_delivery_items", "create table private.order_delivery_events")
        self.assertIn("quantity bigint not null", items)
        for field in ("accepted_quantity", "received_quantity", "damaged_quantity", "missing_quantity"):
            self.assertNotIn(field, items)

    def test_delivery_creation_checks_fulfilled_allocation(self):
        fn = section(CREATE, "create or replace function public.seller_create_order_delivery", "revoke all on function")
        self.assertIn("fulfilled_quantity", fn)
        self.assertIn("delivery_quantity_exceeds_fulfilled_quantity", fn)

    def test_delivery_creation_does_not_deduct_stock_again(self):
        fn = section(CREATE, "create or replace function public.seller_create_order_delivery", "revoke all on function")
        self.assertNotIn("update public.inventory_balances", fn)
        self.assertNotIn("insert into public.inventory_movements", fn)

    def test_handoff_is_delivery_level_not_item_quantity_evidence(self):
        fn = section(STATUS, "create or replace function public.seller_update_order_delivery_status", "revoke all on function")
        self.assertIn("handed_over_at", fn)
        self.assertIn("insert into private.order_delivery_events", fn)
        self.assertNotIn("order_delivery_items", fn)
        self.assertNotIn("accepted_quantity", fn)

    def test_proof_is_delivery_level_not_item_quantity_evidence(self):
        fn = section(PROOF, "create or replace function public.seller_record_order_delivery_proof", "revoke all on function")
        self.assertIn("status='delivered'", fn)
        self.assertNotIn("order_delivery_items", fn)
        self.assertNotIn("received_good_quantity", fn)
        self.assertNotIn("damaged_quantity", fn)
        self.assertNotIn("missing_quantity", fn)


if __name__ == "__main__":
    unittest.main()
