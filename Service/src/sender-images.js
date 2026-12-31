import { featureAllowed } from "./feature-access.js";
import { GoogleRefused } from "./google.js";
import { deleteBlobs } from "./pool.js";
import {
  clampConcurrency,
  DEFAULT_GOOGLE_CONCURRENCY,
  DEFAULT_MAILBOX_ARM_CONCURRENCY,
  MAX_GOOGLE_CONCURRENCY,
  runPool,
} from "./pool.js";
import {
  addressParts, isProvider, isAutomated, sha256Hex, bimiLogo, gravatar, siteIcon, googlePhoto, sniff,
} from "./sender-sources.js";

const HOUR = 60 * 60 * 1000;
const DAY = 24 * HOUR;
export const TTL = {
  found: 14 * DAY,
  none: 3 * DAY,
  failed: HOUR,
  contacts: DAY,
};
export const MOST_ADDRESSES = 50;
const MOST_CONTACT_ROWS = 10_000;
const MOST_CONTACT_PAGES = 5;
const ANSWER_WITHIN = 2_500;
const AT_ONCE = 6;
const CONTACTS_SCOPE = "https://www.googleapis.com/auth/contacts.readonly";
const OTHER_CONTACTS_SCOPE = "https://www.googleapis.com/auth/contacts.other.readonly";
export const SENDER_SCOPES = [CONTACTS_SCOPE, OTHER_CONTACTS_SCOPE];

const hasContactsScope = "(" + SENDER_SCOPES.map(scope => `instr(' '||g.scopes||' ', ' ${scope} ')>0`).join(" OR ") + ")";
export const PRODUCTION_CONTACT_ACCESS = `EXISTS (SELECT 1 FROM google_links g
  WHERE g.account_id=? AND g.sub=? AND g.contact_epoch=? AND g.refresh_token IS NOT NULL AND g.status='ok'
    AND ${hasContactsScope})`;
const trialContactAccess = `EXISTS (SELECT 1 FROM google_links g JOIN feature_access f ON f.account_id=g.account_id AND f.feature='email'
  WHERE g.account_id=? AND g.sub=? AND g.contact_epoch=? AND g.refresh_token IS NOT NULL AND g.status='ok'
    AND ${hasContactsScope} AND f.enabled=1 AND (f.expires_at IS NULL OR f.expires_at>?) AND NOT EXISTS
    (SELECT 1 FROM devices d WHERE d.account_id=g.account_id AND d.provider_protocol<1))`;
const liveContact = `EXISTS (SELECT 1 FROM google_links g WHERE g.account_id=sender_contacts.account_id
  AND g.sub=sender_contacts.google_sub AND g.contact_epoch=sender_contacts.grant_epoch AND g.status='ok' AND g.refresh_token IS NOT NULL AND ${hasContactsScope})`;

export function parseSenders(body) {
  if (!body || typeof body !== "object" || !Array.isArray(body.addresses)) return null;
  if (body.addresses.length === 0 || body.addresses.length > MOST_ADDRESSES) return null;
  const out = [];
  for (const a of body.addresses) {
    if (typeof a !== "string" || a.length > 320) return null;
    if (!out.includes(a)) out.push(a);
  }
  return out;
}

const flights = new Map();

