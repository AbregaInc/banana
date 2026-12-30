import test from "node:test";
import assert from "node:assert/strict";
import { setup, device, DAY, HOUR } from "./helpers.js";
import { TTL, contactPhotos, senderImages, sweepSenderImages } from "../src/sender-images.js";
import { addressParts, isAutomated, isProvider, svgProblem, fetchable, bestIconLink, sniff, sha256Hex, tags } from "../src/sender-sources.js";
import { nodeSvgRasterizer } from "../src/svg-raster.js";
import { DatabaseSync } from "node:sqlite";
import { join } from "node:path";
import { fakeGmail } from "./fake-gmail.js";
import * as box from "../src/mail-mailbox.js";
import { sqlitePort } from "../src/adapters/spaces-sqlite.js";
import { createSafeOutbound, isGlobalIp } from "../src/adapters/safe-outbound.js";
import { EventEmitter } from "node:events";
import { Readable } from "node:stream";

const MAIL = "openid email https://www.googleapis.com/auth/gmail.modify";
const CONTACTS = `${MAIL} https://www.googleapis.com/auth/contacts.readonly https://www.googleapis.com/auth/contacts.other.readonly`;

function png(width = 128, height = 128, tag = "x") {
  const bytes = new Uint8Array(33 + tag.length);
  bytes.set([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52]);
  const view = new DataView(bytes.buffer);
  view.setUint32(16, width); view.setUint32(20, height);
  bytes.set(new TextEncoder().encode(tag), 33);
  return bytes;
}

function web() {
  const routes = new Map();
  const dns = new Map();
  const asked = [];
  const fetch = async (url, init = {}) => {
    asked.push(String(url));
    const u = new URL(url);
    if (u.hostname === "cloudflare-dns.com") {
      const name = u.searchParams.get("name");
      const records = dns.get(name);
      return Response.json(records ? { Status: 0, Answer: records.map((r) => ({ type: 16, data: `"${r}"` })) } : { Status: 3 });
    }
    const route = routes.get(String(url));
    if (!route) return new Response("no", { status: 404 });
    return route(init);
  };
  const image = (bytes) => () => new Response(bytes, { status: 200, headers: { "content-type": "image/png" } });
  return { routes, dns, asked, fetch, image };
}

async function owner(s, code, sub, email, scopes = MAIL) {
  s.google.person(code, sub, email, `refresh-${sub}`, { scopes });
  const a = (await s.signIn(code, device(`device-${sub}`))).json;
  await s.db.run("INSERT INTO feature_access VALUES (?,?,1,NULL,?)", a.account.id, "email", s.now());
  return { ...a, sub, email };
}

async function mailFrom(s, who, addresses) {
  await s.mailboxes.get(who.sub).ensure({ sub: who.sub, email: who.email, account: who.account.id });
  const file = new DatabaseSync(join(s.dir, "mailboxes", `${await sha256Hex(who.sub)}.sqlite`));
  for (const a of addresses) {
    const parts = addressParts(a);
    if (parts) file.prepare("INSERT OR IGNORE INTO sender_seen (hash, at) VALUES (?, ?)").run(await sha256Hex(parts.address), s.now());
  }
  file.close();
}

async function ask(s, who, addresses, { known = true } = {}) {
  if (known && who.sub && Array.isArray(addresses)) await mailFrom(s, who, addresses);
  return s.call("POST", "/v1/mail/senders", { session: who.session, body: { addresses } });
}
const imageOf = async (s, who, id) => s.app.request(`/v1/mail/sender-image/${id}`, { headers: { authorization: `Bearer ${who.session}` } });

function world(options = {}) {
  const w = web();
  const s = setup({ deps: { outbound: w.fetch, senderAnswerWithin: options.within ?? 1_000, ...(options.deps ?? {}) } });
  return { s, w };
}

test("an address's Gravatar is found once and every Banana user after gets the same copy", async () => {
  const { s, w } = world();
  const noor = await owner(s, "a", "sub-noor", "noor@plan.example");
  const sam = await owner(s, "b", "sub-sam", "sam@plan.example");
  const hash = await sha256Hex("ann@gmail.com");
  w.routes.set(`https://gravatar.com/avatar/${hash}?d=404&s=128`, w.image(png(128, 128, "ann")));

  const first = await ask(s, noor, ["Ann@Gmail.com "]);
  assert.equal(first.status, 200);
  const id = first.json.senders[0].image;
  assert.match(id, /^[0-9a-f]{64}$/);
  const fetched = w.asked.length;

  const second = await ask(s, sam, ["ann@gmail.com"]);
  assert.equal(second.json.senders[0].image, id);
  assert.equal(w.asked.length, fetched, "the second user is served from the shared cache");

  const response = await imageOf(s, sam, id);
  assert.equal(response.status, 200);
  assert.equal(response.headers.get("content-type"), "image/png");
  assert.match(response.headers.get("cache-control"), /immutable/);
  assert.deepEqual(new Uint8Array(await response.arrayBuffer()), png(128, 128, "ann"));
});

test("a mail provider's brand never stands for its users, and nothing is asked of its site", async () => {
  const { s, w } = world();
  const noor = await owner(s, "a", "sub-noor", "noor@plan.example");
  const r = await ask(s, noor, ["noreply@gmail.com", "someone@hotmail.co.uk"]);
  assert.deepEqual(r.json.senders.map((x) => x.image), [null, null]);
  assert.ok(!w.asked.some((u) => /_bimi|_dmarc|apple-touch-icon/.test(decodeURIComponent(u))));
  assert.ok(isProvider(addressParts("x@yahoo.fr")));
  assert.ok(!isProvider(addressParts("x@shop.example.com")));
});

test("a brand at DMARC enforcement gets its BIMI logo, drawn to a PNG here", async () => {
  const { s, w } = world({ deps: { rasterSvg: await nodeSvgRasterizer() } });
  const noor = await owner(s, "a", "sub-noor", "noor@plan.example");
  w.dns.set("_dmarc.mail.example.com", []);
  w.dns.set("_dmarc.example.com", ["v=DMARC1; p=reject; rua=mailto:d@example.com"]);
  w.dns.set("default._bimi.mail.example.com", []);
  w.dns.set("default._bimi.example.com", ["v=BIMI1; l=https://brand.example.com/logo.svg; a="]);
  const svg = `<svg xmlns="http://www.w3.org/2000/svg" version="1.2" baseProfile="tiny-ps" viewBox="0 0 10 10"><title>Shop</title><rect width="10" height="10" fill="#f80"/></svg>`;
  w.routes.set("https://brand.example.com/logo.svg", () => new Response(svg, { headers: { "content-type": "image/svg+xml" } }));

  const r = await ask(s, noor, ["orders@mail.example.com", "ana@mail.example.com"]);
  const [a, b] = r.json.senders;
  assert.ok(a.image);
  assert.equal(a.image, b.image, "one logo for the whole domain");
  const bytes = new Uint8Array(await (await imageOf(s, noor, a.image)).arrayBuffer());
  assert.equal(sniff(bytes), "image/png");
  assert.equal(new DataView(bytes.buffer).getUint32(16), 128);
});

