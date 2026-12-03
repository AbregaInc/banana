-- The shared APNs provider token is a bearer credential: it is stored sealed with TOKEN_KEY, and
-- replaced by comparing the SHA-256 of the plain token. A plain row from before (no hash) counts as
-- absent; apns.js deletes it and makes a fresh token (at most 60 minutes of life) on the next push.
ALTER TABLE apns_provider_tokens ADD COLUMN token_sha256 TEXT;
