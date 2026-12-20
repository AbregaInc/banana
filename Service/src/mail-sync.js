import { mailLink } from "./mail-grant.js";
import { featureAllowed, googleCapabilities } from "./feature-access.js";
import { parseSenderPolicy, senderKey } from "./sender-policy.js";

export { parseSenderPolicy };
export async function mailSenderPolicy(deps, account, request) {
  const { link, refusal } = await readableLink(deps, account, request.email);
  if (refusal) return refusal;
  if (request.blocked !== undefined && !googleCapabilities({ ...link, has_token: Boolean(link.refresh_token) }).mailModify)
    return fail(403, "Email write access is unavailable.");
  if (request.sender === link.email.toLowerCase()) return fail(400, "Cannot block this account's own address.");
  const mailbox = deps.mailboxes.get(link.sub);
  await mailbox.ensure({ sub: link.sub, email: link.email, account });
  return mailbox.senderPolicy({ ...request, key: await senderKey(request.sender, request.scope) });
}

const fail = (status, message) => ({ status, body: { error: { code: status, message } } });
const ID = (x) => typeof x === "string" && x.length > 0 && x.length <= 256 && !/[\x00-\x1f]/.test(x);

async function readableLink(deps, account, email) {
  if (!deps.mailboxes) return { refusal: fail(404, "Not found.") };
  if (typeof email !== "string" || email.length > 320) return { refusal: fail(400, "bad_request") };
  if (!(await featureAllowed(deps, account, "email"))) return { refusal: fail(403, "Email access is unavailable.") };
  const link = await mailLink(deps, account, email);
  if (!link || !googleCapabilities({ ...link, has_token: Boolean(link.refresh_token) }).mailModify) return { refusal: fail(403, "Connect Email for this Google account.") };
  return { link };
}

export async function existingMailbox(deps, sub) {
  if (!deps.mailboxes) return null;
  return (await deps.db.first("SELECT 1 AS x FROM mail_mailboxes WHERE google_sub = ?", sub)) ? deps.mailboxes.get(sub) : null;
}

export function parseFeedQuery(query) {
  if (!query || typeof query !== "object") return null;
  const raw = query.after === undefined || query.after === null || query.after === "" ? null : query.after;
  if (raw !== null && typeof raw !== "string") return null;
  const cursor = raw === null ? null : /^(\d{1,15})(?:-(\d{1,9}))?$/.exec(raw);
  if (raw !== null && !cursor) return null;
  const after = cursor ? cursor[1] : null, era = cursor?.[2] ? Number(cursor[2]) : 0;
  const limit = query.limit === undefined ? 500 : query.limit;
  if (!Number.isInteger(limit) || limit < 1 || limit > 1000) return null;
  if (typeof query.email !== "string") return null;
  if (query.head !== undefined && query.head !== true) return null;
  if (query.head === true && raw !== null) return null;
  return { email: query.email.toLowerCase(), after: after === null ? null : Number(after), era, limit, fresh: query.fresh === true,
    head: query.head === true };
}

export async function mailFeed(deps, account, request) {
  const { link, refusal } = await readableLink(deps, account, request.email);
  if (refusal) return refusal;
  const mailbox = deps.mailboxes.get(link.sub);
  await mailbox.ensure({ sub: link.sub, email: link.email, account });
  const answer = await mailbox.feed({ after: request.after, era: request.era, limit: request.limit, fresh: request.fresh, head: request.head });
  if (!answer.ready) return { status: 503, body: { error: { code: 503, message: "Mail is being prepared. Retry shortly." } }, retryAfter: 2 };
  if (answer.expired) return fail(410, "Start the feed again from the beginning.");
  const { ready, ...feed } = answer;
  return { status: 200, body: { version: 1, ...feed } };
}

export function parseMailCheck(x) {
  if (!x || typeof x.email !== "string" || !Array.isArray(x.ids) || x.ids.length < 1 || x.ids.length > 100 || !x.ids.every(ID)) return null;
  return { email: x.email.toLowerCase(), ids: [...new Set(x.ids)] };
}

export async function mailCheck(deps, account, request) {
  const { link, refusal } = await readableLink(deps, account, request.email);
  if (refusal) return refusal;
  const mailbox = await existingMailbox(deps, link.sub);
  if (!mailbox) return fail(409, "Read the feed first.");
  return { status: 200, body: await mailbox.check(request.ids) };
}

const formatOf = (request) => request.query.find((x) => x.name === "format")?.value ?? "full";

