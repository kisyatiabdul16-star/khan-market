"""Static source-contract checks for the recovered supplier receipt SQL.

Run from repository root:
    python -m unittest -v tests.accounting.test_procurement_receipt_sql_contract
"""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
RECEIPT_SQL = (ROOT / "supabase/migrations/20261213170000_supplier_goods_receipt_inventory_posting.sql").read_text()
PO_SQL = (ROOT / "supabase/migrations/20261213160000_procurement_supplier_po_foundation.sql").read_text()
CANCEL_GUARD_SQL = (ROOT / "supabase/migrations/20261216210000_block_cancelled_supplier_receipt_posting.sql").read_text()


def section(source: str, start: str, end: str) -> str:
    begin = source.index(start)
    finish = source.index(end, begin + len(start))
    return source[begin:finish]


class ProcurementReceiptSqlContractTests(unittest.TestCase):
    def test_receipt_items_do_not_claim_to_be_valued_fifo_layers(self):
        receipt_items = section(
            RECEIPT_SQL,
            "CREATE TABLE private.supplier_goods_receipt_items",
            "CREATE INDEX supplier_goods_receipts_store_status_idx",
        )
        for missing in ("unit_cost", "landed_cost", "fx_rate", "cost_layer_id", "valuation_currency"):
            self.assertNotIn(missing, receipt_items)

    def test_po_unit_price_exists_but_is_not_receipt_cost_snapshot(self):
        po_items = section(
            PO_SQL,
            "CREATE TABLE private.purchase_order_items",
            "CREATE INDEX store_suppliers_store_active_idx",
        )
        self.assertIn("unit_price numeric(20,4)", po_items)
        self.assertIn("line_total numeric(24,4)", po_items)
        receipt_items = section(
            RECEIPT_SQL,
            "CREATE TABLE private.supplier_goods_receipt_items",
            "CREATE INDEX supplier_goods_receipts_store_status_idx",
        )
        self.assertNotIn("unit_price", receipt_items)

    def test_receipt_post_is_quantity_only_and_does_not_create_fifo_layers(self):
        post_fn = section(
            RECEIPT_SQL,
            "CREATE OR REPLACE FUNCTION public.seller_post_supplier_goods_receipt",
            "CREATE OR REPLACE FUNCTION public.seller_list_supplier_goods_receipts",
        )
        self.assertIn("UPDATE public.inventory_balances", post_fn)
        self.assertIn("INSERT INTO public.inventory_movements", post_fn)
        self.assertIn("accepted_good_quantity", post_fn)
        self.assertIn("accepted_damaged_quantity", post_fn)
        for absent in ("fifo_cost_layers", "cost_layer_consumptions", "seller_journal_entries"):
            self.assertNotIn(absent, post_fn)

    def test_cancelled_receipt_is_rejected_before_inventory_side_effects(self):
        status_guard = CANCEL_GUARD_SQL.index("IF v_status <> 'draft' THEN")
        first_inventory_write = CANCEL_GUARD_SQL.index("INSERT INTO public.inventory_balances")
        self.assertLess(status_guard, first_inventory_write)
        self.assertIn("SUPPLIER_GOODS_RECEIPT_NOT_DRAFT", CANCEL_GUARD_SQL)

    def test_posted_receipt_uses_same_request_replay_and_blocks_other_states(self):
        self.assertIn("SUPPLIER_GOODS_RECEIPT_ALREADY_POSTED", CANCEL_GUARD_SQL)
        self.assertIn("IDEMPOTENCY_KEY_REUSED_WITH_DIFFERENT_RECEIPT", CANCEL_GUARD_SQL)
        self.assertIn("post_request_id = p_request_id", CANCEL_GUARD_SQL)


if __name__ == "__main__":
    unittest.main()
