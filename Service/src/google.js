import {mailGoogle} from './mail-google.js';

import { fromBase64 } from "./crypto.js";

const TOKEN_URL = "https://oauth2.googleapis.com/token";
const CERTS_URL = "https://www.googleapis.com/oauth2/v3/certs";
const REVOKE_URL = "https://oauth2.googleapis.com/revoke";
const CALENDAR = "https://www.googleapis.com/calendar/v3";
const FETCH_TIMEOUT = 15_000;

export class GoogleRefused extends Error {
  constructor(message = "google refused") { super(message); this.name = "GoogleRefused"; }
}

export function pushTokenProblem(claims, { audience, serviceAccount, now }) {
  const skew = 60_000;
  if (!claims || typeof claims !== "object") return "claims";
  if (claims.iss !== "https://accounts.google.com" && claims.iss !== "accounts.google.com") return "issuer";
  if (!audience || claims.aud !== audience) return "audience";
  if (!(Number(claims.exp) * 1000 > now - skew)) return "expired";
  if (Number(claims.iat) * 1000 > now + skew) return "not yet valid";
  if (!serviceAccount || typeof claims.email !== "string" || claims.email.toLowerCase() !== serviceAccount.toLowerCase()) return "service account";
  if (claims.email_verified !== true && claims.email_verified !== "true") return "email not verified";
  return null;
}

export class GoogleError extends Error {
  constructor(message, status) { super(message); this.name = "GoogleError"; this.status = status; }
}

const form = (fields) => new URLSearchParams(fields).toString();

async function readJson(response) {
  try { return await response.json(); } catch { return {}; }
}

