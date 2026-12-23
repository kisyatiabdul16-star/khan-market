"""Static safety contracts for the isolated seller FIFO/subledger SQL prototype."""
from pathlib import Path
import unittest


SQL_PATH = (
    Path(__file__).resolve().parents[2]
    / "docs/accounting/drafts/seller-fifo-subledger-prototype.sql"
)


class SellerFifoSubledgerSqlTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.sql = SQL_PATH.read_text(encoding="utf-8")

    def test_prototype_is_not_a_production_migration(self):
        self.assertIn("DRAFT ONLY", self.sql)
        self.assertIn("does NOT recognize COGS", self.sql)

    def test_fifo_consumption_is_ordered_and_locked(self):
        self.assertIn("ORDER BY l.received_at,l.id", self.sql)
        self.assertIn("FOR UPDATE OF b", self.sql)
        self.assertIn("remaining_quantity", self.sql)
        self.assertIn("remaining_value", self.sql)

    def test_only_saleable_layers_are_consumed(self):
        self.assertIn("l.layer_kind='saleable'", self.sql)
        self.assertNotIn("l.layer_kind IN ('saleable','damaged')", self.sql)

    def test_physical_quantity_is_not_deducted_twice(self):
        self.assertNotIn("UPDATE public.inventory_balances", self.sql)
        self.assertIn("does not recognize COGS or change physical stock quantities", self.sql)

    def test_value_is_reclassified_to_inventory_in_transit(self):
        self.assertIn("'seller_inventory_in_transit'", self.sql)
        self.assertIn("'seller_inventory'", self.sql)
        self.assertIn("Inventory in transit at FIFO carrying value", self.sql)
        self.assertIn("Reclassify seller inventory to in-transit", self.sql)

    def test_existing_fulfillment_rpc_is_wrapped_atomically(self):
        self.assertIn("RENAME TO seller_complete_order_with_inventory_fulfillment_quantity_only", self.sql)
        self.assertIn("seller_complete_order_with_inventory_fulfillment_quantity_only(p_order_id,p_request_id)", self.sql)
        self.assertIn("seller_post_dispatch_inventory_issue(p_order_id,p_request_id)", self.sql)
        self.assertIn("ROLLS BACK", self.sql.upper())

    def test_quantity_only_and_internal_cost_rpcs_are_not_client_callable(self):
        self.assertIn("REVOKE ALL ON FUNCTION public.seller_complete_order_with_inventory_fulfillment_quantity_only", self.sql)
        self.assertIn("REVOKE ALL ON FUNCTION public.seller_post_dispatch_inventory_issue", self.sql)
        self.assertIn("GRANT EXECUTE ON FUNCTION public.seller_complete_order_with_inventory_fulfillment(bigint,uuid)", self.sql)

    def test_private_tables_are_not_directly_granted(self):
        self.assertIn("ENABLE ROW LEVEL SECURITY", self.sql)
        self.assertIn("FROM PUBLIC, anon, authenticated, service_role", self.sql)

    def test_seller_journal_is_tenant_scoped_and_balanced(self):
        self.assertIn("UNIQUE (store_id, idempotency_key)", self.sql)
        self.assertIn("UNIQUE (store_id, source_type, source_id)", self.sql)
        self.assertIn("total_debits=total_credits", self.sql)
        self.assertIn("account_code_snapshot", self.sql)
        self.assertIn("semantic_key_snapshot", self.sql)

    def test_platform_global_journal_is_not_used(self):
        self.assertNotIn("public.journal_entries", self.sql)
        self.assertNotIn("public.post_journal_entry", self.sql)


if __name__ == "__main__":
    unittest.main(verbosity=2)
