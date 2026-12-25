export const FEATURES = Object.freeze(['email', 'calendarCloud', 'whatsapp', 'fitness']);
export const POLICY_TTL = 15 * 60 * 1000;
export const FITNESS_ACCESS = 'SELECT enabled, expires_at FROM fitness_access WHERE account_id = ?';
export const ACCOUNT_FEATURES = `SELECT feature, enabled, expires_at FROM feature_access WHERE account_id = ?
  UNION ALL SELECT 'fitness' AS feature, enabled, expires_at FROM fitness_access WHERE account_id = ?`;

const productionFeatures = Object.freeze(['calendarCloud', 'email']);

export async function featureAllowed(deps, account, feature) {
  if (deps.config?.productionFeatures) return Boolean(account) && productionFeatures.includes(feature);
  if (!account || !FEATURES.includes(feature) || !await providerDevicesReady(deps, account)) return false;
  const row = feature === 'fitness' ? await deps.db.first(FITNESS_ACCESS, account) : await deps.db.first(
    'SELECT enabled, expires_at FROM feature_access WHERE account_id = ? AND feature = ?', account, feature);
  return Number(row?.enabled) === 1 && (row.expires_at == null || Number(row.expires_at) > deps.now());
}

export async function featurePolicy(deps, account) {
  const now = deps.now();
  if (deps.config?.productionFeatures) {
    const enabled = account ? productionFeatures : [];
    return { version: 1, issuedAt: now, expiresAt: now + POLICY_TTL, enabled, persistent: enabled };
  }
  const rows = await deps.db.all(ACCOUNT_FEATURES, account, account);
  const ready = await providerDevicesReady(deps, account);
  const active = rows.filter(r => ready && FEATURES.includes(r.feature) && Number(r.enabled) === 1
    && (r.expires_at == null || Number(r.expires_at) > now));
  const persistent = active.filter(row => row.expires_at == null).map(row => row.feature).sort();
  return { version: 1, issuedAt: now,
    expiresAt: Math.min(now + POLICY_TTL, ...active.filter(r => r.expires_at != null).map(r => Number(r.expires_at))),
    enabled: active.map(r => r.feature).sort(),
    ...(persistent.length > 0 ? { persistent } : {}) };
}

export async function accountPolicy(deps, account, calendarTransport) {
  const policy = await featurePolicy(deps, account);
  if (!deps.config?.productionFeatures || calendarTransport === 'cloud') return policy;
  const enabled = policy.enabled.filter(name => name !== 'calendarCloud');
  return { ...policy, enabled, persistent: enabled };
}

export function googleCapabilities(link) {
  const scopes = new Set(String(link.scopes ?? '').split(/\s+/));
  const has = suffix => scopes.has(`https://www.googleapis.com/auth/${suffix}`);
  const connected = Boolean(link.has_token) && link.status === 'ok';
  return {
    calendarRead: connected && ['calendar', 'calendar.readonly', 'calendar.events', 'calendar.events.readonly'].some(has),
    calendarWrite: connected && ['calendar', 'calendar.events'].some(has),
    calendarList: connected && ['calendar', 'calendar.readonly', 'calendar.calendarlist', 'calendar.calendarlist.readonly'].some(has),
    mailRead: connected && has('gmail.modify'),
    mailModify: connected && has('gmail.modify'),
    mailSend: connected && has('gmail.modify'),
  };
}


export function linkedGoogleCapabilities(link) {
  return googleCapabilities(link);
}


export async function providerDevicesReady(deps, account) {
  return !(await deps.db.first('SELECT 1 AS legacy FROM devices WHERE account_id=? AND provider_protocol<1 LIMIT 1',account));
}

export function linkedGoogleScopes(link) {
 const scopes=[...new Set(String(link.scopes??'').split(/\s+/).filter(Boolean))].sort();
 return {calendar:scopes,mail:scopes};
}
