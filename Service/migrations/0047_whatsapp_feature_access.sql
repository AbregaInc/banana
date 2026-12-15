CREATE TABLE feature_access_next (
  account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
  feature TEXT NOT NULL CHECK (feature IN ('email', 'calendarCloud', 'whatsapp')),
  enabled INTEGER NOT NULL CHECK (enabled IN (0, 1)),
  expires_at BIGINT,
  updated_at BIGINT NOT NULL,
  PRIMARY KEY (account_id, feature)
);
INSERT INTO feature_access_next (account_id, feature, enabled, expires_at, updated_at)
SELECT account_id, feature, enabled, expires_at, updated_at FROM feature_access;
DROP TABLE feature_access;
ALTER TABLE feature_access_next RENAME TO feature_access;
CREATE TRIGGER sender_feature_changed AFTER UPDATE OF enabled, expires_at ON feature_access
WHEN NEW.feature='email' AND (NEW.enabled<>OLD.enabled OR NEW.expires_at IS NOT OLD.expires_at)
BEGIN
  UPDATE google_links SET contact_epoch=contact_epoch+1 WHERE account_id=NEW.account_id;
  DELETE FROM sender_contact_syncs WHERE account_id=NEW.account_id;
END;
CREATE TRIGGER sender_feature_removed AFTER DELETE ON feature_access WHEN OLD.feature='email'
BEGIN
  UPDATE google_links SET contact_epoch=contact_epoch+1 WHERE account_id=OLD.account_id;
  DELETE FROM sender_contact_syncs WHERE account_id=OLD.account_id;
END;