export function senderImages(deps, vault) {
  const { db, blobs, now } = deps;
  const currentGrant = deps.config?.productionFeatures ? PRODUCTION_CONTACT_ACCESS : trialContactAccess;
  const grantParameters = (account, sub, epoch) => deps.config?.productionFeatures
    ? [account, sub, epoch] : [account, sub, epoch, now()];
  const sources = { fetch: deps.outbound ?? ((...a) => fetch(...a)), rasterSvg: deps.rasterSvg ?? null };
  const answerWithin = deps.senderAnswerWithin ?? ANSWER_WITHIN;
  const googleConcurrency = clampConcurrency(deps.config?.senderGoogleConcurrency, DEFAULT_GOOGLE_CONCURRENCY, MAX_GOOGLE_CONCURRENCY);
  const mailboxConcurrency = clampConcurrency(deps.config?.senderMailboxConcurrency, DEFAULT_MAILBOX_ARM_CONCURRENCY);

  async function sharedRows(keys) {
    const rows = new Map();
    for (let i = 0; i < keys.length; i += 90) {
      const part = keys.slice(i, i + 90);
      for (const r of await db.all(`SELECT key, image, expires_at FROM sender_images WHERE key IN (${part.map(() => "?").join(",")})`, ...part)) rows.set(r.key, r);
    }
    return rows;
  }

  async function writeShared(key, answer) {
    const t = now();
    let image = null, ttl = TTL.none;
    let objectKey = null;
    if (answer.image) {
      image = await sha256Hex(answer.image.bytes);
      const object = await db.first(`INSERT INTO sender_objects(image,object_key,touched_at) VALUES (?,?,?)
        ON CONFLICT(image) DO UPDATE SET touched_at=max(touched_at,excluded.touched_at) RETURNING object_key`,
        image, `senders/shared-v2/${crypto.randomUUID()}`, t);
      objectKey = object.object_key;
      if (!(await blobs.head(objectKey)) && !(await blobs.put(objectKey, answer.image.bytes, {sha256:image}))) throw new Error("image checksum");
      ttl = TTL.found;
    } else if (answer.failed) ttl = TTL.failed;
    const published = await db.run(`INSERT INTO sender_images (key, image, checked_at, expires_at) SELECT ?, ?, ?, ?
      WHERE ? IS NULL OR EXISTS (SELECT 1 FROM sender_objects WHERE image=? AND object_key=?)
      ON CONFLICT (key) DO UPDATE SET image = excluded.image, checked_at = excluded.checked_at, expires_at = excluded.expires_at`,
      key, image, t, t + ttl,image,image,objectKey);
    if (!published.changes && objectKey) {
      await db.run("INSERT OR IGNORE INTO sender_object_trash VALUES(?)",objectKey);
      await deleteRetired(deps,objectKey);
      return null;
    }
    return image;
  }

  async function shared(rows, key, ask, mayAsk) {
    const row = rows.get(key);
    if (row && Number(row.expires_at) > now()) return row.image ?? null;
    if (!mayAsk) return row?.image ?? null;
    let flight = flights.get(key);
    if (!flight) {
      flight = (async () => writeShared(key, await ask()))().finally(() => flights.delete(key));
      flights.set(key, flight);
    }
    const image = await flight;
    rows.set(key, { key, image, expires_at: now() + TTL.found });
    return image;
  }

  async function contactLinks(account) {
    const links = await db.all(
      "SELECT sub, refresh_token, scopes, contact_epoch FROM google_links WHERE account_id = ? AND status = 'ok' AND refresh_token IS NOT NULL",
      account,
    );
    return links.map((link) => {
      const scopes = new Set(String(link.scopes ?? "").split(/\s+/));
      const kinds = [scopes.has(CONTACTS_SCOPE) && "connections", scopes.has(OTHER_CONTACTS_SCOPE) && "other"].filter(Boolean);
      return { link, kinds };
    });
  }

  async function syncContacts(account) {
    const [links, syncRows] = await Promise.all([
      contactLinks(account),
      db.all("SELECT google_sub, synced_at FROM sender_contact_syncs WHERE account_id = ?", account),
    ]);
    const syncedBySub = new Map(syncRows.map((r) => [r.google_sub, Number(r.synced_at)]));
    await runPool(links, googleConcurrency, async ({ link, kinds }) => {
      if (kinds.length === 0) {
        if (await db.first("SELECT 1 FROM sender_contacts WHERE account_id=? AND google_sub=? LIMIT 1", account, link.sub)) {
          await forgetContacts(deps, account, link.sub, link.contact_epoch);
        }
        return;
      }
      const syncedAt = syncedBySub.get(link.sub);
      if (syncedAt !== undefined && now() - syncedAt < TTL.contacts) return;
      try { await readContacts(account, link, kinds); }
      catch (error) {
        if (error instanceof GoogleRefused) {
          await db.batch([
            { sql: "UPDATE google_links SET contact_epoch=contact_epoch+1 WHERE account_id=? AND sub=? AND contact_epoch=?",
              params: [account, link.sub, link.contact_epoch] },
            { sql: `INSERT INTO sender_contact_syncs(account_id,google_sub,synced_at) SELECT ?,?,? WHERE changes()=1
                ON CONFLICT(account_id,google_sub) DO UPDATE SET synced_at=excluded.synced_at`,
              params: [account, link.sub, now()] },
          ]);
          await forgetContacts(deps, account, link.sub, link.contact_epoch);
          return;
        }
        console.log(`senders: contacts unavailable (${error.name} ${error.status ?? ""})`);
        await db.run(`INSERT INTO sender_contact_syncs (account_id, google_sub, synced_at) SELECT ?, ?, ? WHERE ${currentGrant}
          ON CONFLICT (account_id, google_sub) DO UPDATE SET synced_at = excluded.synced_at`, account, link.sub, now(), ...grantParameters(account, link.sub, link.contact_epoch));
      }
    });
  }

  async function readContacts(account, link, kinds) {
    const { accessToken } = await deps.google.refresh(await vault.open(link.sub, link.refresh_token));
    let failed = false;
    const settled = await Promise.allSettled(kinds.map(async (kind) => {
      const pages = [];
      let page = null;
      for (let n = 0; n < MOST_CONTACT_PAGES && !failed; n++) {
        const { people, next } = await deps.google.contacts(accessToken, kind, page);
        pages.push(people);
        if (!next) break;
        page = next;
      }
      return pages;
    }).map((p) => p.catch((error) => { failed = true; throw error; })));
    const errors = settled.filter((r) => r.status === "rejected").map((r) => r.reason);
    if (errors.length) throw errors.find((e) => e instanceof GoogleRefused) ?? errors[0];
    const found = new Map();
    let rowCount = 0;
    for (const { value: pages } of settled) {
      for (const people of pages) {
        for (const person of people) {
          const photos = new Map(contactPhotos(person).map(([source, url, profileId]) => [source, { url, profileId }]));
          if (!photos.size) continue;
          const profile = photos.get("profile");
          for (const e of person.emailAddresses ?? []) {
            if (rowCount >= MOST_CONTACT_ROWS) break;
            const parts = addressParts(e?.value);
            if (!parts) continue;
            const own = Boolean(profile?.profileId) && e?.metadata?.source?.type === "PROFILE" && e.metadata.source.id === profile.profileId;
            const mine = photos.get("contact") ?? (own ? null : profile);
            const row = found.get(parts.address) ?? {};
            if (mine && row.contact === undefined) { row.contact = mine.url; rowCount++; }
            if (own && row.profile === undefined && rowCount < MOST_CONTACT_ROWS) { row.profile = profile.url; rowCount++; }
            found.set(parts.address, row);
          }
        }
      }
    }
    const kept = new Map((await db.all("SELECT address_hash, photo_url, image, image_checked_at, grant_epoch FROM sender_contacts WHERE account_id = ? AND google_sub = ? AND source = 'contact' AND image IS NOT NULL", account, link.sub))
      .map((r) => [r.address_hash, r]));
    const grant = grantParameters(account, link.sub, link.contact_epoch);
    const statements = [{ sql: `DELETE FROM sender_contacts WHERE account_id=? AND google_sub=? AND ${currentGrant}`, params: [account,link.sub,...grant] }];
    const entries = [...found];
    for (let i = 0; i < entries.length; i += 100) {
      const page = entries.slice(i, i + 100);
      const hashes = await Promise.all(page.map(([address]) => sha256Hex(address)));
      const rows = [];
      for (let index = 0; index < page.length; index++) {
        const hash = hashes[index];
        const photo = page[index][1];
        if (photo.contact !== undefined) {
          const old = kept.get(hash);
          const same = old && old.grant_epoch === link.contact_epoch && old.photo_url === photo.contact;
          rows.push([hash, "contact", photo.contact, same ? old.image : null, same ? old.image_checked_at : null]);
          if (same) kept.delete(hash);
        }
        if (photo.profile !== undefined) rows.push([hash, "profile", photo.profile, null, null]);
      }
      statements.push({sql:`INSERT INTO sender_contacts(account_id,google_sub,grant_epoch,address_hash,source,photo_url,image,image_checked_at)
        SELECT ?,?,?,json_extract(value,'$[0]'),json_extract(value,'$[1]'),json_extract(value,'$[2]'),
          json_extract(value,'$[3]'),json_extract(value,'$[4]') FROM json_each(?) WHERE ${currentGrant}`,
        params:[account,link.sub,link.contact_epoch,JSON.stringify(rows),...grant]});
    }
    statements.push({sql:`INSERT INTO sender_contact_syncs(account_id,google_sub,synced_at) SELECT ?,?,? WHERE ${currentGrant}
      ON CONFLICT(account_id,google_sub) DO UPDATE SET synced_at=excluded.synced_at`,params:[account,link.sub,now(),...grant]});
    await db.batch(statements);
    await removeUnused(deps, account, Array.from(kept.values(), r => r.image));
  }

  async function contactPhoto(account, row) {
    if (row.image && now() - Number(row.image_checked_at ?? 0) < TTL.found) return row.image;
    if (!row.image && row.image_checked_at && now() - Number(row.image_checked_at) < TTL.none) return null;
    const answer = await googlePhoto(sources, row.photo_url);
    if (answer.failed) return row.image ?? null;
    const image = answer.image ? await sha256Hex(answer.image.bytes) : null;
    let objectKey = null;
    if (image) {
      const generation = await db.first(`INSERT INTO sender_private_objects(account_id,image,object_key,touched_at)
        SELECT ?,?,?,? WHERE ${currentGrant} ON CONFLICT(account_id,image) DO UPDATE SET
        touched_at=max(touched_at,excluded.touched_at) RETURNING object_key`, account,image,
        `senders/u/${account}/${crypto.randomUUID()}/${image}`,now(),...grantParameters(account,row.google_sub,row.grant_epoch));
      if (!generation) return null;
      objectKey = generation.object_key;
      if (!await blobs.head(objectKey) && !await blobs.put(objectKey,answer.image.bytes,{sha256:image})) throw new Error("image checksum");
    }
    const saved = await db.run(`UPDATE sender_contacts SET image=?,image_checked_at=? WHERE account_id=? AND google_sub=?
      AND address_hash=? AND source='contact' AND grant_epoch=? AND photo_url=? AND ${currentGrant}
      AND (? IS NULL OR EXISTS(SELECT 1 FROM sender_private_objects WHERE object_key=?))`,
      image,now(),account,row.google_sub,row.address_hash,row.grant_epoch,row.photo_url,...grantParameters(account,row.google_sub,row.grant_epoch),objectKey,objectKey);
    if (!saved.changes) {
      if (image) {
        await removeUnused(deps, account, [image]);
        if (!await db.first("SELECT 1 FROM sender_private_objects WHERE object_key=?", objectKey)) {
          await db.run("INSERT OR IGNORE INTO sender_object_trash VALUES(?)",objectKey);
          await deleteRetired(deps,objectKey);
        }
      }
      return null;
    }
    if (row.image && row.image !== image) await removeUnused(deps, account, [row.image]);
    return image;
  }

  async function contactRows(account, hashes) {
    const contacts = [];
    for (let i = 0; i < hashes.length; i += 90) {
      const part = hashes.slice(i, i + 90);
      contacts.push(...await db.all(`SELECT google_sub, address_hash, source, photo_url, image, image_checked_at, grant_epoch FROM sender_contacts
        WHERE account_id = ? AND ${liveContact} AND address_hash IN (${part.map(() => "?").join(",")})`, account, ...part));
    }
    return contacts;
  }

  async function knownSenders(account, hashes) {
    const seen = new Set();
    if (!deps.mailboxes || hashes.length === 0) return seen;
    const boxes = await db.all("SELECT google_sub FROM mail_mailboxes WHERE account_id = ?", account);
    await runPool(boxes, mailboxConcurrency, async ({ google_sub }) => {
      try {
        for (const h of await deps.mailboxes.get(google_sub).knownSenders(hashes)) seen.add(h);
      } catch (error) {
        console.log(`senders: mailbox unreadable (${error.name})`);
      }
    });
    return seen;
  }

  async function resolve(account, parts, hash, rows, contacts, mayAsk) {
    const mine = contacts.filter((c) => c.address_hash === hash);
    for (const row of mine.filter((c) => c.source === "contact")) {
      const image = await contactPhoto(account, row);
      if (image) return image;
    }
    const profile = mine.find((c) => c.source === "profile");
    const pKey = `p:${hash}`;
    const pRow = rows.get(pKey);
    if (profile) {
      const image = await shared(rows, pKey, () => googlePhoto(sources, profile.photo_url), mayAsk);
      if (image) return image;
    } else if (pRow?.image && pRow.expires_at > now()) return pRow.image;
    const brandable = !isProvider(parts);
    const domainHash = await sha256Hex(parts.domain);
    if (brandable) {
      const image = await shared(rows, `b:${domainHash}`, () => bimiLogo(sources, parts), mayAsk);
      if (image) return image;
    }
    const g = await shared(rows, `g:${hash}`, () => gravatar(sources, hash), mayAsk);
    if (g) return g;
    if (brandable && isAutomated(parts)) {
      const organisationHash = await sha256Hex(parts.organisation);
      const image = await shared(rows, `i:${organisationHash}`, () => siteIcon(sources, parts), mayAsk);
      if (image) return image;
    }
    return null;
  }

  async function answer(account, addresses) {
    const known = [];
    for (const address of addresses) {
      const parts = addressParts(address);
      known.push({ address, parts, hash: parts ? await sha256Hex(parts.address) : null });
    }
    const valid = known.filter((k) => k.parts);
    const never = !(await db.first("SELECT 1 AS x FROM sender_contact_syncs WHERE account_id = ? LIMIT 1", account));
    const sync = syncContacts(account).catch((error) => console.log(`senders: contacts failed (${error.name})`));
    deps.defer(sync);
    if (never) await within(sync, answerWithin);
    const hashes = [...new Set(valid.map((k) => k.hash))];
    const [contacts, rows, seen] = await Promise.all([
      contactRows(account, hashes),
      (async () => {
        const keys = [];
        for (const k of valid) {
          keys.push(`p:${k.hash}`, `g:${k.hash}`, `b:${await sha256Hex(k.parts.domain)}`, `i:${await sha256Hex(k.parts.organisation)}`);
        }
        return sharedRows([...new Set(keys)]);
      })(),
      knownSenders(account, hashes),
    ]);
    for (const c of contacts) seen.add(c.address_hash);
    const finished = new Map();
    const queue = [...valid];
    const workers = Array.from({ length: Math.min(AT_ONCE, queue.length) }, async () => {
      for (let k = queue.shift(); k; k = queue.shift()) {
        const image = await resolve(account, k.parts, k.hash, rows, contacts, seen.has(k.hash)).catch((error) => {
          console.log(`senders: resolve failed (${error.name})`);
          return null;
        });
        finished.set(k.address, image);
      }
    });
    const all = Promise.all(workers);
    deps.defer(all);
    await within(all, answerWithin);
    return known.map((k) => !k.parts ? { address: k.address, image: null }
      : finished.has(k.address) ? { address: k.address, image: finished.get(k.address) }
      : { address: k.address, pending: true });
  }

  async function image(account, id) {
    const own = await db.first(`SELECT o.object_key FROM sender_private_objects o WHERE o.account_id=? AND o.image=? AND EXISTS
      (SELECT 1 FROM sender_contacts WHERE account_id=o.account_id AND image=o.image AND ${liveContact})`,account,id);
    if (own) { const blob = await blobs.get(own.object_key); return blob && {...blob,privateContact:true}; }
    const shared = await db.first(`SELECT o.object_key FROM sender_objects o WHERE o.image=? AND EXISTS
      (SELECT 1 FROM sender_images s WHERE s.image=o.image AND s.expires_at>?)`,id,now());
    if (shared) return blobs.get(shared.object_key);
    return null;
  }

  return { answer, image, syncContacts };
}