export async function mailboxRead(deps, vault, link, request) {
  const cached = (request.resource === "message" && formatOf(request) === "full") || request.resource === "attachment";
  if (!cached && request.resource !== "profile") return null;
  const mailbox = await existingMailbox(deps, link.sub);
  if (!mailbox) return null;
  if (request.resource === "profile") {
    const profile = await mailbox.profile();
    return profile && { status: 200, body: profile };
  }
  const state = await mailbox.content({ id: request.id, attachmentID: request.attachmentID });
  if (state.passthrough) return state.body ? { status: state.status, body: state.body } : null;
  if (!state.key) return state.retryAfter ? { ...state } : { status: state.status, body: state.body };
  const object = await deps.blobs.get(state.key);
  let plain;
  try {
    if (!object) throw new Error("content missing");
    plain = await vault.openBytes(state.aad, new Uint8Array(await new Response(object.body).arrayBuffer()));
  } catch {
    await mailbox.lost(request.id);
    return null;
  }
  const body = JSON.parse(new TextDecoder().decode(plain));
  if (request.resource === "message" && state.known) {
    body.labelIds = state.labels;
    body.historyId = String(state.history);
  }
  return { status: 200, body };
}

export async function noteMailAction(deps, sub, ids, labels = []) {
  try { await (await existingMailbox(deps, sub))?.noteAction(ids, labels); }
  catch (error) { console.log(`mailbox: action note failed (${error.name})`); }
}
export async function noteMailLabel(deps, sub, label) {
  try { await (await existingMailbox(deps, sub))?.noteLabel(label); }
  catch (error) { console.log(`mailbox: label note failed (${error.name})`); }
}
export async function pokeMailbox(deps, sub) {
  try { await (await existingMailbox(deps, sub))?.poke(); }
  catch (error) { console.log(`mailbox: poke failed (${error.name})`); }
}
export async function wipeMailbox(deps, sub) {
  if (!deps.mailboxes) return;
  await deps.mailboxes.get(sub).wipe();
  await deps.db.run("DELETE FROM mail_mailboxes WHERE google_sub = ?", sub);
}

export const CONTENT_IDS_MOST = 50;
export const CONTENT_BYTES_MOST = 8 * 1024 * 1024;
export const CONTENT_FETCH_CONCURRENCY = 8;

export function parseMailContent(x) {
  if (!x || typeof x.email !== "string" || x.email.length > 320 || !Array.isArray(x.ids) || x.ids.length < 1
      || x.ids.length > CONTENT_IDS_MOST || !x.ids.every(ID)) return null;
  return { email: x.email.toLowerCase(), ids: [...new Set(x.ids)] };
}