test("no BIMI logo without DMARC enforcement, or from an SVG that scripts or reaches out", async () => {
  const { s, w } = world({ deps: { rasterSvg: async () => png() } });
  const noor = await owner(s, "a", "sub-noor", "noor@plan.example");
  w.dns.set("_dmarc.example.org", ["v=DMARC1; p=none"]);
  w.dns.set("default._bimi.example.org", ["v=BIMI1; l=https://example.org/l.svg"]);
  w.dns.set("_dmarc.example.net", ["v=DMARC1; p=quarantine"]);
  w.dns.set("default._bimi.example.net", ["v=BIMI1; l=https://example.net/l.svg"]);
  w.routes.set("https://example.net/l.svg", () => new Response(`<svg><script>alert(1)</script></svg>`));
  const r = await ask(s, noor, ["ann@example.org", "ann@example.net"]);
  assert.deepEqual(r.json.senders.map((x) => x.image), [null, null]);
  assert.ok(!w.asked.includes("https://example.org/l.svg"));
  assert.ok(w.asked.includes("https://example.net/l.svg"), "the scripted SVG was fetched, then refused");

  assert.equal(svgProblem(`<svg><image href="https://tracker.example/p.png"/></svg>`), "external reference");
  assert.equal(svgProblem(`<svg onload="x()"></svg>`), "event handler");
  assert.equal(svgProblem(`<!DOCTYPE svg [<!ENTITY x SYSTEM "file:///etc/passwd">]><svg/>`), "entity");
  assert.equal(svgProblem(`<svg><rect style="fill:url(https://x.example/a)"/></svg>`), "external url");
  assert.equal(svgProblem(`<svg><defs><linearGradient id="g"/></defs><rect fill="url(#g)"/></svg>`), null);
  assert.equal(svgProblem(`<svg><image title="a>b" href="https://tracker.example/p.png"/></svg>`), "external reference");
  assert.equal(svgProblem(`<svg><rect xlink:title="x>y" xlink:href="https://x.example/"/></svg>`), "external reference");
  assert.equal(svgProblem(`<svg><use href="#a"/></svg>`), "external reference");
  assert.equal(svgProblem(`<svg><filter id="f"><feGaussianBlur stdDeviation="99"/></filter></svg>`), "element");
  assert.equal(svgProblem(`<svg>${"<g>".repeat(5000)}</svg>`), "too many elements");
  assert.equal(svgProblem(`<svg><rect a="${"x".repeat(5000)}"/></svg>`), "unclosed tag");
  assert.equal(tags("v=DMARC1; p=Reject; pct=50").pct, "50");
});

test("a site's own icon stands for its automated senders only, never for a person there", async () => {
  const { s, w } = world();
  const noor = await owner(s, "a", "sub-noor", "noor@plan.example");
  w.routes.set("https://example.net/apple-touch-icon.png", w.image(png(180, 180, "store")));
  const r = await ask(s, noor, ["no-reply@news.example.net", "ana.lima@example.net"]);
  assert.ok(r.json.senders[0].image);
  assert.equal(r.json.senders[1].image, null);
  assert.ok(isAutomated(addressParts("notifications+abc@x.example.net")));
  assert.ok(!isAutomated(addressParts("noor.haddad@x.example.net")));
});

test("a site icon too small for a face is not one; a linked apple-touch-icon is found", async () => {
  const { s, w } = world();
  const noor = await owner(s, "a", "sub-noor", "noor@plan.example");
  w.routes.set("https://example.org/apple-touch-icon.png", w.image(png(32, 32)));
  w.routes.set("https://example.org/", () => new Response(`<html><head><link rel="icon" href="/favicon.ico"><link rel="apple-touch-icon" sizes="152x152" href="/a/icon-152.png"></head><body>`, { headers: { "content-type": "text/html" } }));
  w.routes.set("https://example.org/a/icon-152.png", w.image(png(152, 152, "t")));
  const r = await ask(s, noor, ["info@example.org"]);
  const bytes = new Uint8Array(await (await imageOf(s, noor, r.json.senders[0].image)).arrayBuffer());
  assert.deepEqual(bytes, png(152, 152, "t"));
  assert.equal(bestIconLink(`<link rel="icon" sizes="16x16" href="a.png">`, "https://x.example.net/"), null);
});

test("nothing found is remembered for days, a failure for an hour, then asked again", async () => {
  const { s, w } = world();
  const noor = await owner(s, "a", "sub-noor", "noor@plan.example");
  const down = await sha256Hex("bo@gmail.com");
  w.routes.set(`https://gravatar.com/avatar/${down}?d=404&s=128`, () => new Response("busy", { status: 503 }));
  await ask(s, noor, ["cy@gmail.com", "bo@gmail.com"]);
  const n = w.asked.length;
  await ask(s, noor, ["cy@gmail.com", "bo@gmail.com"]);
  assert.equal(w.asked.length, n);
  s.advance(HOUR + 1);
  await ask(s, noor, ["cy@gmail.com", "bo@gmail.com"]);
  assert.equal(w.asked.length, n + 1, "only the failure is asked again");
  s.advance(TTL.none);
  await ask(s, noor, ["cy@gmail.com"]);
  assert.equal(w.asked.length, n + 2);
});

test("an answer never waits on a slow source: it is pending, and found by the next ask", async () => {
  const { s, w } = world({ within: 20 });
  const noor = await owner(s, "a", "sub-noor", "noor@plan.example");
  const hash = await sha256Hex("slow@gmail.com");
  let release;
  const held = new Promise((resolve) => { release = resolve; });
  w.routes.set(`https://gravatar.com/avatar/${hash}?d=404&s=128`, async () => { await held; return new Response(png(128, 128, "s")); });
  const first = await ask(s, noor, ["slow@gmail.com"]);
  assert.deepEqual(first.json.senders, [{ address: "slow@gmail.com", pending: true }]);
  release();
  await s.settle();
  const second = await ask(s, noor, ["slow@gmail.com"]);
  assert.ok(second.json.senders[0].image);
});

test("his contact's photo is his alone: first for him, never in the shared tier, never served to another", async () => {
  const { s, w } = world();
  const noor = await owner(s, "a", "sub-noor", "noor@plan.example", CONTACTS);
  const sam = await owner(s, "b", "sub-sam", "sam@plan.example");
  const gHash = await sha256Hex("lea@gmail.com");
  w.routes.set(`https://gravatar.com/avatar/${gHash}?d=404&s=128`, w.image(png(128, 128, "gravatar")));
  w.routes.set("https://lh3.googleusercontent.com/contact-photo?sz=128", w.image(png(128, 128, "private")));
  s.google.contactBook.connections = [{
    emailAddresses: [{ value: "Lea@Gmail.com" }],
    photos: [{ url: "https://lh3.googleusercontent.com/contact-photo", metadata: { primary: true, source: { type: "CONTACT" } } }],
  }];

  const mine = (await ask(s, noor, ["lea@gmail.com"])).json.senders[0].image;
  const theirs = (await ask(s, sam, ["lea@gmail.com"])).json.senders[0].image;
  const privateId = await sha256Hex(png(128, 128, "private"));
  assert.equal(mine, privateId);
  assert.equal(theirs, await sha256Hex(png(128, 128, "gravatar")));
  assert.equal(await s.count("sender_images", "image = ?", privateId), 0, "a contact photo never enters the shared tier");
  assert.equal(await s.count("sender_images", "key LIKE 'p:%'"), 0);
  assert.equal((await imageOf(s, sam, privateId)).status, 404);
  assert.equal((await imageOf(s, noor, privateId)).status, 200);
  const keys = await s.deps.blobs.list("senders/");
  assert.ok(keys.some((k) => k.startsWith(`senders/u/${noor.account.id}/`) && k.endsWith(privateId)));
  assert.ok(!keys.some((k) => k.startsWith("senders/shared/") && k.endsWith(privateId)));
});