async function within(work, ms) {
  let timer;
  await Promise.race([work, new Promise((resolve) => { timer = setTimeout(resolve, ms); })]);
  clearTimeout(timer);
}

async function removeUnused(deps, account, images) {
  const distinct = [...new Set(images.filter(Boolean))];
  const immediate = [];
  for (let i=0; i<distinct.length; i+=200) {
    const old = await deps.db.all(`DELETE FROM sender_private_objects WHERE account_id=? AND image IN
      (SELECT value FROM json_each(?)) AND NOT EXISTS (SELECT 1 FROM sender_contacts c
        WHERE c.account_id=sender_private_objects.account_id AND c.image=sender_private_objects.image) RETURNING object_key`,
      account,JSON.stringify(distinct.slice(i,i+200)));
    immediate.push(...old.slice(0,200-immediate.length).map(row=>row.object_key));
  }
  if (immediate.length) {
    await deleteBlobs(deps.blobs, immediate);
    await deps.db.run("DELETE FROM sender_object_trash WHERE object_key IN (SELECT value FROM json_each(?))", JSON.stringify(immediate));
  }
}

async function deleteRetired(deps,key) {
  await deps.blobs.delete(key);
  await deps.db.run("DELETE FROM sender_object_trash WHERE object_key=?",key);
}

