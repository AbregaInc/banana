import { googleCapabilities } from "./feature-access.js";

export const ENROLL_EMAIL = `INSERT INTO feature_access (account_id, feature, enabled, expires_at, updated_at)
  SELECT g.account_id, 'email', 1, NULL, ? FROM google_links g
  WHERE g.sub = ? AND g.account_id = ? AND g.status = 'ok' AND g.refresh_token IS NOT NULL
    AND NOT EXISTS (SELECT 1 FROM devices d WHERE d.account_id = g.account_id AND d.provider_protocol < 1)
  ON CONFLICT(account_id, feature) DO NOTHING`;

export function mailEnrollmentStatement(config, requested, google, account, now) {
  if (config.mailEnrollment !== true || requested !== true) return null;
  if (!googleCapabilities(google).mailModify) return null;
  return { sql: ENROLL_EMAIL, params: [now, google.sub, account] };
}