test("a person's own profile photo is public, shared with every user, ahead of Gravatar", async () => {
  const { s, w } = world();
  const noor = await owner(s, "a", "sub-noor", "noor@plan.example", CONTACTS);
  const sam = await owner(s, "b", "sub-sam", "sam@plan.example");
  w.routes.set("https://lh3.googleusercontent.com/a/profile?sz=128", w.image(png(128, 128, "profile")));
  s.google.contactBook.other = [{
    emailAddresses: [{ value: "omar@gmail.com", metadata: { source: { type: "PROFILE", id: "p-omar" } } }],
    photos: [{ url: "https://lh3.googleusercontent.com/a/default", default: true, metadata: { source: { type: "PROFILE", id: "p-omar" } } },
             { url: "https://lh3.googleusercontent.com/a/profile", metadata: { source: { type: "PROFILE", id: "p-omar" } } }],
  }];
  const a = (await ask(s, noor, ["omar@gmail.com"])).json.senders[0].image;
  assert.equal(a, await sha256Hex(png(128, 128, "profile")));
  const b = (await ask(s, sam, ["omar@gmail.com"])).json.senders[0].image;
  assert.equal(b, a);
  assert.deepEqual(s.google.contactCalls.map((c) => c.kind).sort(), ["connections", "other"]);
});

test("a profile photo on an address the user added to that contact is his alone: it sets nobody else's picture", async () => {
  const { s, w } = world();
  const noor = await owner(s, "a", "sub-noor", "noor@plan.example", CONTACTS);
  const sam = await owner(s, "b", "sub-sam", "sam@plan.example");
  const gHash = await sha256Hex("ceo@gmail.com");
  w.routes.set(`https://gravatar.com/avatar/${gHash}?d=404&s=128`, w.image(png(128, 128, "gravatar")));
  w.routes.set("https://lh3.googleusercontent.com/a/mine?sz=128", w.image(png(128, 128, "mine")));
  s.google.contactBook.connections = [{
    emailAddresses: [{ value: "noor.other@gmail.com", metadata: { source: { type: "PROFILE", id: "p-noor" } } },
                     { value: "ceo@gmail.com", metadata: { source: { type: "CONTACT", id: "c1" } } },
                     { value: "cfo@gmail.com", metadata: { source: { type: "PROFILE", id: "p-someone-else" } } }],
    photos: [{ url: "https://lh3.googleusercontent.com/a/mine", metadata: { primary: true, source: { type: "PROFILE", id: "p-noor" } } }],
  }];
  const mineId = await sha256Hex(png(128, 128, "mine"));
  assert.equal((await ask(s, noor, ["ceo@gmail.com"])).json.senders[0].image, mineId, "she still sees the photo she paired");
  assert.equal((await ask(s, sam, ["ceo@gmail.com"])).json.senders[0].image, await sha256Hex(png(128, 128, "gravatar")));
  assert.notEqual((await ask(s, sam, ["cfo@gmail.com"])).json.senders[0].image, mineId);
  assert.equal(await s.count("sender_images", "key = ?", `p:${gHash}`), 0, "nothing shared under an address Google did not tie to the profile");
  assert.equal(await s.count("sender_images", "key = ?", `p:${await sha256Hex("cfo@gmail.com")}`), 0);
  assert.equal((await imageOf(s, sam, mineId)).status, 404);
  assert.equal((await ask(s, noor, ["noor.other@gmail.com"])).json.senders[0].image, mineId);
  assert.equal((await ask(s, sam, ["noor.other@gmail.com"])).json.senders[0].image, mineId);
});

test("contact photos are read only with the contacts grant, and go with Mail access and the account", async () => {
  const { s, w } = world();
  const plain = await owner(s, "c", "sub-cy", "cy@plan.example");
  await ask(s, plain, ["x@gmail.com"]);
  assert.equal(s.google.contactCalls.length, 0, "no contacts grant, no contacts read");

  const noor = await owner(s, "a", "sub-noor", "noor@plan.example", CONTACTS);
  w.routes.set("https://lh3.googleusercontent.com/c?sz=128", w.image(png(128, 128, "c")));
  s.google.contactBook.connections = [{ emailAddresses: [{ value: "lea@gmail.com" }], photos: [{ url: "https://lh3.googleusercontent.com/c", metadata: { source: { type: "CONTACT" } } }] }];
  await ask(s, noor, ["lea@gmail.com"]);
  assert.ok(await s.count("sender_contacts", "account_id = ?", noor.account.id));
  assert.equal((await s.deps.blobs.list(`senders/u/${noor.account.id}/`)).length, 1);

  assert.equal((await s.call("DELETE", "/v1/google", { session: noor.session, body: { email: "noor@plan.example" } })).status, 204);
  assert.equal(await s.count("sender_contacts", "account_id = ?", noor.account.id), 0);
  assert.equal((await s.deps.blobs.list(`senders/u/${noor.account.id}/`)).length, 0);

  const sam = await owner(s, "b", "sub-sam", "sam@plan.example", CONTACTS);
  await ask(s, sam, ["lea@gmail.com"]);
  assert.equal((await s.deps.blobs.list(`senders/u/${sam.account.id}/`)).length, 1);
  s.google.person("again", "sub-sam", "sam@plan.example", "refresh-again", { scopes: CONTACTS });
  assert.equal((await s.call("DELETE", "/v1/account", { body: { code: "again" }, session: sam.session })).status, 204);
  assert.equal(await s.count("sender_contacts", "account_id = ?", sam.account.id), 0);
  assert.equal(await s.count("sender_contact_syncs", "account_id = ?", sam.account.id), 0);
  assert.equal((await s.deps.blobs.list(`senders/u/${sam.account.id}/`)).length, 0);
});

test("only signed-in Mail users ask, at most 50 addresses, and no address is ever logged", async () => {
  const { s } = world();
  s.google.person("x", "sub-x", "x@plan.example", "refresh-x", { scopes: MAIL });
  const outsider = (await s.signIn("x", device("device-x"))).json;
  assert.equal((await ask(s, outsider, ["a@gmail.com"])).status, 403);
  assert.equal((await s.call("POST", "/v1/mail/senders", { body: { addresses: ["a@gmail.com"] } })).status, 401);
  const noor = await owner(s, "a", "sub-noor", "noor@plan.example", CONTACTS);
  assert.equal((await ask(s, noor, Array.from({ length: 51 }, (_, i) => `p${i}@gmail.com`))).status, 400);
  assert.equal((await ask(s, noor, [])).status, 400);
  assert.equal((await imageOf(s, noor, "nothex")).status, 404);

  const said = [];
  const log = console.log;
  console.log = (...args) => { said.push(args.join(" ")); };
  try {
    s.google.refused.add("refresh-sub-noor");
    await ask(s, noor, ["secret.person@gmail.com", "not an address"]);
  } finally { console.log = log; }
  const hash = await sha256Hex("secret.person@gmail.com");
  assert.ok(!said.some((line) => line.includes("secret.person") || line.includes(hash)));
});