async function retireUnusedObjects(deps, table, limit) {
  const name = "inspect-" + table;
  const cursor = await deps.db.first("SELECT account_id FROM job_cursors WHERE name=?",name);
  const page = await deps.db.all(`SELECT object_key FROM ${table} WHERE object_key>? ORDER BY object_key LIMIT ?`,
    cursor?.account_id ?? "",limit);
  const references = table === "sender_private_objects"
    ? "SELECT 1 FROM sender_contacts c WHERE c.account_id=sender_private_objects.account_id AND c.image=sender_private_objects.image"
    : "SELECT 1 FROM sender_images s WHERE s.image=sender_objects.image";
  await deps.db.batch([
    {sql:`DELETE FROM ${table} WHERE object_key IN (SELECT value FROM json_each(?))
       AND touched_at<? AND NOT EXISTS(${references})`,params:[JSON.stringify(page.map(r=>r.object_key)),deps.now()-DAY]},
    {sql:`INSERT INTO job_cursors(name,account_id) VALUES(?,?) ON CONFLICT(name)
       DO UPDATE SET account_id=excluded.account_id`,params:[name,page.length===limit?page.at(-1).object_key:""]},
  ]);
}

export async function forgetContacts(deps, account, sub = null, retiredEpoch = null) {
  const where = sub ? "account_id=? AND google_sub=? AND grant_epoch<=?" : "account_id=?";
  const params = sub ? [account, sub, retiredEpoch] : [account];
  const images = (await deps.db.all(`SELECT DISTINCT image FROM sender_contacts WHERE ${where} AND image IS NOT NULL`, ...params)).map((r) => r.image);
  await deps.db.run(`DELETE FROM sender_contacts WHERE ${where}`, ...params);
  if (!sub) await deps.db.run("DELETE FROM sender_contact_syncs WHERE account_id=?", account);
  await removeUnused(deps, account, images);
  if (!sub) {
    for (let keys = await deps.blobs.list(`senders/u/${account}/`); keys.length; keys = await deps.blobs.list(`senders/u/${account}/`)) {
      for (const key of keys) await deps.blobs.delete(key);
    }
  }
}

