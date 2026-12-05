ALTER TABLE sessions ADD COLUMN install_id TEXT;
CREATE UNIQUE INDEX sessions_active_install ON sessions(install_id)
  WHERE kind='person' AND install_id IS NOT NULL AND ended_at IS NULL;
CREATE INDEX sessions_install_history ON sessions(install_id,ended_at) WHERE install_id IS NOT NULL;
CREATE INDEX sessions_legacy_activity ON sessions(account_id,last_used_at DESC,created_at DESC,token_hash)
  WHERE kind='person' AND install_id IS NULL;
-- Previous releases did not record the installation. Keep the most recently used legacy sessions
-- per account, up to the existing 25-device allowance, before enforcing installation rotation.
CREATE TABLE retired_legacy_sessions(token_hash TEXT PRIMARY KEY REFERENCES sessions(token_hash) ON DELETE CASCADE, at INTEGER NOT NULL);
INSERT INTO retired_legacy_sessions SELECT token_hash, CAST(strftime('%s','now') AS INTEGER)*1000 FROM (SELECT token_hash,row_number() OVER
    (PARTITION BY account_id ORDER BY last_used_at DESC,created_at DESC,token_hash) AS rank
    FROM sessions WHERE kind='person' AND install_id IS NULL) WHERE rank>25;
CREATE TRIGGER protect_device_secret BEFORE UPDATE OF secret_hash ON devices
WHEN OLD.secret_hash IS NOT NULL AND NEW.secret_hash IS NOT OLD.secret_hash
BEGIN SELECT RAISE(ABORT,'device_taken'); END;
