CREATE TABLE job_cursors (name TEXT PRIMARY KEY, account_id TEXT NOT NULL);
ALTER TABLE provider_operations ADD COLUMN sweep_after INTEGER NOT NULL DEFAULT 0;
CREATE INDEX provider_operations_sweep_order ON provider_operations(account_id, created_at, operation_id)
  WHERE state IN ('pending','running','uncertain');
CREATE INDEX alerts_pending_account ON alerts(account_id, due_at, id) WHERE status='pending';
