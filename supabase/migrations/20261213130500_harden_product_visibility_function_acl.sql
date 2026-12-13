-- Keep the product visibility helper callable only by roles that need it.
-- The public product SELECT policy intentionally evaluates this helper for anon
-- and authenticated requests. Grant those roles explicitly instead of inheriting
-- EXECUTE through PUBLIC. The function itself returns only a boolean and keeps
-- archived-product visibility permission-gated.

REVOKE EXECUTE ON FUNCTION private.can_view_product(uuid, timestamptz) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION private.can_view_product(uuid, timestamptz) TO anon, authenticated;
