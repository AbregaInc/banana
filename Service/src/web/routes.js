import { readText, TOO_LARGE } from "../body.js";
import { readCalendarWindow, validCalendarWindow } from '../calendar-window.js';
import { WEB_TYPES as TYPES, WEB_STATUS_TYPES } from "../web-types.js";
import { getCookie, setCookie, deleteCookie } from "hono/cookie";
import { CATALOG } from "../catalog.js";
import { base64url, createVault, newSecret, newSessionToken, sha256Hex } from "../crypto.js";
import { WEB_HANDOFF_LIFE, WEB_SESSION_LIFE } from "../sessions.js";
import { GoogleRefused } from "../google.js";
import { canRead } from "../booking/busy.js";
import { personalSpace } from "../sync-routes.js";
import { contentVersion } from "./status.js";
import { page } from "./page.js";
import { calendarSettings, includesCalendar } from "./calendar.js";
import { guestAccount } from "../booking/guests.js";
import { sharingRoutes } from "./sharing.js";
import { parseRecordWindow } from "../space.js";

const SESSION = "__Host-banana-web";
const NONCE = "__Host-banana-web-login";
const options = { httpOnly: true, secure: true, sameSite: "Lax", path: "/" };


export function webRoutes(app, deps, { signer, onCalendarSettingsChanged = () => {} }) {
  const origin = deps.config.publicUrl;
  const webOrigin = deps.config.webUrl || origin;
  const callback = `${origin}/v1/google/callback`;
  const home = deps.config.webUrl ? `${webOrigin}/` : `${origin}/app/`;
  const vault = createVault(deps.config.tokenKey, deps.random);
  const shareID = v => typeof v === 'string' && /^[A-Za-z0-9_-]{22}$/.test(v) ? v : null;
  const destination = id => id ? `${webOrigin}/share/${id}` : home;
  const fail = (c, reason, share) => c.redirect(`${destination(shareID(share))}?error=${reason}`, 303);
  const noCache = async (c, next) => {
    c.header("Cache-Control", "no-store");
    c.header("Referrer-Policy", "no-referrer");
    c.header("X-Content-Type-Options", "nosniff");
    c.header("X-Frame-Options", "DENY");
    c.header("Content-Security-Policy", "default-src 'none'; script-src 'self'; worker-src 'self'; style-src 'self'; font-src 'self'; img-src 'self' https:; media-src 'self'; connect-src 'self'; base-uri 'none'; frame-ancestors 'none'; form-action 'self'");
    await next();
  };
  app.use("/app", noCache);
  app.use("/", noCache);
  app.use("/app/*", noCache);
  app.use("/share/*", noCache);
  app.use("/v1/google/callback", noCache);

  async function session(c) {
    const token = getCookie(c, SESSION);
    if (!token || !/^[A-Za-z0-9_-]{43}$/.test(token)) return null;
    const hash = await sha256Hex(token);
    const row = await deps.db.first(
      "SELECT s.account_id, s.created_at, s.profile, coalesce(s.google_sub,l.sub) google_sub, a.kind FROM sessions s LEFT JOIN legacy_web_subjects l USING(token_hash) JOIN accounts a ON a.id = s.account_id WHERE s.token_hash = ? AND s.kind = 'web'", hash);
    if (!row || Number(row.created_at) < deps.now() - WEB_SESSION_LIFE) return null;
    let identity = {};
    try { identity = JSON.parse(row.profile ?? '{}'); } catch {  }
    if (!row.google_sub || row.google_sub !== identity.sub) return null;
    if (row.kind === 'guest') {
      if (typeof identity.sub !== 'string' || typeof identity.email !== 'string') return null;
      const guest = await deps.db.first('SELECT email, name FROM guests WHERE account_id = ? AND verified_at IS NOT NULL', row.account_id);
      if (!guest || guest.email !== identity.email) return null;
      deps.defer(deps.db.run('UPDATE guests SET last_seen_at = ? WHERE account_id = ?', deps.now(), row.account_id));
      return { account: row.account_id, hash, kind: 'guest', sub: identity.sub, authEmail: identity.email, ...guest };
    }
    const who = await deps.db.first(`SELECT g.email, g.name, g.sub FROM google_links g JOIN accounts a ON a.id = g.account_id
      WHERE g.account_id = ? AND g.sub = ? AND a.kind = 'person' AND g.status <> 'unlinked'`, row.account_id, row.google_sub);
    if (!who) return null;
    return { account: row.account_id, hash, kind: 'person', ...who, authEmail: who.email };
  }
  const heldSession = async (c) => {
    const token = getCookie(c, SESSION);
    return token && /^[A-Za-z0-9_-]{43}$/.test(token) ? sha256Hex(token) : null;
  };
  const webSignedIn = async (c, next) => {
    const who = await session(c);
    if (!who) return c.json({ error: "signed_out" }, 401);
    c.set("web", who);
    return next();
  };
  const signedIn = async (c, next) => webSignedIn(c, async () => {
    if (c.get('web').kind !== 'person') return c.json({ error: 'owner_required' }, 403);
    return next();
  });
  const ownSpace = (c) => deps.spaces.get(personalSpace(c.get("web").account));

  app.get("/", (c) => deps.config.webUrl && new URL(c.req.url).origin === webOrigin ? c.html(page({ homePath: "/" })) : c.notFound());
  app.get("/app", (c) => c.redirect(home, 302));
  app.get("/app/", (c) => deps.config.webUrl ? c.redirect(home, 302) : c.html(page()));
  app.get('/share/:id', c => shareID(c.req.param('id')) ? c.html(page({ homePath: deps.config.webUrl ? '/' : '/app/' })) : c.notFound());
  app.get("/app/auth/google", async (c) => {
    let browser, share = shareID(c.req.query('share'));
    if (!deps.config.googleClientId || !origin) return fail(c, "unavailable", share);
    if (deps.config.webUrl) {
      if (new URL(c.req.url).origin === webOrigin) {
        browser = newSecret(deps.random);
        setCookie(c, NONCE, browser, { ...options, maxAge: 600 });
        const flow = await signer.seal("web-start", { n: browser, ...(share ? { share } : {}) }, deps.now() + 600_000);
        return c.redirect(`${origin}/app/auth/google?flow=${encodeURIComponent(flow)}`, 302);
      }
      const flow = await signer.unseal("web-start", c.req.query("flow"), deps.now());
      if (!flow?.n) return c.redirect(`${webOrigin}/app/auth/google${share ? `?share=${share}` : ''}`, 302);
      browser = flow.n;
      share = shareID(flow.share);
    }
    const nonce = newSecret(deps.random), verifier = newSecret(deps.random);
    setCookie(c, NONCE, `${nonce}.${verifier}`, { ...options, maxAge: 600 });
    const state = await signer.seal("web-login", { n: nonce, p: 1, ...(browser ? { browser } : {}), ...(share ? { share } : {}) }, deps.now() + 600_000);
    const challenge = base64url(new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(verifier))));
    const params = new URLSearchParams({ client_id: deps.config.googleClientId, redirect_uri: callback,
      response_type: "code", scope: "openid email profile", state, prompt: "select_account",
      code_challenge: challenge, code_challenge_method: "S256" });
    return c.redirect(`https://accounts.google.com/o/oauth2/v2/auth?${params}`, 302);
  });
  app.get("/v1/google/callback", async (c) => {
    const [nonce, verifier] = (getCookie(c, NONCE) ?? "").split(".");
    deleteCookie(c, NONCE, options);
    const state = await signer.unseal("web-login", c.req.query("state"), deps.now());
    if (!nonce || !state || state.n !== nonce || (state.p && !verifier)) return fail(c, "expired", state?.share);
    if (c.req.query("error")) return fail(c, "cancelled", state.share);
    const code = c.req.query("code");
    if (!code || code.length > 4096) return fail(c, "expired", state.share);
    let who;
    try { who = await deps.google.exchangeCode(code, { redirectUri: callback, ...(state.p ? { codeVerifier: verifier } : {}) }); }
    catch (e) { return fail(c, e instanceof GoogleRefused ? "refused" : "unavailable", state.share); }
    const link = await deps.db.first(`SELECT g.account_id FROM google_links g JOIN accounts a ON a.id = g.account_id
      WHERE g.sub = ? AND g.status <> 'unlinked' AND a.kind = 'person'`, who.sub);
    let accountID = link?.account_id;
    if (!accountID) {
      const invitation = await deps.db.first(`SELECT id FROM web_shares WHERE status IN ('invited', 'active') AND policy IS NOT NULL
        AND (guest_sub = ? OR (guest_sub IS NULL AND email = ?)) LIMIT 1`, who.sub, who.email);
      if (!invitation) return fail(c, "no_account", state.share);
      accountID = await guestAccount(deps, who.email, { name: who.name, verified: true });
    }
    const identity = { sub: who.sub, email: who.email, name: who.name ?? null };
    if (deps.config.webUrl) {
      const handoff = newSessionToken(deps.random);
      const issued = await deps.db.batch([
        { sql: "DELETE FROM sessions WHERE kind = 'web-handoff' AND created_at <= ?", params: [deps.now() - WEB_HANDOFF_LIFE] },
        { sql: "INSERT INTO sessions (token_hash, account_id, kind, created_at, last_used_at, profile, google_sub) SELECT ?, ?, 'web-handoff', ?, ?, ?, ? WHERE EXISTS (SELECT 1 FROM accounts a WHERE a.id=? AND (a.kind='guest' OR EXISTS (SELECT 1 FROM google_links g WHERE g.account_id=a.id AND g.sub=? AND g.status<>'unlinked')))",
          params: [await sha256Hex(handoff), accountID, deps.now(), deps.now(), JSON.stringify({ n: state.browser, identity, share: shareID(state.share) }), who.sub,accountID,who.sub] },
      ]);
      if (!issued[1].changes) return fail(c, "expired", state.share);
      return c.redirect(`${webOrigin}/app/auth/complete?code=${handoff}`, 303);
    }
    const previous = await heldSession(c);
    const token = newSessionToken(deps.random);
    const hash = await sha256Hex(token);
    const statements = [{ sql: "INSERT INTO sessions (token_hash, account_id, kind, created_at, last_used_at, profile, google_sub) SELECT ?, ?, 'web', ?, ?, ?, ? WHERE EXISTS (SELECT 1 FROM accounts a WHERE a.id=? AND (a.kind='guest' OR EXISTS (SELECT 1 FROM google_links g WHERE g.account_id=a.id AND g.sub=? AND g.status<>'unlinked')))",
      params: [hash, accountID, deps.now(), deps.now(), JSON.stringify(identity), who.sub,accountID,who.sub] }];
    if (previous) statements.push({ sql: "DELETE FROM sessions WHERE token_hash = ? AND kind = 'web'", params: [previous] });
    const issued = await deps.db.batch(statements);
    if (!issued[0].changes) return fail(c, "expired", state.share);
    setCookie(c, SESSION, token, { ...options, maxAge: WEB_SESSION_LIFE / 1000 });
    return c.redirect(destination(shareID(state.share)), 303);
  });
  app.get("/app/auth/complete", async (c) => {
    if (!deps.config.webUrl || new URL(c.req.url).origin !== webOrigin) return c.notFound();
    const code = c.req.query("code");
    const browser = getCookie(c, NONCE);
    if (!code || !/^[A-Za-z0-9_-]{43}$/.test(code) || !browser) return fail(c, "expired");
    const ticket = await deps.db.first("SELECT s.profile,coalesce(s.google_sub,l.sub) sub FROM sessions s LEFT JOIN legacy_web_subjects l USING(token_hash) WHERE s.token_hash = ? AND s.kind = 'web-handoff' AND created_at > ?",
      await sha256Hex(code), deps.now() - WEB_HANDOFF_LIFE);
    let profile;
    try { profile = JSON.parse(ticket?.profile ?? '{}'); } catch { return fail(c, 'expired'); }
    if (profile.n !== browser || !ticket.sub || ticket.sub !== profile.identity?.sub) return fail(c, 'expired', profile?.share);
    const row = await deps.db.first("DELETE FROM sessions WHERE token_hash = ? AND kind = 'web-handoff' AND created_at > ? AND profile = ? RETURNING account_id",
      await sha256Hex(code), deps.now() - WEB_HANDOFF_LIFE, ticket.profile);
    if (!row) return fail(c, "expired", profile?.share);
    deleteCookie(c, NONCE, options);
    const previous = await heldSession(c);
    const token = newSessionToken(deps.random);
    const statements = [{ sql: `INSERT INTO sessions (token_hash, account_id, kind, created_at, last_used_at, profile, google_sub)
      SELECT ?, a.id, 'web', ?, ?, ?, ? FROM accounts a WHERE a.id = ? AND
        (a.kind = 'guest' OR EXISTS (SELECT 1 FROM google_links g WHERE g.account_id = a.id AND g.sub = ? AND g.status <> 'unlinked'))`,
      params: [await sha256Hex(token), deps.now(), deps.now(), JSON.stringify(profile.identity ?? {}), ticket.sub, row.account_id, ticket.sub] }];
    if (previous) statements.push({sql: "DELETE FROM sessions WHERE token_hash = ? AND kind = 'web'", params: [previous]});
    const issued = await deps.db.batch(statements);
    if (!issued[0].changes) return fail(c, "expired", profile?.share);
    setCookie(c, SESSION, token, { ...options, maxAge: WEB_SESSION_LIFE / 1000 });
    return c.redirect(destination(shareID(profile.share)), 303);
  });
  app.post("/app/auth/logout", webSignedIn, async (c) => {
    if (c.req.header("origin") !== webOrigin) return c.json({ error: "origin" }, 403);
    await deps.db.run("DELETE FROM sessions WHERE token_hash = ? AND kind = 'web'", c.get("web").hash);
    deleteCookie(c, SESSION, options);
    c.header("Clear-Site-Data", '"cache", "storage"');
    return c.body(null, 204);
  });
  const statusTypes=[...WEB_STATUS_TYPES];
  async function updateStatus(c,provided){
    const status=provided??await ownSpace(c).webStatus(statusTypes);
    const types=statusTypes.filter(type=>CATALOG.get(type)?.tier!=="T2"||status.consents.health);
    return {consents:status.consents,contentVersion:await contentVersion(status,types)};
  }
  app.get("/app/api/status",signedIn,async c=>c.json(await updateStatus(c)));
  app.get("/app/api/account", signedIn, async (c) => {
    const who = c.get("web");
    const stub = ownSpace(c);
    const [statusState, counts, latest, smart, preferences, phone] = await Promise.all([stub.webStatus(statusTypes), stub.counts(), deps.db.first(
      "SELECT MAX(last_sync_at) AS at FROM devices WHERE account_id = ?", who.account),
      stub.read("core.smartSettings", "smart-settings"), stub.read("core.appSettings", "appSettings"),
      deps.db.first("SELECT bundle FROM devices WHERE account_id = ? AND platform = 'iphone' ORDER BY last_sync_at DESC, updated_at DESC, id LIMIT 1", who.account)]);
    const consents=statusState.consents,status=await updateStatus(c,statusState);
    let usage;
    if (c.req.query("usage") === "1") {
      if (!(await deps.limit("reconcile", `usage:${who.account}`))) return c.json({ error: "rate" }, 429);
      usage = await stub.usage();
    }
    return c.json({ email: who.email, name: who.name, consents, contentVersion:status.contentVersion, ...(usage ? { usage } : {}),
      counts: Object.fromEntries(Object.entries(counts).filter(([type]) => TYPES.has(type) && (CATALOG.get(type)?.tier !== "T2" || consents.health))),
      calendarSettingsUpdatedAt: smart?.v?.updatedAt ?? null,
      weekStartWeekday: calendarSettings(smart).weekStartWeekday,
      preferences: { distanceUnit: preferences?.distanceUnit ?? null, ownBundleID: phone?.bundle ?? null },
      lastSync: latest?.at ?? null, now: deps.now() });
  });
  app.get("/app/api/records", signedIn, async (c) => {
    const type = c.req.query("type"), after = c.req.query("after") ?? "";
    const limit = Number(c.req.query("limit") ?? 100), ordered = c.req.query("order") === "display";
    if (!TYPES.has(type) || after.length > 200 || !Number.isInteger(limit) || limit < 1 || limit > 100)
      return c.json({ error: "bad_request" }, 400);
    const parsed = parseRecordWindow(type, {
      from: c.req.query("from"),
      to: c.req.query("to"),
      fromDay: c.req.query("fromDay"),
      toDay: c.req.query("toDay"),
    });
    if (parsed.error) return c.json({ error: "bad_request" }, 400);
    return c.json(await ownSpace(c).browse(type, after, limit, ordered, parsed.window));
  });
  async function calendarChoices(c) {
    const links = await deps.db.all("SELECT sub, email, refresh_token, scopes, status FROM google_links WHERE account_id = ? AND status <> 'unlinked' ORDER BY created_at, sub", c.get("web").account);
    const record = await ownSpace(c).read("core.smartSettings", "smart-settings");
    const accounts = await Promise.all(links.map(async link => {
      const account = { sub: link.sub, email: link.email, calendars: [] };
      if (!link.refresh_token || link.status !== "ok" || !canRead(link.scopes)) return { ...account, error: "reconnect" };
      try {
        const { accessToken } = await deps.google.refresh(await vault.open(link.sub, link.refresh_token));
        account.calendars = (await deps.google.calendarList(accessToken)).filter(cal => !cal.deleted && !cal.hidden)
          .map(cal => ({ id: cal.id, title: cal.summaryOverride || cal.summary || "Calendar",
            included: includesCalendar(cal, link.email, record), notifications: !(calendarSettings(record).settings.mutedCalendarIDs ?? []).includes(cal.id) }))
          .sort((a, b) => a.title.localeCompare(b.title));
        return account;
      } catch (e) { return { ...account, error: e instanceof GoogleRefused ? "reconnect" : "retry" }; }
    }));
    return { accounts, ready: Boolean(record?.v?.settings && record.v.calendarIDsAreGoogle === true), updatedAt: record?.v?.updatedAt ?? null };
  }
  app.get("/app/api/calendars", signedIn, async c => c.json(await calendarChoices(c)));
  app.put("/app/api/calendars", signedIn, async c => {
    if (c.req.header("Origin") !== webOrigin) return c.json({ error: "origin" }, 403);
    if (Number(c.req.header("Content-Length") || 0) > 4096) return c.json({ error: "bad_request" }, 400);
    let body;
    try { const raw = await readText(c, 4096); if (raw === TOO_LARGE) return c.json({ error: "bad_request" }, 400); body = JSON.parse(raw); }
    catch { return c.json({ error: "bad_request" }, 400); }
    if (!body || typeof body.calendarID !== "string" || !["included", "notifications"].includes(body.preference)
      || typeof body.enabled !== "boolean") return c.json({ error: "bad_request" }, 400);
    const choices = await calendarChoices(c);
    if (!choices.accounts.some(a => a.calendars.some(cal => cal.id === body.calendarID))) return c.json({ error: "calendar_unavailable" }, 404);
    if (!choices.ready) return c.json({ error: "not_ready" }, 409);
    const result = await ownSpace(c).setCalendarPreference({ calendarID: body.calendarID, preference: body.preference, enabled: body.enabled, now: deps.now() });
    if (result.error) return c.json(result, result.error === "not_ready" ? 409 : 400);
    onCalendarSettingsChanged(c.get("web").account);
    return c.json({ updatedAt: result.updatedAt });
  });
  app.get("/app/api/calendar", signedIn, async (c) => {
    const from = Number(c.req.query("from")), to = Number(c.req.query("to"));
    if (!validCalendarWindow(from, to, deps.now())) return c.json({ error: "bad_request" }, 400);
    const settings = await ownSpace(c).read("core.smartSettings", "smart-settings");
    return c.json(await readCalendarWindow(deps, { vault, account: c.get("web").account, settings,
      from, to, includeDeclined: c.req.query("filter") === "1" }));
  });
  app.get("/app/api/blob", signedIn, async (c) => {
    const type = c.req.query("type"), id = c.req.query("id"), field = c.req.query("field");
    if (!TYPES.has(type) || !id || id.length > 200 || !field || field.length > 200) return c.json({ error: "bad_request" }, 400);
    const ref = await ownSpace(c).webBlob(type, id, field);
    if (!ref) return c.json({ error: "not_found" }, 404);
    const found = await deps.blobs.get(`s/${personalSpace(c.get("web").account)}/${ref.$blob}`);
    if (!found) return c.json({ error: "not_found" }, 404);
    const mime = { jpg: "image/jpeg", jpeg: "image/jpeg", png: "image/png", webp: "image/webp", m4a: "audio/mp4", wav: "audio/wav", mp3: "audio/mpeg" }[ref.ext] ?? "application/octet-stream";
    return new Response(found.body, { headers: { "content-type": mime, "content-length": String(found.size),
      "cache-control": "no-store", "x-content-type-options": "nosniff", "content-security-policy": "default-src 'none'; sandbox" } });
  });
  sharingRoutes(app, deps, { owner: signedIn, signedIn: webSignedIn, calendarChoices, vault, webOrigin, home });
}
