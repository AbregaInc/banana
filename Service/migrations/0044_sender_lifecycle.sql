ALTER TABLE google_links ADD COLUMN contact_epoch INTEGER NOT NULL DEFAULT 0;
ALTER TABLE sender_contacts ADD COLUMN grant_epoch INTEGER NOT NULL DEFAULT 0;
CREATE TRIGGER sender_grant_changed AFTER UPDATE OF refresh_token, scopes, status ON google_links
WHEN OLD.refresh_token IS NOT NEW.refresh_token OR OLD.scopes <> NEW.scopes OR OLD.status <> NEW.status
BEGIN
  UPDATE google_links SET contact_epoch=contact_epoch+1 WHERE sub=NEW.sub;
  DELETE FROM sender_contact_syncs WHERE account_id=NEW.account_id AND google_sub=NEW.sub;
END;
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

CREATE INDEX sender_images_expiry ON sender_images(expires_at,key);
CREATE TABLE sender_objects (image TEXT PRIMARY KEY, object_key TEXT NOT NULL UNIQUE, touched_at INTEGER NOT NULL);
INSERT INTO sender_objects SELECT image,'senders/shared/'||image,max(checked_at) FROM sender_images WHERE image IS NOT NULL GROUP BY image;
CREATE TABLE sender_object_trash(object_key TEXT PRIMARY KEY);
CREATE TRIGGER sender_object_retired AFTER DELETE ON sender_objects BEGIN
  INSERT OR IGNORE INTO sender_object_trash VALUES (OLD.object_key);
END;

CREATE TABLE sender_private_objects(
  account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE, image TEXT NOT NULL,
  object_key TEXT NOT NULL UNIQUE, touched_at INTEGER NOT NULL, PRIMARY KEY(account_id,image)
);
INSERT INTO sender_private_objects
SELECT c.account_id,c.image,'senders/u/'||c.account_id||'/'||c.image,coalesce(max(c.image_checked_at),0)
FROM sender_contacts c JOIN accounts a ON a.id=c.account_id WHERE c.image IS NOT NULL GROUP BY c.account_id,c.image;
CREATE TRIGGER sender_private_object_retired AFTER DELETE ON sender_private_objects BEGIN
  INSERT OR IGNORE INTO sender_object_trash VALUES (OLD.object_key);
END;

CREATE TABLE sender_retired_grants(account_id TEXT NOT NULL,google_sub TEXT NOT NULL,through_epoch INTEGER NOT NULL,
  PRIMARY KEY(account_id,google_sub));
CREATE INDEX sender_contacts_grant ON sender_contacts(account_id,google_sub,grant_epoch);
INSERT INTO sender_retired_grants
SELECT c.account_id,c.google_sub,max(c.grant_epoch) FROM sender_contacts c WHERE NOT EXISTS
  (SELECT 1 FROM google_links g WHERE g.account_id=c.account_id AND g.sub=c.google_sub AND g.status='ok'
   AND g.refresh_token IS NOT NULL AND (instr(' '||g.scopes||' ',' https://www.googleapis.com/auth/contacts.readonly ')>0
      OR instr(' '||g.scopes||' ',' https://www.googleapis.com/auth/contacts.other.readonly ')>0))
GROUP BY c.account_id,c.google_sub;
CREATE TRIGGER sender_contacts_retire_epoch AFTER UPDATE OF contact_epoch ON google_links
WHEN OLD.contact_epoch<NEW.contact_epoch BEGIN
  INSERT INTO sender_retired_grants VALUES(OLD.account_id,OLD.sub,OLD.contact_epoch)
  ON CONFLICT(account_id,google_sub) DO UPDATE SET through_epoch=max(through_epoch,excluded.through_epoch);
END;
