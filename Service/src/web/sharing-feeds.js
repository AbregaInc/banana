import { newId, newSessionToken, sha256Hex, hmacHex, constantTimeEqual } from '../crypto.js';
import { allowedTypes, feedAccess, feedPolicy, normalizePolicy, policyExpired } from './sharing-policy.js';
import { feedCSV } from './feed-format.js';
import { CATALOG } from '../catalog.js';
import { contentVersion } from './status.js';
import { createSigner } from '../booking/sign.js';
import { feedQuery } from './feed-query.js';
import { purposeHmac } from '../derived-keys.js';

const HOUR = 3_600_000;
const MAX_RESPONSE_BYTES = 8 * 1024 * 1024;
const EXPORT_CONCURRENCY = 6;
const encoder = new TextEncoder();
const parse = text => { try { return JSON.parse(text); } catch { return null; } };

export function sharingFeeds(app, deps, { owner, signedIn, shared, ownerRow, body, spaceFor, webOrigin,
  readSharedRecords, blobResponse, readHealthSnapshotBlob, calendarResponse, checkedPolicy }) {
  const { db, now } = deps;
  const signer = createSigner(deps.config.tokenKey);
  const fail = (c, status = 404, error = 'feed_unavailable') => c.json({ error }, status);
  const published = row => row && ['invited', 'active'].includes(row.status) && row.policy
    && !policyExpired(parse(row.policy), now()) && parse(row.policy)?.allowFeeds === true;
  const sign = (purpose, text) => purposeHmac(deps.config.tokenKey, purpose, text);
  const signedBy = async (purpose, text, sig) => typeof sig === 'string'
    && (constantTimeEqual(sig, await sign(purpose, text)) || constantTimeEqual(sig, await hmacHex(deps.config.tokenKey, text)));
  const urlText = feed => JSON.stringify(['share-feed-url-v1', feed.id, feed.token_hash]);
  const urlSignature = feed => sign('share feed url', urlText(feed));
  const blobText = (feed, type, id, field, expires) => JSON.stringify(['share-feed-blob-v1', feed, type, id, field, expires]);
  const baseURL = id => `${webOrigin}/app/feeds/${id}`;
  function issuedURLs(url) {
    const manifest = new URL(url), data = new URL(url);
    manifest.searchParams.set('view', 'manifest'); data.searchParams.set('types', 'all'); data.searchParams.set('format', 'json');
    return { url: url.href, manifestURL: manifest.href, dataURL: data.href };
  }
  const accessSummary = feedAccess;
  async function analysis(c, types) {
    const phone = types.includes('health.workout') || (types.includes('health.snapshot') && c.get('share').policy.sections.workouts)
      ? await db.first("SELECT bundle FROM devices WHERE account_id = ? AND platform = 'iphone' ORDER BY last_sync_at DESC, updated_at DESC, id LIMIT 1", c.get('share').row.owner_id) : null;
    return {schema: 'banana.analysis.v1', ownBundleID: phone?.bundle ?? null,
      importerURL: `${webOrigin}/app/assets/feed-import.js`, schemaURL: `${webOrigin}/app/assets/analysis-schema.json`};
  }

  const management = ownerMode => async (c, next) => {
    const row = ownerMode ? await ownerRow(c) : c.get('share')?.row;
    if (!published(row) || (!ownerMode && c.get('share')?.preview)) return fail(c, 403);
    c.set('feedOwner', ownerMode); c.set('feedShare', row); return next();
  };
  const summary = (f, who) => ({ id: f.id, name: f.name, createdAt: f.created_at,
    lastUsedAt: f.last_used_at, revokedAt: f.revoked_at, expiresOn: parse(f.policy)?.expiresOn ?? null,
    createdByYou: f.creator_sub === who.sub });
  for (const ownerMode of [true, false]) {
    const prefix = `/app/api/${ownerMode ? 'shares' : 'shared'}/:id/feeds`;
    const guards = ownerMode ? [owner, management(true)] : [signedIn, shared, management(false)];
    app.get(prefix, ...guards, async c => {
      const row = c.get('feedShare'), who = c.get('web');
      const feeds = await db.all(`SELECT * FROM web_share_feeds WHERE share_id = ?${ownerMode ? '' : ' AND creator_sub = ?'} ORDER BY created_at, id`,
        row.id, ...(ownerMode ? [] : [who.sub]));
      return c.json({ feeds: feeds.map(f => {
        const effective = f.revoked_at == null ? feedPolicy(parse(f.policy), parse(row.policy)) : null;
        return { ...summary(f, who), ...(effective ? { access: accessSummary(effective), expiresOn: effective.expiresOn ?? null } : {}) };
      }) });
    });
    app.post(prefix, ...guards, async c => {
      const input = await body(c), row = c.get('feedShare'), who = c.get('web');
      if (!input) return fail(c, 403);
      const name = typeof input?.name === 'string' ? input.name.trim() : '';
      if (!name || name.length > 100 || /[\u0000-\u001f]/.test(name)) return fail(c, 400, 'Choose a name for this connection.');
      const id = newId(deps.random), token = newSessionToken(deps.random), hash = await sha256Hex(token);
      const result = await db.run(`INSERT INTO web_share_feeds (id, share_id, creator_sub, name, token_hash, policy, issued_version, created_at)
        SELECT ?, ?, ?, ?, ?, ?, ?, ? WHERE (SELECT COUNT(*) FROM web_share_feeds WHERE share_id = ? AND revoked_at IS NULL) < 10
        AND EXISTS (SELECT 1 FROM web_shares WHERE id = ? AND published_version = ? AND policy = ? AND status IN ('invited', 'active'))`,
        id, row.id, who.sub, name, hash, row.policy, row.published_version, now(), row.id, row.id, row.published_version, row.policy);
      if (!result.changes) return fail(c, 409, 'Access changed or the connection limit was reached. Refresh or revoke an old connection.');
      const feed = await db.first('SELECT * FROM web_share_feeds WHERE id = ?', id);
      const url = new URL(baseURL(id)); url.searchParams.set('signature', await urlSignature(feed));
      return c.json({ ...summary(feed, who), ...issuedURLs(url), token }, 201);
    });
    app.delete(`${prefix}/:feed`, ...(ownerMode ? [owner] : [signedIn, shared]), async c => {
      if (!await body(c)) return fail(c, 403);
      const row = ownerMode ? await ownerRow(c) : c.get('share').row;
      if (!row) return fail(c);
      const args = [c.req.param('feed'), row.id, ...(ownerMode ? [] : [c.get('web').sub])];
      const scope = `id = ? AND share_id = ?${ownerMode ? '' : ' AND creator_sub = ?'}`;
      const result = await db.run(`DELETE FROM web_share_feeds WHERE ${scope} AND revoked_at IS NOT NULL`, ...args);
      if (result.changes) return c.json({deleted: true});
      const active = await db.first(`SELECT id FROM web_share_feeds WHERE ${scope} AND revoked_at IS NULL`, ...args);
      return active ? fail(c, 409, 'Revoke this connection before deleting it.') : fail(c);
    });
    app.post(`${prefix}/:feed/revoke`, ...guards, async c => {
      if (!await body(c)) return fail(c, 403);
      const result = await db.run(`UPDATE web_share_feeds SET revoked_at = ? WHERE id = ? AND share_id = ?${ownerMode ? '' : ' AND creator_sub = ?'}`,
        now(), c.req.param('feed'), c.get('feedShare').id, ...(ownerMode ? [] : [c.get('web').sub]));
      return result.changes ? c.json({ revoked: true }) : fail(c);
    });
  }

  app.get('/app/api/feeds', owner, async c => {
    const who = c.get('web');
    const feeds = await db.all('SELECT * FROM web_personal_feed_state WHERE owner_id = ? ORDER BY created_at, id', who.account);
    return c.json({ feeds: feeds.map(f => ({ ...summary(f, who), policy: parse(f.policy) })) });
  });
  app.post('/app/api/feeds', owner, async c => {
    const input = await body(c), who = c.get('web');
    if (!input) return fail(c, 403);
    const name = typeof input.name === 'string' ? input.name.trim() : '';
    if (!name || name.length > 100 || /[\u0000-\u001f]/.test(name)) return fail(c, 400, 'Choose a name for this connection.');
    let policy;
    try { policy = await checkedPolicy(c, { ...input.policy, allowFeeds: true }); }
    catch (error) { return fail(c, 400, error.message); }
    const id = `p_${newId(deps.random)}`, token = newSessionToken(deps.random), hash = await sha256Hex(token);
    const result = await db.run(`INSERT INTO web_personal_feeds (id, owner_id, creator_sub, name, token_hash, policy, created_at)
      SELECT ?, ?, ?, ?, ?, ?, ? WHERE (SELECT COUNT(*) FROM web_personal_feed_state WHERE owner_id = ? AND revoked_at IS NULL) < 10
      AND EXISTS (SELECT 1 FROM google_links WHERE account_id = ? AND sub = ? AND status <> 'unlinked')`,
      id, who.account, who.sub, name, hash, JSON.stringify(policy), now(), who.account, who.account, who.sub);
    if (!result.changes) return fail(c, 409, 'Revoke an old connection before creating another.');
    const feed = await db.first('SELECT * FROM web_personal_feeds WHERE id = ?', id);
    const url = new URL(baseURL(id)); url.searchParams.set('signature', await urlSignature(feed));
    return c.json({ ...summary(feed, who), ...issuedURLs(url), token }, 201);
  });
  app.delete('/app/api/feeds/:feed', owner, async c => {
    if (!await body(c)) return fail(c, 403);
    const args = [c.req.param('feed'), c.get('web').account];
    const result = await db.run('DELETE FROM web_personal_feeds WHERE id IN (SELECT id FROM web_personal_feed_state WHERE id=? AND owner_id=? AND revoked_at IS NOT NULL)', ...args);
    if (result.changes) return c.json({deleted: true});
    const active = await db.first('SELECT id FROM web_personal_feed_state WHERE id = ? AND owner_id = ? AND revoked_at IS NULL', ...args);
    return active ? fail(c, 409, 'Revoke this connection before deleting it.') : fail(c);
  });
  app.post('/app/api/feeds/:feed/revoke', owner, async c => {
    if (!await body(c)) return fail(c, 403);
    const result = await db.run('UPDATE web_personal_feeds SET revoked_at = ? WHERE id = ? AND owner_id = ?',
      now(), c.req.param('feed'), c.get('web').account);
    return result.changes ? c.json({ revoked: true }) : fail(c);
  });

  async function grant(id) {
    if (!/^(?:p_)?[A-Za-z0-9_-]{22}$/.test(id ?? '')) return null;
    const personal = id.length === 24;
    const table = personal ? 'web_personal_feeds' : 'web_share_feeds';
    const feed = await db.first(`SELECT * FROM ${personal ? 'web_personal_feed_state' : table} WHERE id = ? AND revoked_at IS NULL`, id);
    if (!feed) return null;
    if (personal) {
      if (!await db.first("SELECT 1 FROM google_links WHERE account_id = ? AND sub = ? AND status <> 'unlinked'", feed.owner_id, feed.creator_sub)) return null;
      let policy;
      try { policy = normalizePolicy(parse(feed.policy)); } catch { return null; }
      if (!policy.allowFeeds || policyExpired(policy, now())) return null;
      return { feed, policy, personal: true, preview: false, table,
        row: { id: feed.id, owner_id: feed.owner_id, published_version: null } };
    }
    const row = await db.first('SELECT * FROM web_shares WHERE id = ?', feed.share_id);
    if (!published(row)) return null;
    let policy;
    try { policy = feedPolicy(normalizePolicy(parse(feed.policy)), normalizePolicy(parse(row.policy))); }
    catch { return null; }
    if (!policy || policyExpired(policy, now())) return null;
    return { feed, row, policy, preview: false, table };
  }
  async function authenticate(c, next) {
    const value = await grant(c.req.param('feed'));
    if (!value) return fail(c);
    const authorization = c.req.header('Authorization'), signature = c.req.query('signature');
    let valid = false;
    if (authorization) {
      const token = /^Bearer ([A-Za-z0-9_-]{43})$/.exec(authorization)?.[1];
      valid = Boolean(token && constantTimeEqual(await sha256Hex(token), value.feed.token_hash));
    } else if (signature) valid = await signedBy('share feed url', urlText(value.feed), signature);
    if (!valid) { c.header('WWW-Authenticate', 'Bearer realm="Banana share feed"'); return fail(c, 401); }
    if (!await deps.limit('share', value.personal ? `personal:${value.row.owner_id}` : value.row.id)) { c.header('Retry-After', '60'); return fail(c, 429, 'rate'); }
    c.set('feed', value.feed); c.set('share', value);
    if (!authorization) c.set('feedSignature', signature);
    await db.run(`UPDATE ${value.table} SET last_used_at = ? WHERE id = ? AND revoked_at IS NULL`, now(), value.feed.id);
    return next();
  }
  const privateResponse = async (c, next) => {
    c.header('Cache-Control', 'private, no-store'); c.header('Referrer-Policy', 'no-referrer');
    c.header('X-Robots-Tag', 'noindex, nofollow'); c.header('X-Content-Type-Options', 'nosniff');
    await next();
  };
  app.use('/app/feeds/*', privateResponse);
  function endpoint(c, suffix = '', query = {}) {
    const preview = c.get('feed').preview, session = c.get('feed').session;
    const url = new URL(session || preview ? `${webOrigin}/app/api/shared/${c.get('share').row.id}/${session ? 'export-data' : 'feed-preview'}` : baseURL(c.get('feed').id) + suffix);
    if (preview) url.searchParams.set('preview', c.req.query('preview'));
    const signature = c.get('feedSignature'); if (signature) url.searchParams.set('signature', signature);
    for (const [key, value] of Object.entries(query)) if (value != null) url.searchParams.set(key, value);
    return url.href;
  }
  app.get('/app/api/shared/:id/feed-preview', owner, shared, async c => {
    const value = c.get('share');
    if (!value.preview || !value.policy.allowFeeds) return fail(c, 403);
    c.set('feed', { id: `preview:${value.row.id}`, preview: true,
      issued_version: value.publishedPreview ? value.row.published_version : value.row.draft_version });
    const state = await spaceFor(value.row.owner_id).webStatus([...allowedTypes(value.policy)]);
    const types = [...allowedTypes(value.policy)].filter(type => CATALOG.get(type)?.tier !== 'T2' || state.consents.health);
    c.header('X-Banana-Feed-Preview', 'true');
    return unifiedResponse(c, [...types, ...(value.policy.calendars.length ? ['calendar'] : [])], state);
  });
  app.get('/app/api/shared/:id/export-data', signedIn, shared, async c => {
    const value = c.get('share');
    if (!value.policy.allowFeeds) return fail(c, 403);
    c.set('feed', {id: `session:${value.row.id}`, session: true, preview: value.preview,
      issued_version: value.preview && !value.publishedPreview ? value.row.draft_version : value.row.published_version});
    const state = await spaceFor(value.row.owner_id).webStatus([...allowedTypes(value.policy)]);
    const types = [...allowedTypes(value.policy)].filter(type => CATALOG.get(type)?.tier !== 'T2' || state.consents.health);
    return unifiedResponse(c, [...types, ...(value.policy.calendars.length ? ['calendar'] : [])], state);
  });
  app.get('/app/feeds/:feed', authenticate, async c => {
    const { row, policy } = c.get('share');
    const state = await spaceFor(row.owner_id).webStatus([...allowedTypes(policy)]);
    const types = [...allowedTypes(policy)].filter(t => CATALOG.get(t)?.tier !== 'T2' || state.consents.health);
    const params = new URL(c.req.url).searchParams;
    if (params.has('view') && (params.get('view') !== 'manifest' || [...params.keys()].some(k => !['view', 'signature'].includes(k)))) return fail(c, 400, 'bad_feed_query');
    if (!params.has('view') && [...params.keys()].some(k => k !== 'signature'))
      return unifiedResponse(c, [...types, ...(policy.calendars.length ? ['calendar'] : [])], state);
    return c.json({ schema: 'banana.share-feed.v1', access: accessSummary(policy), dataURL: endpoint(c, '', { types: 'all', format: 'json' }), scope: c.get('share').personal ? 'personal' : 'share', generatedAt: new Date(now()).toISOString(), expiresOn: policy.expiresOn ?? null,
      contentVersion: await contentVersion(state, types), shareVersion: row.published_version, grantVersion: c.get('feed').issued_version,
      analysis: await analysis(c, types), types: types.map(type => ({ type, json: endpoint(c, '/records.json', { type }), csv: endpoint(c, '/records.csv', { type }) })),
      calendar: policy.calendars.length ? { json: endpoint(c, '/calendar.json'), csv: endpoint(c, '/calendar.csv'), requires: ['from', 'to'] } : null });
  });

  async function asset(c, type, id, field) {
    const policy = c.get('share').policy;
    if (c.get('feed').preview || c.get('feed').session) {
      const url = new URL(`${webOrigin}/app/api/shared/${c.get('share').row.id}/blob`);
      for (const [k, v] of Object.entries({ preview: c.req.query('preview'), type, id, field })) if(v != null) url.searchParams.set(k, v);
      return { type, id, field, url: url.href, expiresAt: null };
    }
    const expires = Math.min(now() + HOUR, policy.expiresOn ? Date.parse(policy.expiresOn) + 24 * HOUR : Infinity), feed = c.get('feed');
    const sig = await sign('share feed blob', blobText(feed.id, type, id, field, expires));
    const url = new URL(baseURL(feed.id) + '/blob');
    for (const [k, v] of Object.entries({ type, id, field, expires, sig })) url.searchParams.set(k, v);
    return { type, id, field, url: url.href, expiresAt: new Date(expires).toISOString() };
  }
  async function exportRecord(c, type, record) {
    const fields = { ...record.fields }, assets = [];
    const blobEntries = Object.entries(fields).filter(([, value]) => value?.$blob);
    if (blobEntries.length) {
      const resolved = await Promise.all(blobEntries.map(async ([field, value]) => {
        if (type === 'health.snapshot') {
          const projected = await readHealthSnapshotBlob(c, value.$blob);
          if (!projected) throw new Error('blob_unavailable');
          fields[field] = projected;
          return null;
        }
        const link = await asset(c, type, record.id, field);
        fields[field] = { url: link.url, expiresAt: link.expiresAt, bytes: value.size ?? null, extension: value.ext ?? null };
        return link;
      }));
      for (const link of resolved) if (link) assets.push(link);
    }
    const data = fields.v && typeof fields.v === 'object' && !Array.isArray(fields.v) ? fields.v : fields;
    if (type === 'food.meal' && Array.isArray(data.photoIDs)) {
      const photoIDs = data.photoIDs.filter(id => typeof id === 'string' && id.length <= 200);
      if (photoIDs.length) assets.push(...await Promise.all(photoIDs.map(id => asset(c, 'food.mealPhoto', id, 'v'))));
    }
    return { id: record.id, data, assets };
  }
  async function exportBatch(c, type, selected, { bytes = 0, wrap = record => record } = {}) {
    if (!selected.length) return { ok: true, records: [], bytes };
    const slots = new Array(selected.length), records = [];
    let nextToStart = 0, nextToEmit = 0, stopped = false, failure = null;
    const drain = () => {
      while (!failure && nextToEmit < selected.length && slots[nextToEmit] != null) {
        const slot = slots[nextToEmit];
        slots[nextToEmit] = null;
        if (slot.error) { failure = { status: 503, error: 'data_unavailable' }; stopped = true; return; }
        bytes += slot.size;
        if (bytes > MAX_RESPONSE_BYTES) { failure = { status: 413, error: 'Use a smaller page size.' }; stopped = true; return; }
        records.push(slot.record);
        nextToEmit++;
      }
    };
    const worker = async () => {
      while (!stopped) {
        const index = nextToStart++;
        if (index >= selected.length) return;
        try {
          const record = wrap(await exportRecord(c, type, selected[index]));
          slots[index] = { record, size: encoder.encode(JSON.stringify(record)).byteLength };
        } catch (error) {
          slots[index] = { error };
          stopped = true;
        }
        drain();
      }
    };
    await Promise.all(Array.from({ length: Math.min(EXPORT_CONCURRENCY, selected.length) }, worker));
    drain();
    if (failure) return { ok: false, ...failure };
    return { ok: true, records, bytes };
  }
  async function unifiedResponse(c, available, initialState) {
    let query;
    try { query = feedQuery(c.req.url, available, now(), { preview: c.get('feed').preview }); }
    catch (error) { return fail(c, error.status ?? 400, error.message); }
    const { types, format, limit, from, to } = query;
    const { row, policy, personal } = c.get('share'), feed = c.get('feed');
    const observed = available.filter(t => t !== 'calendar');
    const beforeVersion = await contentVersion(initialState ?? await spaceFor(row.owner_id).webStatus([...allowedTypes(policy)]), observed);
    const context = JSON.stringify({ types, format, limit, from, to, policy: await sha256Hex(JSON.stringify(policy)) });
    let index = 0, after = '', offset = 0, calendarVersion = null;
    if (query.cursor) {
      const value = await signer.unseal('share-feed-page', query.cursor, now());
      if (!value || value.feed !== feed.id || value.context !== context) return fail(c, 409, 'Feed selection or access changed. Start again from the original feed URL.');
      if (!Number.isInteger(value.index) || value.index < 0 || value.index >= types.length
        || typeof value.after !== 'string' || value.after.length > 200 || !Number.isSafeInteger(value.offset) || value.offset < 0) return fail(c, 400, 'bad_cursor');
      ({ index, after, offset, calendarVersion } = value);
    }
    const records = []; let bytes = 0, continuation = false;
    let calendarIssues = [];
    while (index < types.length && records.length < limit) {
      const type = types[index], remaining = limit - records.length;
      if (type === 'calendar') {
        const response = await calendarResponse(c, { from, to }); if (!response.ok) return response;
        const text = await response.text();
        if (encoder.encode(text).byteLength > MAX_RESPONSE_BYTES) return fail(c, 413, 'Use a shorter calendar window.');
        const page = JSON.parse(text);
        calendarIssues = page.unavailable ?? [];
        const version = await sha256Hex(text);
        if (calendarVersion && calendarVersion !== version) return fail(c, 409, 'Calendar changed. Start again from the original feed URL.');
        const selected = page.events.slice(offset, offset + remaining);
        for (const event of selected) records.push({ type, id: event.id, data: event, assets: [] });
        offset += selected.length;
        if (offset < page.events.length) { calendarVersion = version; continuation = true; break; }
        offset = 0; calendarVersion = null; index++; after = '';
      } else {
        const loaded = await readSharedRecords(c, { type, after }); if (loaded.response) return loaded.response;
        const page = loaded.page, selected = page.records.slice(0, remaining);
        const batch = await exportBatch(c, type, selected, { bytes, wrap: record => ({ type, ...record }) });
        if (!batch.ok) return fail(c, batch.status, batch.error);
        bytes = batch.bytes;
        records.push(...batch.records);
        if (page.records.length > remaining) { after = selected.at(-1).id; continuation = true; break; }
        if (page.next != null) { after = page.next; continuation = true; break; }
        index++; after = '';
      }
    }
    let next = null;
    if (continuation || index < types.length) {
      const cursor = await signer.seal('share-feed-page', { feed: feed.id, context, index, after, offset, calendarVersion }, now() + HOUR);
      next = endpoint(c, '', { types: types.join(','), format, limit, ...(types.includes('calendar') ? { from, to } : {}), cursor });
    }
    const state = await spaceFor(row.owner_id).webStatus([...allowedTypes(policy)]);
    const afterVersion = await contentVersion(state, observed);
    if (afterVersion !== beforeVersion) return fail(c, 409, 'Data changed while reading this page. Start again.');
    const result = { schema: 'banana.feed.v2', ...(feed.preview ? { preview: true } : {}), scope: personal ? 'personal' : 'share', access: accessSummary(policy),
      generatedAt: new Date(now()).toISOString(), expiresOn: policy.expiresOn ?? null,
      contentVersion: afterVersion, analysis: await analysis(c, types), types,
      ...(types.includes('calendar') ? { calendarWindow: { from, to } } : {}), records, next, ...(calendarIssues.length ? { calendarIssues } : {}) };
    const text = JSON.stringify(result);
    if (encoder.encode(text).byteLength > MAX_RESPONSE_BYTES) return fail(c, 413, 'Use a smaller page size.');
    if (next) c.header('Link', `<${next}>; rel="next"`);
    if (calendarIssues.length) c.header('Banana-Calendar-Unavailable', String(calendarIssues.length));
    if (format === 'json') return c.json(result);
    try { return c.body(feedCSV(records, { typed: true }), 200, { 'Content-Type': 'text/csv; charset=utf-8', 'Content-Disposition': 'attachment; filename="banana-feed.csv"' }); }
    catch { return fail(c, 413, 'Use JSON for this record structure.'); }
  }

  for (const format of ['json', 'csv']) {
    app.get(`/app/feeds/:feed/records.${format}`, authenticate, async c => {
      const rawLimit = c.req.query('limit') ?? '25', limit = Number(rawLimit);
      if (!/^\d+$/.test(rawLimit) || limit < 1 || limit > 100) return fail(c, 400, 'bad_limit');
      const loaded = await readSharedRecords(c);
      if (loaded.response) return loaded.response;
      const page = loaded.page, type = c.req.query('type');
      const selected = page.records.slice(0, limit);
      const next = page.records.length > limit ? selected.at(-1).id : page.next;
      const batch = await exportBatch(c, type, selected);
      if (!batch.ok) return fail(c, batch.status, batch.error);
      const records = batch.records;
      const result = { schema: 'banana.share-feed.v1', type, generatedAt: new Date(now()).toISOString(), records,
        next: next == null ? null : endpoint(c, `/records.${format}`, { type, limit, after: next }) };
      const text = JSON.stringify(result);
      if (encoder.encode(text).byteLength > MAX_RESPONSE_BYTES) return fail(c, 413, 'Use a smaller page size.');
      if (format === 'json') return c.json(result);
      if (result.next) c.header('Link', `<${result.next}>; rel="next"`);
      try { return c.body(feedCSV(records), 200, { 'Content-Type': 'text/csv; charset=utf-8', 'Content-Disposition': 'attachment; filename="banana-feed.csv"' }); }
      catch { return fail(c, 413, 'Use JSON for this record structure.'); }
    });
    app.get(`/app/feeds/:feed/calendar.${format}`, authenticate, async c => {
      const response = await calendarResponse(c); if (!response.ok || format === 'json') return response;
      const result = await response.json();
      if (result.unavailable?.length) c.header('Banana-Calendar-Unavailable', String(result.unavailable.length));
      try { return c.body(feedCSV(result.events.map(e => ({ id: e.id, data: e, assets: [] }))), 200, { 'Content-Type': 'text/csv; charset=utf-8' }); }
      catch { return fail(c, 413, 'Use JSON for this record structure.'); }
    });
  }
  app.get('/app/feeds/:feed/blob', async c => {
    const value = await grant(c.req.param('feed'));
    if (!value) return fail(c);
    const type = c.req.query('type'), id = c.req.query('id'), field = c.req.query('field');
    const expires = Number(c.req.query('expires')), sig = c.req.query('sig');
    if (!Number.isSafeInteger(expires) || expires <= now() || expires > now() + HOUR
      || !allowedTypes(value.policy).has(type) || !id || id.length > 200 || !field || field.length > 200) return fail(c);
    if (!await signedBy('share feed blob', blobText(value.feed.id, type, id, field, expires), sig)) return fail(c, 401);
    if (!await deps.limit('share', value.personal ? `personal:${value.row.owner_id}` : value.row.id)) { c.header('Retry-After', '60'); return fail(c, 429, 'rate'); }
    c.set('share', value);
    return blobResponse(c);
  });
}