export function createGoogle(config, fetchImpl, now = Date.now) {
  const cache = new Map();
  const fetch = async (url, init = {}) => {
    const rejectRedirect = init.redirect === "error";
    const response = await fetchImpl(url, { ...init,
      ...(rejectRedirect ? { redirect: "manual" } : {}), signal: AbortSignal.timeout(FETCH_TIMEOUT) });
    if (rejectRedirect && response.status >= 300 && response.status < 400) {
      throw new GoogleError("google redirect refused", 502);
    }
    return response;
  };

  async function token(fields) {
    const response = await fetch(TOKEN_URL, {
      method: "POST",
      headers: { "content-type": "application/x-www-form-urlencoded" },
      body: form({ client_id: config.googleClientId ?? "", client_secret: config.googleClientSecret ?? "", ...fields }),
    });
    const body = await readJson(response);
    if (!response.ok) {
      if ((response.status === 400 || response.status === 401) && body.error === "invalid_grant") throw new GoogleRefused("invalid_grant");
      throw new GoogleError(`token endpoint ${response.status} ${typeof body.error === "string" ? body.error : ""}`.trim(), response.status);
    }
    return body;
  }

  function remember(refreshToken, body) {
    const expiresAt = now() + Number(body.expires_in ?? 3600) * 1000;
    cache.set(refreshToken, { accessToken: body.access_token, expiresAt });
    return { accessToken: body.access_token, expiresAt };
  }

  let certs = { keys: new Map(), until: 0 };
  let refreshKeys = null, nextKeyRefresh = 0;
  async function signingKey(kid) {
    if (now() < certs.until && certs.keys.has(kid)) return certs.keys.get(kid);
    if (!refreshKeys && now() >= nextKeyRefresh) {
      nextKeyRefresh = now() + 60_000;
      refreshKeys = (async () => {
        const response = await fetch(CERTS_URL);
        if (!response.ok) throw new GoogleError(`certs ${response.status}`, response.status);
        const body = await readJson(response);
        const maxAge = Number(/max-age=(\d+)/.exec(response.headers.get("cache-control") ?? "")?.[1] ?? 3600);
        const keys = new Map();
        for (const jwk of body.keys ?? []) {
          keys.set(jwk.kid, await crypto.subtle.importKey("jwk", jwk, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["verify"]));
        }
        certs = { keys, until: now() + maxAge * 1000 };
        return keys;
      })().finally(() => { refreshKeys = null; });
    }
    const fresh = refreshKeys ? await refreshKeys : null;
    if (fresh) {
      if (fresh.has(kid)) return fresh.get(kid);
      throw new GoogleRefused("id_token key");
    }
    if (now() >= certs.until) throw new GoogleError("certificates unavailable", 503);
    const key = certs.keys.get(kid);
    if (!key) throw new GoogleRefused("id_token key");
    return key;
  }

  return {
    async verifyIdToken(idToken) {
      const parts = String(idToken).split(".");
      if (parts.length !== 3) throw new GoogleRefused("id_token shape");
      let header, claims;
      try {
        header = JSON.parse(new TextDecoder().decode(fromBase64(parts[0])));
        claims = JSON.parse(new TextDecoder().decode(fromBase64(parts[1])));
      } catch { throw new GoogleRefused("id_token unreadable"); }
      if (header.alg !== "RS256" || typeof header.kid !== "string") throw new GoogleRefused("id_token alg");
      const ok = await crypto.subtle.verify("RSASSA-PKCS1-v1_5", await signingKey(header.kid),
        fromBase64(parts[2]), new TextEncoder().encode(`${parts[0]}.${parts[1]}`));
      if (!ok) throw new GoogleRefused("id_token signature");
      if (claims.iss !== "https://accounts.google.com" && claims.iss !== "accounts.google.com") throw new GoogleRefused("id_token issuer");
      if (!(config.googleAppClientIds ?? []).includes(claims.aud)) throw new GoogleRefused("id_token audience");
      if (!(Number(claims.exp) * 1000 > now())) throw new GoogleRefused("id_token expired");
      if (claims.email_verified !== true && claims.email_verified !== "true") throw new GoogleRefused("email not verified");
      if (typeof claims.sub !== "string" || typeof claims.email !== "string") throw new GoogleRefused("id_token claims");
      return { sub: claims.sub, email: claims.email.toLowerCase(), name: typeof claims.name === "string" ? claims.name : null };
    },

    async verifyPushToken(jwt, { audience, serviceAccount }) {
      const parts = String(jwt).split(".");
      if (parts.length !== 3) throw new GoogleRefused("push token shape");
      let header, claims;
      try {
        header = JSON.parse(new TextDecoder().decode(fromBase64(parts[0])));
        claims = JSON.parse(new TextDecoder().decode(fromBase64(parts[1])));
      } catch { throw new GoogleRefused("push token unreadable"); }
      if (header?.alg !== "RS256" || typeof header.kid !== "string") throw new GoogleRefused("push token alg");
      const ok = await crypto.subtle.verify("RSASSA-PKCS1-v1_5", await signingKey(header.kid),
        fromBase64(parts[2]), new TextEncoder().encode(`${parts[0]}.${parts[1]}`));
      if (!ok) throw new GoogleRefused("push token signature");
      const problem = pushTokenProblem(claims, { audience, serviceAccount, now: now() });
      if (problem) throw new GoogleRefused(`push token ${problem}`);
      return { email: claims.email.toLowerCase() };
    },

    async exchangeCode(code, { redirectUri, codeVerifier } = {}) {
      const body = await token({ code, grant_type: "authorization_code", redirect_uri: redirectUri ?? config.googleRedirectUri ?? "",
        ...(codeVerifier ? { code_verifier: codeVerifier } : {}) });
      let claims;
      try { claims = JSON.parse(new TextDecoder().decode(fromBase64(String(body.id_token).split(".")[1]))); }
      catch { throw new GoogleError("no id_token"); }
      if (claims.iss !== "https://accounts.google.com" && claims.iss !== "accounts.google.com") throw new GoogleRefused("id_token issuer");
      if (claims.aud !== config.googleClientId) throw new GoogleRefused("id_token audience");
      if (!(Number(claims.exp) * 1000 > now())) throw new GoogleRefused("id_token expired");
      if (claims.email_verified !== true && claims.email_verified !== "true") throw new GoogleRefused("email not verified");
      if (typeof claims.sub !== "string" || typeof claims.email !== "string") throw new GoogleRefused("id_token claims");
      const refreshToken = typeof body.refresh_token === "string" ? body.refresh_token : null;
      if (refreshToken && body.access_token) remember(refreshToken, body);
      return { sub: claims.sub, email: claims.email.toLowerCase(), refreshToken, scopes: String(body.scope ?? ""),
        name: typeof claims.name === "string" ? claims.name : null, accessToken: typeof body.access_token === "string" ? body.access_token : null };
    },

    async refresh(refreshToken) {
      const cached = cache.get(refreshToken);
      if (cached && cached.expiresAt - 60_000 > now()) return { ...cached };
      cache.delete(refreshToken);
      try {
        const body = await token({ refresh_token: refreshToken, grant_type: "refresh_token" });
        config.secretAccess?.("google_refresh_token", "token_exchange", "ok");
        return remember(refreshToken, body);
      } catch (error) {
        config.secretAccess?.("google_refresh_token", "token_exchange", "failed");
        throw error;
      }
    },

    ...mailGoogle(fetch),

    async mailMessage(accessToken,id) {
      const response=await fetch(`https://gmail.googleapis.com/gmail/v1/users/me/messages/${encodeURIComponent(id)}?format=minimal`,{
        headers:{authorization:`Bearer ${accessToken}`},redirect:'error',
      });
      if(!response.ok)throw new GoogleError('mail message unavailable',response.status);
      const body=await response.json();
      if(body?.id!==id||!Array.isArray(body.labelIds))throw new GoogleError('mail message invalid',502);
      return body;
    },

    async mailMutation(accessToken,request) {
      const response=await fetch(`https://gmail.googleapis.com/gmail/v1/users/me/messages/${encodeURIComponent(request.id)}/${request.action}`,{
        method:'POST',headers:{authorization:`Bearer ${accessToken}`,'content-type':'application/json'},redirect:'error',
        body:request.action==='modify'?JSON.stringify({addLabelIds:request.add,removeLabelIds:request.remove}):undefined,
      });
      const body=await response.json();
      if(!body||typeof body!=='object'||Array.isArray(body)||(response.ok&&(body.id!==request.id||!Array.isArray(body.labelIds))))throw new GoogleError('mail mutation response invalid',502);
      return {status:response.status,body};
    },

    async mailWatch(accessToken, { topicName }) {
      const response = await fetch("https://gmail.googleapis.com/gmail/v1/users/me/watch", {
        method: "POST", headers: { authorization: `Bearer ${accessToken}`, "content-type": "application/json" }, redirect: "error",
        body: JSON.stringify({ topicName }),
      });
      if (!response.ok) throw new GoogleError(`mail watch ${response.status}`, response.status);
      return await response.json();
    },
    async mailStopWatch(accessToken) {
      const response = await fetch("https://gmail.googleapis.com/gmail/v1/users/me/stop", {
        method: "POST", headers: { authorization: `Bearer ${accessToken}` }, redirect: "error",
      });
      if (!response.ok && response.status !== 404) throw new GoogleError(`mail stop ${response.status}`, response.status);
    },

    async mailLabels(accessToken) {
      const response=await fetch('https://gmail.googleapis.com/gmail/v1/users/me/labels',{
        headers:{authorization:`Bearer ${accessToken}`},redirect:'error',
      });
      if(!response.ok)throw new GoogleError('mail labels unavailable',response.status);
      const body=await response.json();
      if(!Array.isArray(body?.labels))throw new GoogleError('mail labels invalid',502);
      return body.labels;
    },

    async mailCreateLabel(accessToken,label) {
      const response=await fetch('https://gmail.googleapis.com/gmail/v1/users/me/labels',{
        method:'POST',headers:{authorization:`Bearer ${accessToken}`,'content-type':'application/json'},redirect:'error',
        body:JSON.stringify(label),
      });
      const body=await response.json();
      if(!body||typeof body!=='object'||Array.isArray(body)||(response.ok&&(typeof body.id!=='string'||body.name!==label.name)))throw new GoogleError('mail label response invalid',502);
      return {status:response.status,body};
    },

    async mailRead(accessToken, request) {
      const resource = {drafts:'drafts',draft:'drafts',profile:'profile',labels:'labels',sendAs:'settings/sendAs',messages:'messages',history:'history',
        message:'messages',thread:'threads',attachment:'messages'}[request.resource];
      let path = resource;
      if (request.id) path += '/' + encodeURIComponent(request.id);
      if (request.attachmentID) path += '/attachments/' + encodeURIComponent(request.attachmentID);
      const query = new URLSearchParams(request.query.map(({name,value}) => [name,value]));
      const response = await fetch(`https://gmail.googleapis.com/gmail/v1/users/me/${path}?${query}`, {
        headers:{authorization:`Bearer ${accessToken}`},redirect:'error',
      });
      const cap = response.ok ? 40 * 1024 * 1024 : 64 * 1024;
      if (Number(response.headers.get('content-length')) > cap) throw new GoogleError('mail response too large',502);
      let size=0;
      const stream=response.body.pipeThrough(new TransformStream({
        transform(chunk,controller) {
          size+=chunk.byteLength;
          if(size>cap)throw new GoogleError('mail response too large',502);
          controller.enqueue(chunk);
        },
      }));
      return {status:response.status,stream};
    },

    async calendarMutation(accessToken, request) {
      let path = `/calendars/${encodeURIComponent(request.calendarID)}/events`;
      if (request.eventID) path += `/${encodeURIComponent(request.eventID)}`;
      if (request.action === 'move') path += '/move';
      if (request.action === 'import') path += '/import';
      const query = new URLSearchParams(request.query.map(({name,value}) => [name,value]));
      if (request.destination) query.set('destination', request.destination);
      const headers = {authorization: `Bearer ${accessToken}`};
      if (request.body) headers['content-type'] = 'application/json';
      if (request.ifMatch) headers['if-match'] = request.ifMatch;
      const response = await fetch(`${CALENDAR}${path}?${query}`, {
        method: {insert:'POST',patch:'PATCH',delete:'DELETE',move:'POST',import:'POST'}[request.action],
        headers, body: request.body ? JSON.stringify(request.body) : undefined, redirect:'error',
      });
      if (response.status === 204) return {status:204,body:null};
      const body = await response.json();
      if (!body || typeof body !== 'object' || Array.isArray(body) || (response.ok && (typeof body.id !== 'string' || !body.id))) throw new GoogleError('calendar mutation response invalid',502);
      return {status:response.status,body};
    },

    async calendarRead(accessToken, request) {
      let path;
      if (request.resource === 'calendarList') path = '/users/me/calendarList';
      else if (request.resource === 'acl') path = `/calendars/${encodeURIComponent(request.calendarID)}/acl`;
      else {
        path = `/calendars/${encodeURIComponent(request.calendarID)}/events`;
        if (request.eventID) path += `/${encodeURIComponent(request.eventID)}`;
        if (request.resource === 'instances') path += '/instances';
      }
      const query = new URLSearchParams(request.query.map(item => [item.name, item.value]));
      if (!query.has('maxResults') && ['events','instances','calendarList'].includes(request.resource))
        query.set('maxResults', request.resource === 'calendarList' ? '250' : '2500');
      const response = await fetch(`${CALENDAR}${path}?${query}`, {
        headers: { authorization: `Bearer ${accessToken}` }, redirect: 'error',
      });
      let body;
      try { body = await response.json(); } catch { throw new GoogleError('calendar response unreadable', 502); }
      if (!body || typeof body !== 'object' || Array.isArray(body)) throw new GoogleError('calendar response invalid', 502);
      return { status: response.status, body };
    },

    async listEvents(accessToken, calendarId, { syncToken, timeMin, timeMax, fields }) {
      const events = [];
      let nextSyncToken = null, pageToken = null;
      do {
        const params = new URLSearchParams({ singleEvents: "true", maxResults: "2500" });
        if (syncToken) params.set("syncToken", syncToken);
        else { params.set("timeMin", timeMin); params.set("timeMax", timeMax); }
        if (fields) params.set("fields", fields);
        if (pageToken) params.set("pageToken", pageToken);
        const response = await fetch(`${CALENDAR}/calendars/${encodeURIComponent(calendarId)}/events?${params}`, {
          headers: { authorization: `Bearer ${accessToken}` },
        });
        const body = await readJson(response);
        if (!response.ok) throw new GoogleError(`events ${response.status}`, response.status);
        if (Array.isArray(body.items)) events.push(...body.items);
        pageToken = body.nextPageToken ?? null;
        nextSyncToken = body.nextSyncToken ?? nextSyncToken;
      } while (pageToken);
      return { events, syncToken: nextSyncToken };
    },

    async calendarList(accessToken) {
      const items = [];
      let pageToken = null;
      do {
        const params = new URLSearchParams({ maxResults: "250", fields: "items(id,summary,summaryOverride,backgroundColor,timeZone,primary,hidden,deleted,accessRole,selected,dataOwner,conferenceProperties),nextPageToken" });
        if (pageToken) params.set("pageToken", pageToken);
        const response = await fetch(`${CALENDAR}/users/me/calendarList?${params}`, { headers: { authorization: `Bearer ${accessToken}` } });
        const body = await readJson(response);
        if (!response.ok) throw new GoogleError(`calendarList ${response.status}`, response.status);
        if (Array.isArray(body.items)) items.push(...body.items);
        pageToken = body.nextPageToken ?? null;
      } while (pageToken);
      return items;
    },

    async getEvent(accessToken, calendarId, eventId) {
      const response = await fetch(`${CALENDAR}/calendars/${encodeURIComponent(calendarId)}/events/${encodeURIComponent(eventId)}`, {
        headers: { authorization: `Bearer ${accessToken}` },
      });
      if (response.status === 404 || response.status === 410) return null;
      const body = await readJson(response);
      if (!response.ok) throw new GoogleError(`event ${response.status}`, response.status);
      return body;
    },

    async insertEvent(accessToken, calendarId, event, { sendUpdates }) {
      const params = new URLSearchParams({ conferenceDataVersion: "1", sendUpdates });
      const response = await fetch(`${CALENDAR}/calendars/${encodeURIComponent(calendarId)}/events?${params}`, {
        method: "POST",
        headers: { authorization: `Bearer ${accessToken}`, "content-type": "application/json" },
        body: JSON.stringify(event),
      });
      const body = await readJson(response);
      if (!response.ok) throw new GoogleError(`insert ${response.status}`, response.status);
      return body;
    },

    async patchEvent(accessToken, calendarId, eventId, patch, { sendUpdates }) {
      const params = new URLSearchParams({ conferenceDataVersion: "1", sendUpdates });
      const response = await fetch(`${CALENDAR}/calendars/${encodeURIComponent(calendarId)}/events/${encodeURIComponent(eventId)}?${params}`, {
        method: "PATCH",
        headers: { authorization: `Bearer ${accessToken}`, "content-type": "application/json" },
        body: JSON.stringify(patch),
      });
      if (response.status === 404 || response.status === 410) return null;
      const body = await readJson(response);
      if (!response.ok) throw new GoogleError(`patch ${response.status}`, response.status);
      return body;
    },

    async deleteEvent(accessToken, calendarId, eventId, { sendUpdates }) {
      const params = new URLSearchParams({ sendUpdates });
      const response = await fetch(`${CALENDAR}/calendars/${encodeURIComponent(calendarId)}/events/${encodeURIComponent(eventId)}?${params}`, {
        method: "DELETE", headers: { authorization: `Bearer ${accessToken}` },
      });
      if (!response.ok && response.status !== 404 && response.status !== 410) throw new GoogleError(`delete ${response.status}`, response.status);
    },

    async freeBusy(accessToken, { timeMin, timeMax, ids = ["primary"] }) {
      const response = await fetch(`${CALENDAR}/freeBusy`, {
        method: "POST",
        headers: { authorization: `Bearer ${accessToken}`, "content-type": "application/json" },
        body: JSON.stringify({ timeMin, timeMax, items: ids.map((id) => ({ id })) }),
      });
      const body = await readJson(response);
      if (!response.ok) throw new GoogleError(`freeBusy ${response.status}`, response.status);
      const out = [];
      for (const cal of Object.values(body.calendars ?? {})) {
        if (Array.isArray(cal.errors) && cal.errors.length) throw new GoogleError("freeBusy calendar error", 502);
        for (const b of cal.busy ?? []) out.push({ start: b.start, end: b.end });
      }
      return out;
    },

    async watch(accessToken, calendarId, { id, token: secret, address, ttlSeconds }) {
      const response = await fetch(`${CALENDAR}/calendars/${encodeURIComponent(calendarId)}/events/watch`, {
        method: "POST",
        headers: { authorization: `Bearer ${accessToken}`, "content-type": "application/json" },
        body: JSON.stringify({ id, type: "web_hook", address, token: secret, params: { ttl: String(ttlSeconds) } }),
      });
      const body = await readJson(response);
      if (!response.ok) throw new GoogleError(`watch ${response.status}`, response.status);
      return { resourceId: String(body.resourceId), expiration: Number(body.expiration) };
    },

    async stop(accessToken, { id, resourceId }) {
      const response = await fetch(`${CALENDAR}/channels/stop`, {
        method: "POST",
        headers: { authorization: `Bearer ${accessToken}`, "content-type": "application/json" },
        body: JSON.stringify({ id, resourceId }),
      });
      if (!response.ok && response.status !== 404) throw new GoogleError(`stop ${response.status}`, response.status);
    },

    async contacts(accessToken, kind, pageToken) {
      const url = kind === "other"
        ? new URL("https://people.googleapis.com/v1/otherContacts")
        : new URL("https://people.googleapis.com/v1/people/me/connections");
      url.searchParams.set(kind === "other" ? "readMask" : "personFields", "emailAddresses,photos");
      url.searchParams.set("pageSize", "1000");
      if (pageToken) url.searchParams.set("pageToken", pageToken);
      const response = await fetch(url.toString(), { headers: { authorization: `Bearer ${accessToken}` }, redirect: "error" });
      if (response.status === 401 || response.status === 403) throw new GoogleRefused("contacts");
      if (!response.ok) throw new GoogleError(`contacts ${response.status}`, response.status);
      const body = await readJson(response);
      const people = kind === "other" ? body.otherContacts : body.connections;
      return { people: Array.isArray(people) ? people : [], next: typeof body.nextPageToken === "string" ? body.nextPageToken : null };
    },

    async revoke(refreshToken) {
      cache.delete(refreshToken);
      const response = await fetch(REVOKE_URL, {
        method: "POST",
        headers: { "content-type": "application/x-www-form-urlencoded" },
        body: form({ token: refreshToken }),
      });
      if (!response.ok) throw new GoogleError(`revoke ${response.status}`, response.status);
    },
  };
}