test("the service fetches public https names only, and Google photos only from Google's host", () => {
  assert.ok(fetchable("https://brand.example.com/logo.svg"));
  for (const bad of ["http://brand.example.com/l.svg", "https://127.0.0.1/x", "https://[::1]/x", "https://localhost/x",
    "https://printer.local/x", "https://a.example.com:8443/x", "https://user:pw@a.example.com/x", "https://intranet/x"]) {
    assert.ok(!fetchable(bad), bad);
  }
  assert.deepEqual(contactPhotos({ photos: [
    { url: "https://lh3.googleusercontent.com/p", metadata: { source: { type: "PROFILE" } } },
    { url: "https://lh3.googleusercontent.com/c", metadata: { primary: true, source: { type: "CONTACT" } } },
    { url: "https://lh3.googleusercontent.com/d", default: true, metadata: { source: { type: "CONTACT" } } },
  ] }), [["contact", "https://lh3.googleusercontent.com/c", null], ["profile", "https://lh3.googleusercontent.com/p", null]]);
  assert.equal(addressParts("not-an-address"), null);
  assert.equal(addressParts("a@b.c..d"), null);
});

test("a redirect is followed only to another public https name", async () => {
  const { s, w } = world();
  const noor = await owner(s, "a", "sub-noor", "noor@plan.example");
  w.routes.set("https://example.com/apple-touch-icon.png", () => new Response(null, { status: 302, headers: { location: "https://127.0.0.1/icon.png" } }));
  const r = await ask(s, noor, ["info@example.com"]);
  assert.equal(r.json.senders[0].image, null);
  assert.ok(w.asked.includes("https://example.com/apple-touch-icon.png"));
  assert.ok(!w.asked.some((u) => u.includes("127.0.0.1")));
  void DAY;
});

test("contacts Google refuses are tried again in a day, not on every lookup", async () => {
  const { s } = world();
  const noor = await owner(s, "a", "sub-noor", "noor@plan.example", CONTACTS);
  s.google.contacts = async function (access, kind) { this.contactCalls.push({ kind }); throw new (await import("../src/google.js")).GoogleRefused("contacts"); };
  await ask(s, noor, ["a@gmail.com"]);
  await ask(s, noor, ["b@gmail.com"]);
  await s.settle();
  assert.equal(s.google.contactCalls.length, 2);
  s.advance(TTL.contacts + 1);
  await ask(s, noor, ["c@gmail.com"]);
  await s.settle();
  assert.equal(s.google.contactCalls.length, 4);
});

test("a page of unclosed link tags is read once, not once per tag", () => {
  const page = "<link rel=icon href=a.png ".repeat(10_000);
  const started = performance.now();
  assert.equal(bestIconLink(page, "https://x.example.net/"), null);
  assert.ok(performance.now() - started < 200, `took ${Math.round(performance.now() - started)} ms`);
  assert.equal(bestIconLink(`<head><link rel="apple-touch-icon" title="a>b" href="/t.png"></head>`, "https://x.example.net/"), "https://x.example.net/t.png");
});

test("a tall SVG is not drawn: a logo is square, at most twice as tall as wide", async () => {
  const { nodeSvgRasterizer } = await import("../src/svg-raster.js");
  const raster = await nodeSvgRasterizer();
  await assert.rejects(raster(`<svg xmlns="http://www.w3.org/2000/svg" width="1" height="100000"><rect width="1" height="100000"/></svg>`, 128));
  const png = await raster(`<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><rect width="10" height="10"/></svg>`, 128);
  assert.ok(png.length > 0);
});


test("a refresh keeps the first photo per normalized address and source across provider pages", async () => {
  const { s } = world();
  const who = await owner(s, "proof", "fixture-sub", "owner@plan.example", CONTACTS);
  const { createVault } = await import("../src/crypto.js");
  const images = senderImages(s.deps, createVault(s.deps.config.tokenKey, s.deps.random));
  const email = value => ({ value, metadata: { source: { type: "PROFILE", id: "profile" } } });
  const photo = (type, name) => ({ url: "https://lh3.googleusercontent.com/" + name,
    metadata: { source: { type, id: "profile" } } });
  const earlier = { emailAddresses: [email("Guest@plan.example"), email("guest@plan.example")],
    photos: [photo("CONTACT", "private"), photo("PROFILE", "public")] };
  const later = { emailAddresses: [email("guest@plan.example")], photos: [photo("CONTACT", "other")] };
  const empty = { emailAddresses: [email("empty@plan.example")], photos: [{ ...photo("CONTACT", "default"), default: true }] };
  s.google.contacts = async (_token, kind, page) => kind === "connections" && !page
    ? { people: [earlier, empty], next: "next" } : { people: [later] };
  await images.syncContacts(who.account.id);
  const hash = await sha256Hex("guest@plan.example");
  const rows = await s.db.all("SELECT address_hash,source,photo_url FROM sender_contacts ORDER BY source");
  assert.deepEqual(rows.map(row => [row.address_hash, row.source, row.photo_url]), [
    [hash, "contact", earlier.photos[0].url],
    [hash, "profile", earlier.photos[1].url],
  ]);
});

test("a Contacts refresh finishing after disconnection cannot commit its source mappings", async () => {
  const {s}=world();
  const who=await owner(s,"granted","grant-sub","user@plan.example",CONTACTS);
  const {createVault}=await import("../src/crypto.js");
  const images=senderImages(s.deps,createVault(s.deps.config.tokenKey,s.deps.random));
  let started, resume;
  const waiting=new Promise(resolve=>{started=resolve;});
  const allowed=new Promise(resolve=>{resume=resolve;});
  s.google.contacts=async()=>{started();await allowed;return {people:[{emailAddresses:[{value:"fixture@plan.example"}],
    photos:[{url:"https://lh3.googleusercontent.com/fixture",metadata:{source:{type:"CONTACT"}}}]}]};};
  const reading=images.syncContacts(who.account.id);
  await waiting;
  try {assert.equal((await s.call("DELETE","/v1/google",{session:who.session,body:{email:"user@plan.example"}})).status,204);}
  finally {resume();}
  await reading;
  assert.equal(await s.count("sender_contacts"),0);
  assert.equal(await s.count("sender_contact_syncs"),0);
});

