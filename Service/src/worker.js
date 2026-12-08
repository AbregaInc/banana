import { deliverSignupWelcomes } from "./signup-welcome.js";
// Cloudflare Workers entry: D1 for the database, waitUntil for work after the response, a Cron
// Trigger for the job, a Durable Object per space and R2 for blobs (wrangler.toml).

import { DurableObject } from "cloudflare:workers";
import { createApp, pushTo } from "./app.js";
import { createApns, sharedProviderTokens } from "./apns.js";
import { configFrom } from "./config.js";
import { createVault } from "./crypto.js";
import { createGoogle } from "./google.js";
import { runJob } from "./job.js";
import { runOperationSweep } from "./operation-sweep.js";
import { dispatchAlerts } from "./events.js";
import { d1 } from "./adapters/d1.js";
import { r2Blobs } from "./adapters/r2.js";
import { doSpaces } from "./space-do.js";
import { doMailboxes } from "./mailbox-do.js";
import { desktopRelay, DesktopRelayRoom as RelayRoom } from "./desktop-relay.js";
import { cloudflareEmail, memoryEmail } from "./booking/email.js";
import { createTurnstile, workersLimits, workersPageCache } from "./booking/guard.js";
import { bookingContext, bookingMinute, bookingQuarter } from "./booking/jobs.js";
import { createSigner } from "./booking/sign.js";
import { svgRasterizer } from "./svg-raster.js";
import resvgWasm from "@resvg/resvg-wasm/index_bg.wasm";

// One rasterizer per isolate: the WebAssembly module is compiled once.
const rasterSvg = svgRasterizer(() => resvgWasm);

export { Space } from "./space-do.js";
export { Mailbox } from "./mailbox-do.js";
export class DesktopRelayRoom extends DurableObject {
  constructor(state, env) {
    super(state, env);
    this.room = new RelayRoom(state);
  }
  fetch(request) { return this.room.fetch(request); }
  webSocketMessage(socket, message) { this.room.webSocketMessage(socket, message); }
  webSocketClose(socket) { this.room.webSocketClose(socket); }
  webSocketError(socket) { this.room.webSocketError(socket); }
}

// Ports live as long as the isolate, so Google access tokens and the APNs JWT are reused.
let ports;
function shared(env) {
  if (!ports) {
    const config = configFrom(env, "worker");
    const fetcher = (...args) => fetch(...args);
    const vault = createVault(config.tokenKey, (n) => crypto.getRandomValues(new Uint8Array(n)));
    ports = { config, google: createGoogle(config, fetcher), apns: createApns(config, fetcher, Date.now, sharedProviderTokens(d1(env.DB), vault)), turnstile: createTurnstile(config.turnstileSecret, fetcher, { required: config.turnstileRequired }) };
  }
  return ports;
}

const random = (n) => crypto.getRandomValues(new Uint8Array(n));

function deps(env, ctx) {
  return {
    ...shared(env),
    db: d1(env.DB),
    // The booking pages' reads go to the nearest D1 replica (Sessions API, first read unconstrained).
    replica: typeof env.DB.withSession === "function" ? d1(env.DB.withSession("first-unconstrained")) : undefined,
    // Booking email: Cloudflare Email Service once the domain is onboarded ([[send_email]] EMAIL).
    email: env.EMAIL ? cloudflareEmail(env.EMAIL) : memoryEmail(),
    limit: workersLimits(env),
    pageCache: typeof caches !== "undefined" ? workersPageCache(caches.default) : null,
    spaces: doSpaces(env.SPACES),
    // The shared cloud mailboxes, one per Google identity (docs/design/MAIL-CLOUD-SYNC.md); absent: no feed.
    mailboxes: env.MAILBOXES ? doMailboxes(env.MAILBOXES) : undefined,
    desktopRelay: desktopRelay(env.DESKTOP_RELAY),
    blobs: r2Blobs(env.BLOBS),
    changes: env.CHANGES ?? null,   // the Pipeline, once it exists
    defer: (work) => ctx.waitUntil(Promise.resolve(work).catch((error) => console.log(`deferred: ${error.name}`))),
    now: Date.now,
    sleep: (ms) => new Promise((resolve) => setTimeout(resolve, ms)),
    random,
    // Sender images (src/sender-images.js): public pictures fetched by the service, BIMI SVGs drawn here.
    outbound: (...args) => fetch(...args),
    rasterSvg,
  };
}

export default {
  fetch(request, env, ctx) {
    return createApp(deps(env, ctx)).fetch(request, env, ctx);
  },
  scheduled(event, env, ctx) {
    // Every minute the alert dispatcher; every quarter hour the watch and link job as well.
    const d = deps(env, ctx);
    // At a quarter hour both crons fire, as two invocations: the minute's work runs in one of them only.
    const minute = event.cron !== "*/15 * * * *";
    if (minute) ctx.waitUntil(deliverSignupWelcomes(d));
    // Operations nothing is finishing are resumed by the service, so an account never waits on a device to retry.
    if (minute) ctx.waitUntil(runOperationSweep(d).then((r) => { if (r.replayed || r.settled || r.failed || r.skipped) console.log(`operations: ${JSON.stringify(r)}`); }).catch((error) => console.log(`operations: sweep failed (${error.name})`)));
    if (d.config.eventAlerts && minute) ctx.waitUntil(dispatchAlerts(d).then((r) => console.log(`alerts: ${JSON.stringify(r)}`)));
    if (event.cron === "*/15 * * * *") ctx.waitUntil(runJob(d).then((r) => console.log(`job: ${JSON.stringify(r)}`)));
    // Booking: every minute its retries, held invites and reminders; every quarter hour its snapshots and sweeps.
    if (d.config.bookUrl) {
      const work = bookingContext(d, { push: (a, o) => pushTo(d, a, o), signer: createSigner(d.config.tokenKey) });
      if (minute) ctx.waitUntil(bookingMinute(work).then((r) => console.log(`booking: ${JSON.stringify(r)}`)).catch((error) => console.log(`booking: minute failed (${error.name})`)));
      if (event.cron === "*/15 * * * *") ctx.waitUntil(bookingQuarter(work).then((r) => console.log(`booking: ${JSON.stringify(r)}`)).catch((error) => console.log(`booking: quarter failed (${error.name})`)));
    }
  },
};
