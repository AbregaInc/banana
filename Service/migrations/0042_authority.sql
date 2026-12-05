-- Old guest sessions can prefill forms. Only a booking bound to a particular session can be managed without address verification.
ALTER TABLE bookings ADD COLUMN booked_session_hash TEXT;
CREATE INDEX bookings_browser_upcoming ON bookings(account_id, guest_email, booked_session_hash, start_at);

-- Preserve already-issued sessions whose server-saved subject still has authority. Unrecognized
-- legacy rows fail closed. Retiring their session also removes the compatibility mapping.
CREATE TABLE legacy_web_subjects(token_hash TEXT PRIMARY KEY REFERENCES sessions(token_hash) ON DELETE CASCADE, sub TEXT NOT NULL);
INSERT INTO legacy_web_subjects
SELECT token_hash, subject FROM (
  SELECT s.token_hash, s.account_id, a.kind, CASE WHEN json_valid(s.profile) THEN
      json_extract(s.profile,CASE s.kind WHEN 'web' THEN '$.sub' ELSE '$.identity.sub' END) END subject
  FROM sessions s JOIN accounts a ON a.id=s.account_id WHERE s.kind IN ('web','web-handoff') AND s.google_sub IS NULL
) old WHERE typeof(subject)='text' AND (kind='guest' OR EXISTS
  (SELECT 1 FROM google_links g WHERE g.account_id=old.account_id AND g.sub=old.subject AND g.status<>'unlinked'));

CREATE TABLE legacy_feed_revocations(id TEXT PRIMARY KEY REFERENCES web_personal_feeds(id) ON DELETE CASCADE, at INTEGER NOT NULL);
INSERT INTO legacy_feed_revocations SELECT id, CAST(strftime('%s','now') AS INTEGER)*1000 FROM web_personal_feeds f
WHERE f.revoked_at IS NULL AND NOT EXISTS (SELECT 1 FROM google_links g WHERE g.account_id=f.owner_id AND g.sub=f.creator_sub AND g.status<>'unlinked');
CREATE VIEW web_personal_feed_state AS
SELECT f.id,f.owner_id,f.creator_sub,f.name,f.token_hash,f.policy,f.issued_version,f.created_at,f.last_used_at,
       coalesce(f.revoked_at,r.at) revoked_at FROM web_personal_feeds f LEFT JOIN legacy_feed_revocations r USING(id);