test("a provider refusal retires another Contacts import already reading the same grant", async () => {
  const {s}=world();
  const who=await owner(s,"grant","grant-sub","noor@plan.example",MAIL+" https://www.googleapis.com/auth/contacts.readonly");
  const {createVault}=await import("../src/crypto.js");
  const {GoogleRefused}=await import("../src/google.js");
  const images=senderImages(s.deps,createVault(s.deps.config.tokenKey,s.deps.random));
  const started=Promise.withResolvers(), finish=Promise.withResolvers();
  let reads=0;
  s.google.contacts=async()=>{
    if (++reads>1) throw new GoogleRefused("contacts");
    started.resolve(); await finish.promise;
    return {people:[{emailAddresses:[{value:"contact@plan.example"}],photos:[
      {url:"https://lh3.googleusercontent.com/fixture",metadata:{source:{type:"CONTACT"}}}]}]};
  };
  const prior=images.syncContacts(who.account.id);
  await started.promise;
  try { await images.syncContacts(who.account.id); } finally { finish.resolve(); }
  await prior;
  await images.syncContacts(who.account.id);
  assert.equal(reads,2);
  assert.equal(await s.count("sender_contacts"),0);
});

test("sender expiry collects shared bytes after the last reference and retries failed deletions",async()=>{
  const {s,w}=world(), who=await owner(s,"a","sender-sub","user@plan.example");
  const address="fixture@gmail.com", hash=await sha256Hex(address);
  w.routes.set(`https://gravatar.com/avatar/${hash}?d=404&s=128`,w.image(png()));
  const image=(await ask(s,who,[address])).json.senders[0].image;
  const {object_key}=await s.db.first("SELECT object_key FROM sender_objects WHERE image=?",image);
  s.advance(TTL.found+1);
  const remove=s.deps.blobs.delete;
  s.deps.blobs.delete=async()=>{throw new Error("temporarily unavailable");};
  await assert.rejects(sweepSenderImages(s.deps),/temporarily unavailable/);
  assert.equal(await s.count("sender_object_trash"),1);
  s.deps.blobs.delete=remove;
  const refreshed=(await ask(s,who,[address])).json.senders[0].image;
  await sweepSenderImages(s.deps);
  assert.equal(refreshed,image);
  assert.equal(await s.deps.blobs.head(object_key),null);
  assert.equal((await imageOf(s,who,image)).status,200);
});

test("retiring a Contacts grant can finish after reconnect without deleting the new private copy",async()=>{
  const {s,w}=world(), ownerSession=await owner(s,"a","photo-sub","noor@plan.example",CONTACTS);
  const photo="https://lh3.googleusercontent.com/contact", address="contact@plan.example";
  w.routes.set(photo+"?sz=128",w.image(png(128,128,"private")));
  s.google.contactBook.connections=[{emailAddresses:[{value:address}],photos:[{url:photo,metadata:{source:{type:"CONTACT"}}}]}];
  const digest=(await ask(s,ownerSession,[address])).json.senders[0].image;
  const account=ownerSession.account.id;
  const physical=()=>s.db.first("SELECT object_key FROM sender_private_objects WHERE account_id=? AND image=?",account,digest);
  const old=(await physical()).object_key;
  await s.db.run("UPDATE google_links SET scopes=? WHERE sub='photo-sub'",MAIL);
  assert.equal((await imageOf(s,ownerSession,digest)).status,404);
  const remove=s.deps.blobs.delete;
  s.deps.blobs.delete=async()=>{throw new Error("storage offline");};
  try {await assert.rejects(sweepSenderImages(s.deps),/storage offline/);}
  finally {s.deps.blobs.delete=remove;}
  await s.db.run("UPDATE google_links SET scopes=? WHERE sub='photo-sub'",CONTACTS);
  assert.equal((await ask(s,ownerSession,[address])).json.senders[0].image,digest);
  assert.notEqual((await physical()).object_key,old);
  await sweepSenderImages(s.deps);
  assert.equal(await s.deps.blobs.head(old),null);
  assert.equal((await imageOf(s,ownerSession,digest)).status,200);
  assert.equal(await s.count("sender_retired_grants"),0);
});

test("sender maintenance pages and reference checks use their SQLite indexes",async()=>{
  const {s}=world();
  const seen=[];
  const explain=async(sql,params)=>{
    if (/SELECT object_key FROM sender_(?:private_)?objects WHERE object_key>|DELETE FROM sender_(?:images|objects|private_objects) WHERE/.test(sql)) {
      const rows=await s.db.all("EXPLAIN QUERY PLAN "+sql,...params);
      seen.push(...rows.map(r=>r.detail));
    }
  };
  const db={...s.db,
    async all(sql,...args){await explain(sql,args);return s.db.all(sql,...args);},
    async run(sql,...args){await explain(sql,args);return s.db.run(sql,...args);},
    async batch(list){for(const op of list) await explain(op.sql,op.params??[]);return s.db.batch(list);},
  };
  await sweepSenderImages({...s.deps,db});
  for(const index of ["sender_images_expiry","sender_images_image","sender_contacts_image"]) {
    assert.ok(seen.some(row=>row.includes(index)),index);
  }
  assert.ok(seen.some(row=>row.includes("sender_private_objects") && row.includes("object_key>?")));
});

test("an address his mail never came from is never looked up: no DNS, no fetch; a kept image is still served", async () => {
  const { s, w } = world();
  const noor = await owner(s, "a", "sub-noor", "noor@plan.example");
  const sam = await owner(s, "b", "sub-sam", "sam@plan.example");
  w.dns.set("_dmarc.collab.example", ["v=DMARC1; p=reject"]);
  w.routes.set("https://collab.example/apple-touch-icon.png", w.image(png(180, 180, "icon")));
  const before = w.asked.length;
  const r = await ask(s, noor, ["noreply@collab.example", "x@collab.example"], { known: false });
  assert.equal(r.status, 200);
  assert.deepEqual(r.json.senders.map((x) => x.image), [null, null]);
  assert.equal(w.asked.length, before, "zero outbound requests for senders his mailbox never held");
  assert.equal(await s.db.first("SELECT COUNT(*) AS n FROM sender_images").then((x) => x.n), 0, "and nothing is remembered for them");

  const hash = await sha256Hex("ann@gmail.com");
  w.routes.set(`https://gravatar.com/avatar/${hash}?d=404&s=128`, w.image(png(128, 128, "ann")));
  const unseen = await ask(s, noor, ["ann@gmail.com"], { known: false });
  assert.equal(unseen.json.senders[0].image, null);
  assert.equal(w.asked.length, before);
  const seen = await ask(s, noor, ["ann@gmail.com"]);
  assert.ok(seen.json.senders[0].image);
  assert.ok(w.asked.length > before);

  const asked = w.asked.length;
  const theirs = await ask(s, sam, ["ann@gmail.com"], { known: false });
  assert.equal(theirs.json.senders[0].image, seen.json.senders[0].image);
  assert.equal(w.asked.length, asked);
  s.advance(TTL.found + DAY);
  assert.equal((await ask(s, sam, ["ann@gmail.com"], { known: false })).json.senders[0].image, seen.json.senders[0].image);
  assert.equal(w.asked.length, asked);
});

