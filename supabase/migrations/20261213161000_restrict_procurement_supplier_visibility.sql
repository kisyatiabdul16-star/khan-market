-- Keep warehouse receiving roles away from the buyer-private supplier directory.
-- Warehouse access will be granted through the narrower goods_receipt.view permission.

BEGIN;

DELETE FROM private.store_role_permissions
WHERE role_name = 'warehouse_staff'
  AND permission_key = 'procurement.view';

COMMIT;
