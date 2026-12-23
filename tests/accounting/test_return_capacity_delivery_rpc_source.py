"""Static source-contract checks for the isolated return-aware SQL draft.

These checks do not execute PostgreSQL and do not authorize deployment.
"""
from pathlib import Path
import unittest


SQL_PATH = (
    Path(__file__).resolve().parents[2]
    / "docs/accounting/drafts/return-capacity-rpc-patch.sql"
)


class ReturnCapacityRpcDraftTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.sql = SQL_PATH.read_text(encoding="utf-8")

    def test_draft_is_explicitly_non_deployable(self):
        self.assertIn("DRAFT ONLY — NOT A DEPLOYABLE MIGRATION", self.sql)
        self.assertIn("NOT been applied to Supabase", self.sql)

    def test_both_public_rpcs_use_the_same_capacity_helper(self):
        self.assertGreaterEqual(
            self.sql.count("private.delivery_allocation_dispatch_capacity("), 3
        )
        self.assertIn("CREATE OR REPLACE FUNCTION public.seller_create_order_delivery", self.sql)
        self.assertIn("CREATE OR REPLACE FUNCTION public.seller_get_delivery_candidates", self.sql)

    def test_returned_delivery_remains_assigned(self):
        self.assertIn("AND d.status <> 'cancelled'", self.sql)
        self.assertNotIn("d.status NOT IN ('cancelled','returned')", self.sql)
        self.assertNotIn("d.status NOT IN ('cancelled', 'returned')", self.sql)

    def test_only_verified_good_return_quantity_restores_capacity(self):
        self.assertIn("sum(i.good_quantity)", self.sql)
        self.assertIn(
            "greatest(p_fulfilled_quantity + inspected_good.quantity - assigned.quantity, 0)",
            self.sql,
        )

    def test_creation_keeps_allocation_row_lock_and_authoritative_check(self):
        self.assertIn("FOR UPDATE;", self.sql)
        self.assertIn("IF v_quantity > v_available THEN", self.sql)
        self.assertIn("DELIVERY_QUANTITY_EXCEEDS_ELIGIBLE_DISPATCH_QUANTITY", self.sql)

    def test_null_item_payload_is_rejected(self):
        self.assertIn("jsonb_typeof(p_items) IS DISTINCT FROM 'array'", self.sql)

    def test_security_definer_functions_keep_empty_search_path_and_restricted_grants(self):
        self.assertGreaterEqual(self.sql.count("SECURITY DEFINER"), 3)
        self.assertGreaterEqual(self.sql.count("SET search_path = ''"), 3)
        self.assertGreaterEqual(
            self.sql.count("FROM PUBLIC, anon, authenticated, service_role;"), 3
        )
        self.assertIn("TO authenticated;", self.sql)

    def test_capacity_is_tenant_and_order_scoped(self):
        self.assertIn("i.store_id = p_store_id", self.sql)
        self.assertIn("i.order_id = p_order_id", self.sql)
        self.assertIn("i.allocation_id = p_allocation_id", self.sql)
        self.assertIn("di.store_id = p_store_id", self.sql)
        self.assertIn("di.order_id = p_order_id", self.sql)
        self.assertIn("di.allocation_id = p_allocation_id", self.sql)


if __name__ == "__main__":
    unittest.main(verbosity=2)