test("the mailbox notes each stored message's sender, and stored mail from before is read once for it", async () => {
  const { s, w } = world();
  const noor = await owner(s, "a", "sub-noor", "noor@plan.example");
  const gmail = fakeGmail();
  Object.assign(s.google, { mailRead: gmail.mailRead, mailMessage: gmail.mailMessage, mailMutation: gmail.mailMutation });
  s.deps.sleep = async (ms) => s.advance(ms);
  const hash = await sha256Hex("ann@gmail.com");
  w.routes.set(`https://gravatar.com/avatar/${hash}?d=404&s=128`, w.image(png(128, 128, "ann")));
  gmail.add("m1");
  gmail.messages.get("m1").from = "Ann <Ann@Gmail.com>";
  assert.equal((await s.call("POST", "/v1/mail/feed", { session: noor.session, body: { email: noor.email, limit: 100 } })).status, 200);
  const mailbox = s.mailboxes.get(noor.sub);
  for (let i = 0; i < 50 && ((await mailbox.status()).counts.cached < 1 || !(await mailbox.status()).complete); i++) {
    await s.mailboxes.due();
    const wakes = Object.values(s.mailboxes.wakes()).filter((x) => x !== null);
    if (wakes.length && Math.min(...wakes) > s.now()) s.advance(Math.min(...wakes) - s.now());
  }
  assert.deepEqual(await mailbox.knownSenders([hash, await sha256Hex("bo@gmail.com")]), [hash]);
  const r = await ask(s, noor, ["ann@gmail.com"], { known: false });
  assert.ok(r.json.senders[0].image, "a sender from his own mail is looked up");

  const file = new DatabaseSync(join(s.dir, "mailboxes", `${await sha256Hex(noor.sub)}.sqlite`));
  file.exec("DELETE FROM sender_seen; DELETE FROM meta WHERE key = 'sender_backfill'");
  file.close();
  assert.deepEqual(await mailbox.knownSenders([hash]), []);
  const reads = gmail.reads("message");
  await mailbox.arm(s.now());
  await s.mailboxes.due();
  assert.deepEqual(await mailbox.knownSenders([hash]), [hash]);
  assert.equal(gmail.reads("message"), reads, "no Gmail read for the backfill");
});

test("query plans: seen senders by key, the backfill by rowid, an account's mailboxes by index", async () => {
  const { s } = world();
  const port = sqlitePort(new DatabaseSync(":memory:"));
  box.migrate(port);
  const plan = (sql, ...args) => port.exec(`EXPLAIN QUERY PLAN ${sql}`, ...args).map((r) => r.detail).join("\n");
  const hashes = ["a".repeat(64), "b".repeat(64)];
  assert.match(plan("SELECT hash FROM sender_seen WHERE hash IN (?,?)", ...hashes), /SEARCH sender_seen USING PRIMARY KEY \(hash=\?\)/);
  box.noteSender(port, hashes[0], 1);
  assert.deepEqual(box.seenSenders(port, hashes), [hashes[0]]);
  assert.match(plan("SELECT rowid AS r, id FROM msg WHERE rowid > ? AND cached > 0 AND gone = 0 ORDER BY rowid LIMIT ?", 0, 50), /SEARCH msg USING INTEGER PRIMARY KEY \(rowid>\?\)/);
  const d1 = (await s.db.all("EXPLAIN QUERY PLAN SELECT google_sub FROM mail_mailboxes WHERE account_id = ?", "x")).map((r) => r.detail).join("\n");
  assert.match(d1, /USING INDEX mail_mailboxes_account/);
});

function fakeHttpsTransport(handler) {
  const calls = [];
  const request = (url, options, onResponse) => {
    calls.push({ url: String(url), options });
    const req = new EventEmitter();
    req.end = () => {
      queueMicrotask(() => {
        const answer = handler(String(url), options);
        if (!answer) {
          req.emit("error", new Error("unexpected request"));
          return;
        }
        const stream = Readable.from(answer.body ? [Buffer.from(answer.body)] : []);
        stream.statusCode = answer.status ?? 200;
        stream.rawHeaders = Object.entries(answer.headers ?? {}).flat();
        onResponse(stream);
      });
    };
    return req;
  };
  return { calls, request };
}

test("isGlobalIp allows public IPv4/IPv6 and rejects loopback, private, link-local, CGNAT, unspecified, multicast, and IPv4-mapped ranges", () => {
  for (const good of ["93.184.216.34", "1.1.1.1", "8.8.8.8", "2606:4700:4700::1111", "2001:4860:4860::8888"]) {
    assert.equal(isGlobalIp(good), true, good);
  }
  for (const bad of [
    "127.0.0.1", "127.255.255.254", "10.0.0.1", "172.16.0.1", "172.31.255.255", "192.168.1.1",
    "169.254.169.254", "100.64.0.1", "100.127.255.254", "0.0.0.0", "0.1.2.3",
    "224.0.0.1", "240.0.0.1", "255.255.255.255",
    "::1", "::", "fc00::1", "fd12:3456::1", "fe80::1", "fe80::1%eth0", "ff02::1",
    "::ffff:127.0.0.1", "::ffff:93.184.216.34", "::ffff:7f00:1", "2001:db8::1", "not-an-ip", "",
  ]) {
    assert.equal(isGlobalIp(bad), false, bad);
  }
});

test("safeOutbound rejects non-global DNS answers, dual-stack mixes, and lookup errors before connecting, and pins validated IPs", async () => {
  const blocked = [
    ["loopback-v4.net", [{ address: "127.0.0.1", family: 4 }]],
    ["metadata.net", [{ address: "169.254.169.254", family: 4 }]],
    ["private-10.net", [{ address: "10.0.0.1", family: 4 }]],
    ["loopback-v6.net", [{ address: "::1", family: 6 }]],
    ["mapped-v6.net", [{ address: "::ffff:127.0.0.1", family: 6 }]],
    ["dual-stack-mixed.net", [{ address: "93.184.216.34", family: 4 }, { address: "10.0.0.1", family: 4 }]],
  ];
  const dnsMap = new Map(blocked);
  const transport = fakeHttpsTransport(() => ({ status: 200, body: "ok" }));
  const outbound = createSafeOutbound({
    lookup: async (host) => {
      if (host === "dns-fail.net") throw new Error("ENOTFOUND secret-internal-resolver 10.0.0.53");
      return dnsMap.get(host) ?? [];
    },
    request: transport.request,
  });

  for (const [host] of blocked) {
    await assert.rejects(outbound(`https://${host}/apple-touch-icon.png`), /outbound: address blocked/);
  }
  await assert.rejects(outbound("https://dns-fail.net/apple-touch-icon.png"), (error) => {
    assert.equal(error.message, "outbound: dns lookup failed");
    assert.ok(!error.message.includes("secret-internal-resolver"));
    assert.ok(!error.message.includes("10.0.0.53"));
    return true;
  });
  assert.equal(transport.calls.length, 0, "no socket request is issued when DNS validation fails");

  let lookupCalls = 0;
  const pinnedOutbound = createSafeOutbound({
    lookup: async () => {
      lookupCalls += 1;
      return [{ address: "93.184.216.34", family: 4 }, { address: "2606:4700:4700::1111", family: 6 }];
    },
    request: transport.request,
  });
  const res = await pinnedOutbound("https://public-brand.net/logo.png", { headers: { accept: "image/*" } });
  assert.equal(res.status, 200);
  assert.equal(await res.text(), "ok");
  assert.equal(lookupCalls, 1);
  assert.equal(transport.calls.length, 1);
  const { options } = transport.calls[0];
  assert.equal(options.servername, "public-brand.net");
  assert.equal(options.agent, false);

  const allResolved = await new Promise((resolve, reject) => {
    options.lookup("public-brand.net", { all: true }, (err, list) => (err ? reject(err) : resolve(list)));
  });
  assert.deepEqual(allResolved, [
    { address: "93.184.216.34", family: 4 },
    { address: "2606:4700:4700::1111", family: 6 },
  ]);
  const singleResolved = await new Promise((resolve, reject) => {
    options.lookup("public-brand.net", { family: 6 }, (err, address, family) => (err ? reject(err) : resolve({ address, family })));
  });
  assert.deepEqual(singleResolved, { address: "2606:4700:4700::1111", family: 6 });
  assert.equal(lookupCalls, 1, "pinned lookup callback never re-queries DNS");
});