export function senderImageRoutes(app, deps, { signedIn, readJson, vault }) {
  const images = senderImages(deps, vault);

  app.post("/v1/mail/senders", signedIn, async (c) => {
    c.header("Cache-Control", "no-store");
    const account = c.get("account");
    if (!(await featureAllowed(deps, account, "email"))) return c.json({ error: "feature_unavailable" }, 403);
    if (!(await deps.limit("senders", account))) { c.header("Retry-After", "60"); return c.json({ error: "rate" }, 429); }
    const addresses = parseSenders(await readJson(c, 32 * 1024));
    if (!addresses) return c.json({ error: "bad_request" }, 400);
    const senders = await images.answer(account, addresses);
    if (senders.some((s) => s.pending)) c.header("Retry-After", "5");
    return c.json({ senders });
  });

  app.get("/v1/mail/sender-image/:id", signedIn, async (c) => {
    const id = c.req.param("id");
    if (!/^[0-9a-f]{64}$/.test(id)) return c.body(null, 404);
    const account = c.get("account");
    if (!(await featureAllowed(deps, account, "email"))) return c.body(null, 403);
    const blob = await images.image(account, id);
    if (!blob) return c.body(null, 404);
    const bytes = new Uint8Array(await new Response(blob.body).arrayBuffer());
    const type = sniff(bytes);
    if (!type) return c.body(null, 404);
    return c.body(bytes, 200, {
      "Content-Type": type, "Cache-Control": blob.privateContact ? "private, no-store" : "private, max-age=86400, immutable",
      "X-Content-Type-Options": "nosniff", "Content-Security-Policy": "default-src 'none'",
    });
  });
}

