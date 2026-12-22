"""Pure in-memory seller account mapping contract tests.

These tests do not exercise PostgreSQL, RLS, or production code.
Run: python -m unittest discover -s tests/accounting -p 'test_seller_account_mapping_model.py' -v
"""
import unittest
from dataclasses import dataclass
from datetime import date


@dataclass(frozen=True)
class Account:
    account_id: str
    account_type: str
    normal_balance: str
    active: bool = True


@dataclass(frozen=True)
class Mapping:
    store_id: str
    semantic_key: str
    account_id: str
    effective_from: date
    effective_to: date | None = None


class MappingError(Exception):
    pass


def resolve_mapping(store_id, semantic_key, as_of, mappings, accounts):
    matches = [
        m for m in mappings
        if m.store_id == store_id
        and m.semantic_key == semantic_key
        and m.effective_from <= as_of
        and (m.effective_to is None or as_of <= m.effective_to)
    ]
    if len(matches) != 1:
        raise MappingError("mapping missing or ambiguous")
    account = accounts.get(matches[0].account_id)
    if account is None or not account.active:
        raise MappingError("account unavailable")
    return account


def validate_account(account, required_type, required_normal):
    if account.account_type != required_type or account.normal_balance != required_normal:
        raise MappingError("account type/normal balance mismatch")
    return True


class SellerMappingTests(unittest.TestCase):
    def setUp(self):
        self.accounts = {
            "inv-A": Account("inv-A", "asset", "debit"),
            "cogs-A": Account("cogs-A", "expense", "debit"),
            "rev-A": Account("rev-A", "revenue", "credit"),
            "inv-B": Account("inv-B", "asset", "debit"),
            "off": Account("off", "expense", "debit", False),
        }
        self.maps = [
            Mapping("store-A", "seller_inventory", "inv-A", date(2026, 1, 1)),
            Mapping("store-A", "seller_cogs", "cogs-A", date(2026, 1, 1)),
            Mapping("store-A", "seller_sales_revenue", "rev-A", date(2026, 1, 1)),
            Mapping("store-B", "seller_inventory", "inv-B", date(2026, 1, 1)),
        ]
        self.today = date(2026, 12, 22)

    def test_resolves_store_mapping(self):
        self.assertEqual(
            resolve_mapping("store-A", "seller_inventory", self.today, self.maps, self.accounts).account_id,
            "inv-A",
        )

    def test_cross_tenant_mapping_is_not_visible(self):
        with self.assertRaises(MappingError):
            resolve_mapping(
                "store-A", "seller_inventory", self.today,
                [m for m in self.maps if m.store_id == "store-B"], self.accounts,
            )

    def test_missing_mapping_fails_closed(self):
        with self.assertRaises(MappingError):
            resolve_mapping("store-A", "seller_damage", self.today, self.maps, self.accounts)

    def test_duplicate_active_mapping_is_ambiguous(self):
        duplicate = self.maps + [
            Mapping("store-A", "seller_inventory", "inv-B", date(2026, 6, 1))
        ]
        with self.assertRaises(MappingError):
            resolve_mapping("store-A", "seller_inventory", self.today, duplicate, self.accounts)

    def test_inactive_account_fails_closed(self):
        maps = self.maps + [
            Mapping("store-A", "seller_loss", "off", date(2026, 1, 1))
        ]
        with self.assertRaises(MappingError):
            resolve_mapping("store-A", "seller_loss", self.today, maps, self.accounts)

    def test_inventory_mapping_requires_asset_debit(self):
        self.assertTrue(validate_account(self.accounts["inv-A"], "asset", "debit"))

    def test_wrong_account_type_rejected(self):
        with self.assertRaises(MappingError):
            validate_account(self.accounts["cogs-A"], "asset", "debit")

    def test_wrong_normal_balance_rejected(self):
        with self.assertRaises(MappingError):
            validate_account(self.accounts["rev-A"], "revenue", "debit")

    def test_revenue_mapping_uses_credit_normal_balance(self):
        self.assertTrue(validate_account(self.accounts["rev-A"], "revenue", "credit"))

    def test_mapping_effective_date_is_enforced(self):
        with self.assertRaises(MappingError):
            resolve_mapping("store-A", "seller_inventory", date(2025, 12, 31), self.maps, self.accounts)


if __name__ == "__main__":
    unittest.main(verbosity=2)