test("POST /v1/mail/senders rejects direct fetches and 302 redirects resolving to non-global IPs before any socket connects", async () => {
  const blockedTargets = [
    ["probe-loopback.net", "127.0.0.1", 4],
    ["probe-linklocal.net", "169.254.169.254", 4],
    ["probe-private.net", "10.0.0.1", 4],
    ["probe-loopback6.net", "::1", 6],
    ["probe-mapped6.net", "::ffff:127.0.0.1", 6],
  ];
  const dnsMap = new Map([
    ["cloudflare-dns.com", [{ address: "1.1.1.1", family: 4 }]],
    ["redir-public.net", [{ address: "93.184.216.34", family: 4 }]],
    ["public-cdn.net", [{ address: "93.184.216.35", family: 4 }]],
  ]);
  for (const [host, address, family] of blockedTargets) {
    dnsMap.set(host, [{ address, family }]);
    dnsMap.set(`redir-${host}`, [{ address: "93.184.216.34", family: 4 }]);
  }

  const iconBytes = png(128, 128, "public");
  const transport = fakeHttpsTransport((url) => {
    const u = new URL(url);
    if (u.hostname === "cloudflare-dns.com") {
      return { status: 200, headers: { "content-type": "application/dns-json" }, body: JSON.stringify({ Status: 3 }) };
    }
    if (u.hostname === "redir-public.net" && u.pathname === "/apple-touch-icon.png") {
      return { status: 302, headers: { location: "https://public-cdn.net/icon.png" } };
    }
    if (u.hostname === "public-cdn.net" && u.pathname === "/icon.png") {
      return { status: 200, headers: { "content-type": "image/png" }, body: iconBytes };
    }
    for (const [host] of blockedTargets) {
      if (u.hostname === `redir-${host}` && u.pathname === "/apple-touch-icon.png") {
        return { status: 302, headers: { location: `https://${host}/secret.png` } };
      }
    }
    return { status: 200, headers: { "content-type": "image/png" }, body: iconBytes };
  });

  const outbound = createSafeOutbound({
    lookup: async (host) => dnsMap.get(host) ?? [],
    request: transport.request,
  });
  const s = setup({ deps: { outbound, senderAnswerWithin: 1_000 } });
  const noor = await owner(s, "a", "sub-noor", "noor@plan.example");

  const directAddresses = blockedTargets.map(([host]) => `noreply@${host}`);
  const direct = await ask(s, noor, directAddresses);
  assert.equal(direct.status, 200);
  assert.deepEqual(direct.json.senders.map((x) => x.image), blockedTargets.map(() => null));

  const redirectAddresses = blockedTargets.map(([host]) => `noreply@redir-${host}`);
  const redirected = await ask(s, noor, redirectAddresses);
  assert.equal(redirected.status, 200);
  assert.deepEqual(redirected.json.senders.map((x) => x.image), blockedTargets.map(() => null));

  const contactedHosts = new Set(transport.calls.map((c) => new URL(c.url).hostname));
  for (const [host] of blockedTargets) {
    assert.ok(!contactedHosts.has(host), `blocked host ${host} must never receive a socket connection`);
    assert.ok(contactedHosts.has(`redir-${host}`), `public redirector redir-${host} was reached before blocking hop`);
  }

  const ok = await ask(s, noor, ["noreply@redir-public.net"]);
  assert.equal(ok.status, 200);
  assert.ok(ok.json.senders[0].image, "public 302 redirect still resolves normally");
});

test("aborting an outbound request interrupts a pending DNS lookup", async () => {
  const controller = new AbortController();
  let finish;
  let requested = false;
  const outbound = createSafeOutbound({
    lookup: () => new Promise(resolve => { finish = resolve; }),
    request: () => { requested = true; },
  });
  const result = outbound("https://plan.example/", { signal: controller.signal });
  controller.abort();
  try {
    await assert.rejects(Promise.race([result, new Promise(resolve => setImmediate(resolve))]), /aborted/);
  } finally {
    finish([{ address: "8.8.8.8", family: 4 }]);
    await result.catch(() => {});
  }
  assert.equal(requested, false);
});

test("contactLinks and syncContacts batch D1 queries to one query each for multi-account users and use indexes", async () => {
  const { s } = world();
  const primary = await owner(s, "c1", "sub-one", "one@plan.example", CONTACTS);
  for (const [code, sub, email] of [
    ["c2", "sub-two", "two@plan.example"],
    ["c3", "sub-three", "three@plan.example"],
  ]) {
    s.google.person(code, sub, email, `refresh-${sub}`, { scopes: CONTACTS });
    assert.equal((await s.signIn(code, device(`device-${sub}`), primary.session)).status, 200);
  }
  const { createVault } = await import("../src/crypto.js");
  const googleLinksQueries = [];
  const syncQueries = [];
  const origAll = s.db.all.bind(s.db);
  const origFirst = s.db.first.bind(s.db);
  const record = (sql) => {
    if (/FROM google_links\b/i.test(sql) && !/EXISTS/i.test(sql)) googleLinksQueries.push(sql);
    if (/SELECT.*FROM sender_contact_syncs\b/i.test(sql)) syncQueries.push(sql);
  };
  const db = {
    ...s.db,
    all(sql, ...args) { record(sql); return origAll(sql, ...args); },
    first(sql, ...args) { record(sql); return origFirst(sql, ...args); },
  };
  const images = senderImages({ ...s.deps, db }, createVault(s.deps.config.tokenKey, s.deps.random));
  await images.syncContacts(primary.account.id);
  assert.equal(googleLinksQueries.length, 1);
  assert.equal(syncQueries.length, 1);

  const linkPlan = (await s.db.all(
    "EXPLAIN QUERY PLAN SELECT sub, refresh_token, scopes, contact_epoch FROM google_links WHERE account_id = ? AND status = 'ok' AND refresh_token IS NOT NULL",
    primary.account.id,
  )).map((r) => r.detail).join("\n");
  assert.match(linkPlan, /USING INDEX google_links_account/);

  const syncPlan = (await s.db.all(
    "EXPLAIN QUERY PLAN SELECT google_sub, synced_at FROM sender_contact_syncs WHERE account_id = ?",
    primary.account.id,
  )).map((r) => r.detail).join("\n");
  assert.match(syncPlan, /SEARCH sender_contact_syncs USING .*INDEX.*\(account_id=\?\)/);
});