export async function mailContent(deps, vault, account, request) {
  const { link, refusal } = await readableLink(deps, account, request.email);
  if (refusal) return refusal;
  const mailbox = await existingMailbox(deps, link.sub);
  if (!mailbox) return fail(409, "Read the feed first.");
  const states = await mailbox.contents(request.ids);
  const decoder = new TextDecoder();
  const plan = [];
  const eligible = [];
  let plannedBytes = 0;
  let plannedCount = 0;
  let planOverflowed = false;
  for (const state of states) {
    if (!state.key) {
      plan.push({ fixed: state.gone ? { id: state.id, gone: true } : { id: state.id, missing: true } });
      continue;
    }
    const estimated = Math.max(0, Number(state.bytes ?? 0)) + (state.textKey ? Math.max(0, Number(state.textBytes ?? 0)) : 0);
    if (planOverflowed || (plannedCount > 0 && (plannedBytes >= CONTENT_BYTES_MOST || (estimated > 0 && plannedBytes + estimated > CONTENT_BYTES_MOST)))) {
      planOverflowed = true;
      plan.push({ fixed: { id: state.id, later: true } });
      continue;
    }
    const entry = { state, done: false, result: null };
    eligible.push(entry);
    plan.push({ entry });
    plannedBytes += estimated;
    plannedCount++;
    if (plannedBytes >= CONTENT_BYTES_MOST) planOverflowed = true;
  }
  let nextIndex = 0;
  let committedIndex = 0;
  let committedBytes = 0;
  let committedCount = 0;
  let committedOverflow = false;
  const advanceCommitted = () => {
    while (committedIndex < eligible.length && eligible[committedIndex].done) {
      const current = eligible[committedIndex].result;
      if (!current.missing) {
        if (committedOverflow || current.later
            || (committedCount > 0 && (committedBytes >= CONTENT_BYTES_MOST || committedBytes + current.bodyBytes > CONTENT_BYTES_MOST))) {
          committedOverflow = true;
        } else {
          committedBytes += current.bodyBytes + current.textBytes;
          committedCount++;
          if (committedBytes >= CONTENT_BYTES_MOST) committedOverflow = true;
        }
      }
      committedIndex++;
    }
  };
  const cancelBody = async (object) => {
    await object?.body?.cancel?.().catch(() => {});
  };
  const worker = async () => {
    for (;;) {
      const index = nextIndex++;
      if (index >= eligible.length) return;
      const item = eligible[index];
      const { state } = item;
      if (committedOverflow || (committedCount > 0 && committedBytes >= CONTENT_BYTES_MOST)) {
        item.result = { later: true };
        item.done = true;
        advanceCommitted();
        continue;
      }
      const [bodySettled, textSettled] = await Promise.allSettled([
        deps.blobs.get(state.key),
        state.textKey ? deps.blobs.get(state.textKey) : Promise.resolve(null),
      ]);
      const textObject = textSettled.status === "fulfilled" ? textSettled.value : null;
      if (bodySettled.status === "rejected") {
        await cancelBody(textObject);
        throw bodySettled.reason;
      }
      const object = bodySettled.value;
      if (object && committedCount > 0 && committedBytes + Number(object.size) > CONTENT_BYTES_MOST) {
        await Promise.all([cancelBody(object), cancelBody(textObject)]);
        item.result = { later: true };
        item.done = true;
        advanceCommitted();
        continue;
      }
      let body;
      let bodyBytes = 0;
      try {
        if (!object) throw new Error("content missing");
        const plain = await vault.openBytes(state.aad, new Uint8Array(await new Response(object.body).arrayBuffer()));
        bodyBytes = Math.max(plain.length, Number(object.size) || 0);
        body = JSON.parse(decoder.decode(plain));
      } catch {
        await cancelBody(textObject);
        item.result = { missing: true, lost: true };
        item.done = true;
        advanceCommitted();
        continue;
      }
      let attachmentText;
      let textBytes = 0;
      if (textObject) {
        try {
          const plain = await vault.openBytes(state.textAAD, new Uint8Array(await new Response(textObject.body).arrayBuffer()));
          textBytes = plain.length;
          attachmentText = JSON.parse(decoder.decode(plain)).parts;
        } catch {
          attachmentText = undefined;
          textBytes = 0;
        }
      }
      item.result = { body, bodyBytes, attachmentText, textBytes };
      item.done = true;
      advanceCommitted();
    }
  };
  if (eligible.length) {
    const count = Math.min(CONTENT_FETCH_CONCURRENCY, eligible.length);
    await Promise.all(Array.from({ length: count }, worker));
  }
  const lostIds = eligible.filter((item) => item.result?.lost).map((item) => item.state.id);
  if (lostIds.length) await mailbox.lost(lostIds);
  const messages = [];
  let bytes = 0;
  let overflowed = false;
  for (const slot of plan) {
    if (slot.fixed) {
      messages.push(slot.fixed);
      continue;
    }
    const { state, result } = slot.entry;
    if (result.missing) {
      messages.push({ id: state.id, missing: true });
      continue;
    }
    if (overflowed || result.later || bytes >= CONTENT_BYTES_MOST || (bytes > 0 && bytes + result.bodyBytes > CONTENT_BYTES_MOST)) {
      overflowed = true;
      messages.push({ id: state.id, later: true });
      continue;
    }
    bytes += result.bodyBytes + result.textBytes;
    const body = result.body;
    if (state.known) { body.labelIds = state.labels; body.historyId = String(state.history); }
    messages.push({ id: state.id, message: body, ...(result.attachmentText ? { attachmentText: result.attachmentText } : {}) });
  }
  return { status: 200, body: { version: 1, messages } };
}

export function parsePushNotice(x) {
  const data = x?.message?.data;
  if (typeof data !== "string" || data.length > 4096) return null;
  try {
    const notice = JSON.parse(new TextDecoder().decode(Uint8Array.from(atob(data), (c) => c.charCodeAt(0))));
    const email = notice?.emailAddress;
    return typeof email === "string" && email.length <= 320 && email.includes("@") ? { email: email.toLowerCase() } : null;
  } catch { return null; }
}

export async function mailPush(deps, authorization, body) {
  const audience = deps.config.mailPushAudience || `${deps.config.publicUrl}/v1/mail/push`;
  const serviceAccount = deps.config.mailPushServiceAccount;
  if (!deps.mailboxes || !deps.config.mailPushTopic || !serviceAccount) return { status: 404 };
  const match = /^Bearer ([A-Za-z0-9._-]{20,8192})$/.exec(authorization ?? "");
  if (!match) return { status: 401 };
  try { await deps.google.verifyPushToken(match[1], { audience, serviceAccount }); }
  catch (error) { console.log(`mail push: refused (${error.message})`); return { status: 401 }; }
  const notice = parsePushNotice(body);
  if (!notice) return { status: 204 };
  const row = await deps.db.first(`SELECT m.google_sub FROM mail_mailboxes m JOIN google_links g ON g.sub = m.google_sub
    WHERE g.email = ? AND g.status <> 'unlinked' LIMIT 1`, notice.email);
  if (!row) return { status: 204 };
  await deps.mailboxes.get(row.google_sub).wake();
  return { status: 204, woke: true };
}

export async function stopMailWatch(deps, sub) {
  try { await (await existingMailbox(deps, sub))?.stopWatch(); }
  catch (error) { console.log(`mailbox: watch stop failed (${error.name})`); }
}