export function contactPhotos(person) {
  const out = new Map();
  const photos = [...(person?.photos ?? [])].sort((a, b) => Number(Boolean(b?.metadata?.primary)) - Number(Boolean(a?.metadata?.primary)));
  for (const photo of photos) {
    if (!photo || photo.default || typeof photo.url !== "string") continue;
    const type = photo.metadata?.source?.type;
    const source = type === "CONTACT" ? "contact" : type === "PROFILE" ? "profile" : null;
    if (source && !out.has(source)) out.set(source, [photo.url, source === "profile" ? photo.metadata.source.id ?? null : null]);
  }
  return [...out].map(([source, [url, profileId]]) => [source, url, profileId]);
}

export async function sweepSenderImages(deps, limit = 200) {
  if (limit < 1) return;
  const {db,blobs} = deps, t = deps.now();
  let remaining = limit;
  const retired = await db.all("SELECT * FROM sender_retired_grants ORDER BY account_id,google_sub LIMIT ?",Math.min(limit,20));
  for (const grant of retired) {
    const removed = await db.all(`DELETE FROM sender_contacts WHERE rowid IN (
      SELECT rowid FROM sender_contacts WHERE account_id=? AND google_sub=? AND grant_epoch<=? LIMIT ?) RETURNING image`,
      grant.account_id,grant.google_sub,grant.through_epoch,remaining);
    await removeUnused(deps,grant.account_id,removed.map(row=>row.image));
    if (removed.length < remaining) await db.run(
      "DELETE FROM sender_retired_grants WHERE account_id=? AND google_sub=? AND through_epoch=?",
      grant.account_id,grant.google_sub,grant.through_epoch);
    remaining -= removed.length;
    if (!remaining) break;
  }
  await db.run("DELETE FROM sender_images WHERE key IN (SELECT key FROM sender_images WHERE expires_at<=? ORDER BY expires_at,key LIMIT ?)",t,limit);
  await retireUnusedObjects(deps,"sender_objects",limit);
  await retireUnusedObjects(deps,"sender_private_objects",limit);
  const trash = (await db.all("SELECT object_key FROM sender_object_trash ORDER BY object_key LIMIT ?", limit)).map((r) => r.object_key);
  if (trash.length) {
    await deleteBlobs(blobs, trash);
    await db.run("DELETE FROM sender_object_trash WHERE object_key IN (SELECT value FROM json_each(?))", JSON.stringify(trash));
  }
  for (const [name, prefix, table] of [
    ["legacy-sender-objects", "senders/shared/", "sender_objects"],
    ["legacy-private-sender-objects", "senders/u/", "sender_private_objects"],
  ]) {
    const cursor = await db.first("SELECT account_id FROM job_cursors WHERE name=?", name);
    if (cursor?.account_id === "~") continue;
    const keys = await blobs.list(prefix, limit, cursor?.account_id ?? "");
    if (keys.length) {
      const existing = new Set(
        (await db.all(
          `SELECT object_key FROM ${table} WHERE object_key IN (SELECT value FROM json_each(?))`,
          JSON.stringify(keys),
        )).map((r) => r.object_key),
      );
      const stale = keys.filter((key) => !existing.has(key));
      await deleteBlobs(blobs, stale);
    }
    await db.run(`INSERT INTO job_cursors(name,account_id) VALUES (?,?)
      ON CONFLICT(name) DO UPDATE SET account_id=excluded.account_id`, name, keys.length < limit ? "~" : keys.at(-1));
  }
}
