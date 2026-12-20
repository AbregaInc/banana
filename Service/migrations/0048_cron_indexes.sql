ALTER TABLE watches ADD COLUMN first_read_pending INTEGER NOT NULL DEFAULT 1;

UPDATE watches SET first_read_pending = 0
WHERE EXISTS (
  SELECT 1 FROM calendar_sync c
  WHERE c.google_sub = watches.google_sub AND c.calendar_id = watches.calendar_id
);

INSERT OR IGNORE INTO busy_snapshot (account_id, horizon_json, computed_at)
SELECT account_id, '{}', 0 FROM booking_handles;

CREATE INDEX calendar_sync_planned ON calendar_sync (COALESCE(planned_at, 0));
CREATE INDEX watches_calendar_status ON watches (google_sub, calendar_id, status);
CREATE INDEX watches_live_dirty ON watches (status, dirty_at) WHERE status = 'live' AND dirty_at IS NOT NULL;
CREATE INDEX watches_dirty ON watches (dirty_at) WHERE dirty_at IS NOT NULL;
CREATE INDEX watches_live_unread ON watches (status, first_read_pending, created_at, channel_id)
  WHERE status = 'live' AND first_read_pending = 1;
CREATE INDEX google_links_check ON google_links (COALESCE(checked_at, 0), sub)
  WHERE status = 'ok' AND refresh_token IS NOT NULL;
CREATE INDEX mail_mailboxes_read ON mail_mailboxes (read_at DESC, google_sub) WHERE read_at IS NOT NULL;
CREATE INDEX mail_mailboxes_watch_expires ON mail_mailboxes (COALESCE(watch_expires_at, 0), google_sub);
CREATE INDEX busy_snapshot_computed ON busy_snapshot (computed_at, account_id);
CREATE INDEX guest_grants_check ON guest_grants (COALESCE(checked_at, 0), sub)
  WHERE status = 'ok' AND refresh_token IS NOT NULL;
