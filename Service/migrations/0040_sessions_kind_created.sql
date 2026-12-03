-- The job deletes web sessions past their 30 days and handoffs never redeemed, by kind and age.
-- Without this index it read every session (guests' too) every 15 minutes.
CREATE INDEX sessions_kind_created ON sessions (kind, created_at);
