// A space on Workers: one Durable Object with SQLite storage per space, running src/space.js over
// ctx.storage.sql (DATA-PLATFORM.md §2). Small calls go over RPC; the export streams through fetch()
// as a Response, never as an RPC return value (32 MiB limit). Blob moves to the trash run on the
// object's alarm, a batch at a time.

import { DurableObject } from "cloudflare:workers";
import * as space from "./space.js";
import { spaceLimits } from "./space-budget.js";
import { trashStep } from "./trash.js";
import { r2Blobs } from "./adapters/r2.js";

export class Space extends DurableObject {
  constructor(ctx, env) {
    super(ctx, env);
    // sql.exec gives a cursor; BEGIN/COMMIT aren't allowed, transactionSync is the transaction.
    this.limits = spaceLimits(env);
    this.port = {
      exec: (sql, ...args) => ctx.storage.sql.exec(sql, ...args).toArray(),
      transaction: (fn) => ctx.storage.transactionSync(fn),
    };
  }

  /** Wiped for good (its account deleted): the mark outlives the storage the wipe emptied. */
  async closed() { return (await this.ctx.storage.get("closed")) != null; }

  async sync(request) {
    if (await this.closed()) throw new space.SpaceClosed();
    const result = space.sync(this.port, { ...request, limits: this.limits });
    if (result.trashed) await this.arm();
    if (result.answer.rejected.some(r => r.reason === "budget_initializing")) await this.armNow();
    else if ((await this.ctx.storage.getAlarm()) === null) {
      const due = space.unnamedDue(this.port, Date.now());
      if (due !== null) await this.ctx.storage.setAlarm(due);
    }
    return result;
  }
  async reserveBlob(sha,size,at,type,id) {
    if (await this.closed()) return { ok: false, reason: "closed" };
    const result = space.reserveBlob(this.port,sha,size,at,type,id,this.limits);
    if (result.reason === "budget_initializing") await this.armNow();
    if (result.lease) {
      const alarm = await this.ctx.storage.getAlarm(), expires = at + space.UPLOAD_LEASE;
      if (alarm === null || alarm > expires) await this.ctx.storage.setAlarm(expires);
    }
    return result;
  }
  async abandonBlob(sha,lease,mayHaveBytes) {
    if (await this.closed()) return "closed";
    const outcome = space.abandonBlob(this.port,sha,lease,mayHaveBytes);
    if (outcome === true) await this.arm();
    return outcome;
  }
  async recordBlob(sha, size, at, type, spaceId, lease) {
    if (await this.closed()) return { ok: false, reason: "closed" };
    const result = space.recordBlob(this.port, sha, size, at, type, spaceId, this.limits, lease);
    // Bytes wait UNNAMED_GRACE for a record to name them; the alarm looks then.
    if (result.ok && (await this.ctx.storage.getAlarm()) === null) await this.ctx.storage.setAlarm(Number(at) + space.UNNAMED_GRACE);
    return result;
  }
  async hasBlob(sha) { return !await this.closed() && space.hasBlob(this.port, sha); }
  usage() { return space.usage(this.port); }
  consents() { return space.consents(this.port); }
  setConsent(kind, consent) { space.setConsent(this.port, kind, consent); }
  webStatus(types) { return space.webStatus(this.port, types); }
  counts() { return space.counts(this.port); }
  setCalendarPreference(request) { return space.setCalendarPreference(this.port, request); }
  read(type, id) { return space.read(this.port, type, id); }
  list(type) { return space.list(this.port, type); }
  browse(type, after, limit, ordered) { return space.browse(this.port, type, after, limit, ordered); }
  webBlob(type, id, field) { return space.webBlob(this.port, type, id, field); }

  async withdrawConsent(kind, spaceId) {
    const result = space.withdrawConsent(this.port, kind, { space: spaceId });
    await this.arm();
    return result;
  }

  async wipe(spaceId) {
    space.wipe(this.port, { space: spaceId, now: Date.now() });
    await this.arm();
  }

  /** The alarm runs whenever there's trash to move or a wipe to finish. */
  async arm() {
    if (!space.trashPending(this.port)) return;
    await this.armNow();
  }

  async armNow() {
    const alarm = await this.ctx.storage.getAlarm(), now = Date.now();
    if (alarm === null || alarm > now) await this.ctx.storage.setAlarm(now);
  }

  // A batch per alarm. Failures are caught in trashStep and come back later with backoff.
  async alarm() {
    const now = Date.now();
    const unnamed = space.collectUnnamed(this.port, now);
    const step = await trashStep(this.port, r2Blobs(this.env.BLOBS), { now });
    if (step.wiped) {
      await this.ctx.storage.deleteAll();
      space.reset(this.port);
      await this.ctx.storage.put("closed", Date.now());
      return;
    }
    // Trash just listed moves at once; else back when the batch or the oldest unnamed bytes are due.
    const times = [unnamed.trashed && step.next === null ? now : null, step.next, unnamed.next, space.expireRecycled(this.port,now,200)].filter((t) => t != null);
    if (times.length) await this.ctx.storage.setAlarm(Math.max(Math.min(...times), now));
  }

  async fetch(request) {
    if (new URL(request.url).pathname === "/export") return space.exportResponse(this.port);
    return new Response(null, { status: 404 });
  }
}

/** deps.spaces on Workers: a space id names its object (idFromName). */
export function doSpaces(namespace) {
  return {
    get(id) {
      const stub = namespace.get(namespace.idFromName(id));
      return {
        sync: (request) => stub.sync({ ...request, space: id }),
        hasBlob: (sha) => stub.hasBlob(sha),
        reserveBlob: (sha,size,at,type) => stub.reserveBlob(sha,size,at,type,id),
        abandonBlob: (sha,lease,mayHaveBytes) => stub.abandonBlob(sha,lease,mayHaveBytes),
        recordBlob: (sha, size, at, type, lease) => stub.recordBlob(sha, size, at, type, id, lease ?? null),
        consents: () => stub.consents(),
        setConsent: (kind, consent) => stub.setConsent(kind, consent),
        withdrawConsent: (kind) => stub.withdrawConsent(kind, id),
        webStatus: (types) => stub.webStatus(types),
        counts: () => stub.counts(),
        usage: () => stub.usage(),
        setCalendarPreference: (request) => stub.setCalendarPreference(request),
        read: (type, recordId) => stub.read(type, recordId),
        list: (type) => stub.list(type),
        browse: (type, after, limit, ordered) => stub.browse(type, after, limit ?? 100, ordered === true),
        webBlob: (type, recordId, field) => stub.webBlob(type, recordId, field),
        wipe: () => stub.wipe(id),
        export: () => stub.fetch("https://space/export"),
      };
    },
  };
}
