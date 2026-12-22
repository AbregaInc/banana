CREATE TABLE fitness_access (
  account_id TEXT PRIMARY KEY NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
  enabled INTEGER NOT NULL CHECK (enabled IN (0, 1)),
  expires_at BIGINT,
  updated_at BIGINT NOT NULL
);