test("syncContacts runs linked accounts and People API kinds concurrently with connections-first precedence and per-account error isolation", async () => {
  const { s } = world();
  const primary = await owner(s, "c1", "sub-one", "one@plan.example", CONTACTS);
  for (const [code, sub, email] of [
    ["c2", "sub-two", "two@plan.example"],
    ["c3", "sub-three", "three@plan.example"],
  ]) {
    s.google.person(code, sub, email, `refresh-${sub}`, { scopes: CONTACTS });
    assert.equal((await s.signIn(code, device(`device-${sub}`), primary.session)).status, 200);
  }
  const { createVault } = await import("../src/crypto.js");
  const { GoogleRefused } = await import("../src/google.js");
  const images = senderImages(s.deps, createVault(s.deps.config.tokenKey, s.deps.random));

  let inFlight = 0;
  let peak = 0;
  const bothKinds = new Map();
  let releaseAll;
  const barrier = new Promise((resolve) => { releaseAll = resolve; });

  s.google.contacts = async (access, kind) => {
    inFlight++;
    peak = Math.max(peak, inFlight);
    const seen = bothKinds.get(access) ?? new Set();
    seen.add(kind);
    bothKinds.set(access, seen);
    if (peak >= 6) releaseAll();
    try {
      await Promise.race([barrier, new Promise((resolve) => setTimeout(resolve, 100))]);
      if (access === "access-refresh-sub-two") throw new GoogleRefused("contacts");
      if (kind === "connections") {
        await new Promise((resolve) => setTimeout(resolve, 25));
        return {
          people: [{
            emailAddresses: [{ value: "shared@plan.example" }],
            photos: [{ url: `https://lh3.googleusercontent.com/conn-${access}`, metadata: { source: { type: "CONTACT" } } }],
          }],
          next: null,
        };
      }
      return {
        people: [{
          emailAddresses: [{ value: "shared@plan.example" }],
          photos: [{ url: `https://lh3.googleusercontent.com/other-${access}`, metadata: { source: { type: "CONTACT" } } }],
        }],
        next: null,
      };
    } finally {
      inFlight--;
    }
  };

  await images.syncContacts(primary.account.id);
  assert.ok(peak > 1, `expected concurrent People API calls, got peak ${peak}`);
  assert.equal(peak, 6);

  const hash = await sha256Hex("shared@plan.example");
  const rows = await s.db.all(
    "SELECT google_sub, photo_url FROM sender_contacts WHERE account_id = ? AND address_hash = ? ORDER BY google_sub",
    primary.account.id, hash,
  );
  assert.deepEqual(rows.map((r) => [r.google_sub, r.photo_url]), [
    ["sub-one", "https://lh3.googleusercontent.com/conn-access-refresh-sub-one"],
    ["sub-three", "https://lh3.googleusercontent.com/conn-access-refresh-sub-three"],
  ]);
});

test("knownSenders fans out mailbox RPCs concurrently, overlaps with D1 reads in answer, and isolates single-mailbox failures", async () => {
  const { s, w } = world();
  const primary = await owner(s, "c1", "sub-one", "one@plan.example");
  for (const [code, sub, email] of [
    ["c2", "sub-two", "two@plan.example"],
    ["c3", "sub-three", "three@plan.example"],
  ]) {
    s.google.person(code, sub, email, `refresh-${sub}`, { scopes: MAIL });
    assert.equal((await s.signIn(code, device(`device-${sub}`), primary.session)).status, 200);
  }
  const h2 = await sha256Hex("from-two@gmail.com");
  const h3 = await sha256Hex("from-three@gmail.com");
  w.routes.set(`https://gravatar.com/avatar/${h2}?d=404&s=128`, w.image(png(128, 128, "two")));
  w.routes.set(`https://gravatar.com/avatar/${h3}?d=404&s=128`, w.image(png(128, 128, "three")));

  for (const [sub, email] of [
    ["sub-one", "one@plan.example"],
    ["sub-two", "two@plan.example"],
    ["sub-three", "three@plan.example"],
  ]) {
    await s.mailboxes.get(sub).ensure({ sub, email, account: primary.account.id });
  }
  await mailFrom(s, { sub: "sub-two", email: "two@plan.example", account: primary.account }, ["from-two@gmail.com"]);
  await mailFrom(s, { sub: "sub-three", email: "three@plan.example", account: primary.account }, ["from-three@gmail.com"]);
  await s.db.run("INSERT INTO sender_contact_syncs (account_id, google_sub, synced_at) VALUES (?, ?, ?)", primary.account.id, "sub-one", s.now());

  let boxInFlight = 0;
  let boxPeak = 0;
  let overlapInFlight = 0;
  let overlapPeak = 0;
  let releaseBoxes;
  const boxBarrier = new Promise((resolve) => { releaseBoxes = resolve; });

  const origAll = s.db.all.bind(s.db);
  s.db.all = async (sql, ...args) => {
    const isAnswerRead = /FROM sender_contacts\b|FROM sender_images\b/.test(sql);
    if (isAnswerRead) {
      overlapInFlight++;
      overlapPeak = Math.max(overlapPeak, overlapInFlight);
    }
    try {
      if (isAnswerRead) await new Promise((resolve) => setTimeout(resolve, 25));
      return await origAll(sql, ...args);
    } finally {
      if (isAnswerRead) overlapInFlight--;
    }
  };

  const origGet = s.mailboxes.get.bind(s.mailboxes);
  s.mailboxes.get = (sub) => {
    const target = origGet(sub);
    return new Proxy(target, {
      get(obj, prop, receiver) {
        if (prop === "knownSenders") {
          return async (hashes) => {
            boxInFlight++;
            boxPeak = Math.max(boxPeak, boxInFlight);
            overlapInFlight++;
            overlapPeak = Math.max(overlapPeak, overlapInFlight);
            if (boxPeak >= 3) releaseBoxes();
            try {
              await Promise.race([boxBarrier, new Promise((resolve) => setTimeout(resolve, 100))]);
              if (sub === "sub-one") throw new Error("mailbox offline");
              return await obj.knownSenders(hashes);
            } finally {
              boxInFlight--;
              overlapInFlight--;
            }
          };
        }
        return Reflect.get(obj, prop, receiver);
      },
    });
  };

  const response = await s.call("POST", "/v1/mail/senders", {
    session: primary.session,
    body: { addresses: ["from-two@gmail.com", "from-three@gmail.com"] },
  });
  await s.settle();
  assert.equal(response.status, 200);
  assert.equal(boxPeak, 3);
  assert.ok(overlapPeak > 3, `expected D1 reads and mailbox RPCs to overlap, got peak ${overlapPeak}`);
  assert.equal(response.json.senders[0].image, await sha256Hex(png(128, 128, "two")));
  assert.equal(response.json.senders[1].image, await sha256Hex(png(128, 128, "three")));
});
