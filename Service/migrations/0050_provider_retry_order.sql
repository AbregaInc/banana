CREATE INDEX provider_operations_retry_order
  ON provider_operations(account_id, max(created_at, sweep_after), created_at, operation_id)
  WHERE state IN ('pending','running','uncertain');

ALTER TABLE provider_operations ADD COLUMN queue TEXT;
CREATE INDEX provider_operations_admission ON provider_operations(account_id, queue, created_at)
  WHERE state='pending' AND dispatch_cipher IS NULL;
