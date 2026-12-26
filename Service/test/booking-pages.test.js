import { test } from "node:test";
import assert from "node:assert/strict";
import vm from "node:vm";
import { gzipSync } from "node:zlib";
import { readFileSync } from "node:fs";
import * as pages from "../src/booking/pages/index.js";
import { jsonData } from "../src/booking/pages/index.js";
import { ICON, LOGO } from "../src/booking/pages/brand.gen.js";
import { kit } from "../src/booking/pages/kit.js";
import { SCRIPTS, HEAD, KIT, SOURCE } from "../src/booking/pages/scripts.gen.js";
import { codePart, confirmedPart, core } from "../src/booking/pages/client.js";
import { sources } from "../src/booking/pages/sources.js";
import { hashOf } from "../tools/build-book-scripts.mjs";
import { CSS } from "../src/booking/pages/style.js";

const K = kit();
const gz = (s) => gzipSync(s, { level: 9 }).length;

test("the booking favicon and footer use the same centered vector", () => {
  const prefix = "data:image/svg+xml,";
  assert.ok(ICON.startsWith(prefix));
  assert.equal(decodeURIComponent(ICON.slice(prefix.length)), LOGO);
  assert.match(LOGO, /id="pupils" transform="translate\(0 0\)"/);
});
const MIN = 60000;
const NY = "America/New_York";
const MEET = { id: "meet", kind: "meet", label: "Google Meet" };
const PHONE = { id: "phone", kind: "phone_host_calls", label: "Phone call" };
const ROOM = { id: "addr", kind: "in_person", label: "In person", address: "61 Wythe Ave, Brooklyn" };
const host = { handle: "noor", name: "Noor Haddad", photoUrl: null };
const type = (extra = {}) => ({ slug: "intro", title: "Intro call", minutes: 30, places: [MEET], hostZone: NY, nextSlot: null, ...extra });
const slot = (iso, minutes = 30) => ({ start: new Date(iso).toISOString(), end: new Date(Date.parse(iso) + minutes * MIN).toISOString() });

function nineToFive(from = Date.UTC(2030, 9, 21), days = 30) {
  const out = [];
  for (let n = 0; n < days; n++) {
    const k = K.step(K.key(from, NY), n), [y, m, d] = k.split("-").map(Number);
    const wd = new Date(Date.UTC(y, m - 1, d, 12)).getUTCDay();
    if (wd === 0 || wd === 6) continue;
    for (let w = 540; w < 1020; w += 30) {
      const guess = Date.UTC(y, m - 1, d, 0, w);
      const t = guess - K.offset(guess - K.offset(guess, NY) * MIN, NY) * MIN;
      out.push(slot(new Date(t).toISOString()));
    }
  }
  return out;
}
const SLOTS = nineToFive();
const sam = { state: "remembered", name: "Sam Lee", email: "sam@example.com", phone: "+1 917 555 0142", zone: "Asia/Tokyo" };
const booking = (s = SLOTS[3], extra = {}) => ({ start: s.start, end: s.end, place: MEET, placeDetail: "https://meet.google.com/abc-defg-hij",
  manageUrl: "/m/9f2c4e.sig", icsUrl: "/b/9f2c4e.ics?sig=x", statusUrl: "/m/9f2c4e.sig/state", guestEmail: "sam@example.com", undoUntil: null,
  status: "confirmed", invite: "sent", meet: "ready", ...extra });

const SAMPLES = {
  profile: { host, zone: NY, locale: "en-US", guest: null, types: [type({ nextSlot: SLOTS[0] }), type({ slug: "deep", title: "Deep dive", minutes: 60, nextSlot: null })] },
  times: { host, type: type(), slots: SLOTS, guest: null, zone: NY, locale: "en-US", turnstileSiteKey: "1x00000000000000000000AA", connect: { url: "/b/connect?return=/noor/intro" }, busy: null, csrf: "c" },
  confirmed: { host, type: type(), booking: booking(), guest: sam, zone: "Asia/Tokyo" },
  manage: { host, type: type(), booking: booking(), slots: SLOTS, guest: sam, csrf: "c", zone: "Asia/Tokyo" },
  cancelled: { host, type: type(), booking: booking(), zone: NY },
  notTaking: { host },
  notFound: undefined,
  serverError: { retryUrl: "/noor/intro" },
  rateLimited: { retryUrl: "/noor/intro" },
  manageEnded: { host, type: type(), reason: "expired" },
  code: { email: "sam@example.com", csrf: "c", returnTo: "/noor/intro" },
  forget: { guest: sam, upcomingCount: 2, csrf: "c" },
};

const EXPECTED_STATUS = { notFound: 404, serverError: 500, rateLimited: 429 };

const scriptsOf = (html) => [...html.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/g)].map((m) => ({ attrs: m[1], body: m[2] }));

test("every page in CONTRACT.md renders, with its status and security headers", () => {
  const contract = readFileSync(new URL("../src/booking/CONTRACT.md", import.meta.url), "utf8");
  for (const name of [...contract.matchAll(/^\| `(\w+)\(/gm)].map((m) => m[1])) assert.equal(typeof pages[name], "function", `${name} is exported`);
  for (const [name, view] of Object.entries(SAMPLES)) {
    const r = pages[name](view);
    assert.equal(r.status, EXPECTED_STATUS[name] ?? 200, name);
    assert.match(r.html, /^<!doctype html><html lang="en(-[A-Z]{2})?"/, name);
    assert.match(r.html, /<\/body><\/html>$/, name);
    const h = r.headers;
    assert.equal(h["content-type"], "text/html; charset=utf-8");
    assert.equal(h["referrer-policy"], "no-referrer");
    assert.equal(h["x-content-type-options"], "nosniff");
    assert.match(h["content-security-policy"], /frame-ancestors 'none'/);
    assert.match(h["content-security-policy"], /default-src 'none'/);
    assert.match(h["content-security-policy"], /base-uri 'none'/);
  }
});

test("every script carries the response's nonce, and the nonce changes per response", () => {
  const seen = new Set();
  for (const [name, view] of Object.entries(SAMPLES)) {
    const r = pages[name](view);
    const nonce = /'nonce-([A-Za-z0-9+/]+)'/.exec(r.headers["content-security-policy"])?.[1];
    assert.ok(nonce && nonce.length >= 20, `${name} has a nonce`);
    assert.ok(!seen.has(nonce), "fresh per response");
    seen.add(nonce);
    for (const s of scriptsOf(r.html)) {
      if (/type="application\/json"/.test(s.attrs)) continue;
      assert.match(s.attrs, new RegExp(`nonce="${nonce.replace(/[+/]/g, "\\$&")}"`), `${name}: a script without the nonce`);
    }
  }
});

test("nothing is loaded from elsewhere except Turnstile", () => {
  for (const [name, view] of Object.entries(SAMPLES)) {
    const r = pages[name](view);
    const csp = r.headers["content-security-policy"];
    for (const host of csp.match(/https?:\/\/[^\s;]+/g) || []) assert.equal(host, "https://challenges.cloudflare.com", `${name} CSP`);
    for (const m of r.html.matchAll(/<(script|link|img|iframe|source|video|audio)\b[^>]*\b(src|href)="([^"]*)"/g)) {
      assert.ok(m[3].startsWith("/") || m[3].startsWith("data:"), `${name}: <${m[1]}> loads ${m[3]}`);
    }
    assert.ok(!/<img\b/.test(r.html), `${name} has no images`);
    assert.match(r.html, /<svg\b[^>]*viewBox="0 0 256 256"[^>]*aria-hidden="true"/, `${name}: the logo is inline`);
    assert.doesNotMatch(r.html, /<image\b/, `${name}: the logo uses vector shapes`);
  }
  for (const [name, src] of Object.entries(SCRIPTS)) {
    for (const url of src.match(/https?:\/\/[^"' ]+/g) || []) {
      assert.ok(url.startsWith("https://challenges.cloudflare.com/turnstile/") || url.startsWith("https://www.google.com/maps/") || url === "https://",
        `${name} script mentions ${url}`);
    }
  }
});

test("names, titles, notes and links from people are escaped everywhere", () => {
  const evil = "</script><script>alert(1)</script><img src=x onerror=alert(2)>\"'&";
  const views = {
    profile: { host: { handle: "x", name: evil }, types: [type({ title: evil, nextSlot: SLOTS[0] })], guest: { state: "verified", name: evil, email: "a@b.co", upcoming: [{ manageUrl: "javascript:alert(3)", hostName: evil, title: evil, start: SLOTS[1].start, end: SLOTS[1].end }] }, zone: NY },
    times: { ...SAMPLES.times, host: { handle: "x", name: evil }, type: type({ title: evil, places: [MEET, { id: evil, kind: "link", label: evil }] }), guest: { state: "remembered", name: evil, email: "a@b.co", phone: evil } },
    confirmed: { ...SAMPLES.confirmed, host: { name: evil }, type: type({ title: evil }), booking: booking(SLOTS[3], { placeDetail: "javascript:alert(4)", guestEmail: evil, place: { id: "l", kind: "link", label: evil } }) },
    manage: { ...SAMPLES.manage, host: { name: evil, handle: evil }, type: type({ title: evil }), booking: booking(SLOTS[3], { place: { id: "a", kind: "in_person", label: evil, address: evil }, placeDetail: evil, manageUrl: "/m/x\"><script>.sig" }) },
    cancelled: { host: { name: evil, handle: evil }, type: type({ title: evil, slug: evil }), booking: booking() },
    notTaking: { host: { name: evil } },
    serverError: { retryUrl: `javascript:alert(5)` },
    rateLimited: { retryUrl: `//evil.example/x` },
    manageEnded: { host: { name: evil, handle: evil }, type: type({ title: evil, slug: evil }), reason: "failed" },
    code: { email: evil, csrf: evil, returnTo: "//evil.example" },
    forget: { guest: { state: "verified", name: evil, email: evil }, upcomingCount: evil, csrf: evil },
  };
  for (const [name, view] of Object.entries(views)) {
    const { html } = pages[name](view);
    assert.ok(!html.includes("<script>alert"), `${name}: raw script`);
    assert.ok(!html.includes("<img src=x"), `${name}: raw img`);
    assert.ok(!/href="javascript:/i.test(html), `${name}: javascript: link`);
    assert.ok(!html.includes('"><script>'), `${name}: attribute breakout`);
    const scripts = scriptsOf(html);
    for (const s of scripts) assert.ok(!/<\/script|<!--/i.test(s.body), `${name}: a script body could end early`);
    const data = scripts.find((s) => /application\/json/.test(s.attrs));
    if (data) assert.doesNotThrow(() => JSON.parse(data.body), `${name}: data is JSON`);
  }
  assert.match(pages.code(views.code).html, /"ret":"\/"/);
  assert.equal(jsonData({ a: "</script><!--\u2028" }), '{"a":"\\u003c/script\\u003e\\u003c!--\\u2028"}');
});

test("times are rendered in the guest's zone, grouped by their own day, whatever the server's zone", () => {
  const before = process.env.TZ;
  try {
    for (const tz of ["UTC", "America/New_York", "Pacific/Chatham"]) {
      process.env.TZ = tz;
      const kt = pages.times({ ...SAMPLES.times, zone: "Asia/Kathmandu" }).html;
      assert.match(kt, /<h2 id="day">Mon, Oct 21<\/h2>/, tz);
      assert.match(kt, /data-s="1918818000000">6:45\u00a0pm</, tz);
      assert.match(kt, /<span data-zn>Kathmandu time<\/span>/, tz);
      assert.equal(K.offset(Date.UTC(2030, 9, 21), "Asia/Kathmandu"), 345);
      assert.equal(K.offset(Date.UTC(2030, 0, 15), "Pacific/Chatham"), 825);

      const tue = SLOTS.filter((s) => K.key(s.start, NY) === "2030-10-22");
      const days = K.days(tue.map((s) => Date.parse(s.start)), "Asia/Tokyo");
      assert.deepEqual(days.map((d) => [d.k, d.s.length]), [["2030-10-22", 4], ["2030-10-23", 12]], tz);
      const tokyo = pages.times({ ...SAMPLES.times, slots: tue, zone: "Asia/Tokyo" }).html;
      assert.match(tokyo, /<h2 id="day">Tue, Oct 22<\/h2>/);
      assert.match(tokyo, /class="t" data-s="\d+">10:00\u00a0pm</);
      assert.match(tokyo, /data-k="2030-10-23" aria-pressed="false" tabindex="-1">23<span class="sr"> October<\/span>/);

      const fri = SLOTS.find((s) => K.key(s.start, NY) === "2030-11-01"), mon = SLOTS.find((s) => K.key(s.start, NY) === "2030-11-04");
      assert.equal(fri.start, "2030-11-01T13:00:00.000Z");
      assert.equal(mon.start, "2030-11-04T14:00:00.000Z");
      assert.equal(K.time(fri.start, NY, "en-US"), "9:00\u00a0am");
      assert.equal(K.time(mon.start, NY, "en-US"), "9:00\u00a0am");
      assert.equal(K.time(fri.start, "Europe/London", "en-US"), "1:00\u00a0pm");
      assert.equal(K.time(mon.start, "Europe/London", "en-US"), "2:00\u00a0pm");
      const oct25 = SLOTS.find((s) => K.key(s.start, NY) === "2030-10-25"), oct28 = SLOTS.find((s) => K.key(s.start, NY) === "2030-10-28");
      assert.equal(K.time(oct25.start, "Europe/London", "en-US"), "2:00\u00a0pm");
      assert.equal(K.time(oct28.start, "Europe/London", "en-US"), "1:00\u00a0pm");
      const london = pages.times({ ...SAMPLES.times, slots: [fri, mon], zone: "Europe/London" }).html;
      assert.match(london, /data-s="1919768400000">1:00\u00a0pm</);

      assert.equal(K.step("2030-10-26", 1), "2030-10-27");
      assert.equal(K.step("2030-11-02", 2), "2030-11-04");
      assert.equal(K.dayName("2030-11-03", "en-US"), "Sun, Nov 3");
      const card = K.card({ booking: booking(fri), zone: "Asia/Tokyo", loc: "en-US", host, type: type() });
      assert.match(card, /<b>Fri, Nov 1, 10:00–10:30\u00a0pm<\/b><br>Tokyo time · 9:00\u00a0am for Noor</);
      const late = SLOTS.find((s) => s.start === "2030-11-01T20:30:00.000Z");
      assert.match(K.card({ booking: booking(late), zone: "Asia/Tokyo", loc: "en-US", host, type: type() }), /<b>Sat, Nov 2, 5:30–6:00\u00a0am<\/b><br>Tokyo time · Fri, Nov 1 4:30\u00a0pm for Noor</);
      assert.ok(!K.card({ booking: booking(fri), zone: "America/Toronto", loc: "en-US", host, type: type() }).includes(" for Noor"), "same offset, no second time");
    }
  } finally {
    if (before === undefined) delete process.env.TZ; else process.env.TZ = before;
  }
});

test("zone names: canonical, old aliases mapped, abbreviations refused, cities named", () => {
  assert.equal(K.zoneOk("Asia/Calcutta"), "Asia/Kolkata");
  assert.equal(K.zoneOk("Asia/Katmandu"), "Asia/Kathmandu");
  assert.equal(K.zoneOk("Etc/UTC"), "UTC");
  assert.equal(K.zoneOk("EST"), null);
  assert.equal(K.zoneOk("Mars/Olympus"), null);
  assert.equal(K.zoneName("America/New_York"), "New York time");
  assert.equal(K.zoneName("America/Argentina/Buenos_Aires"), "Buenos Aires time");
  assert.equal(K.zoneName("UTC"), "UTC");
  assert.equal(K.zoneName("Etc/GMT+5"), "GMT-5");
  assert.match(pages.times({ ...SAMPLES.times, zone: "PST" }).html, /data-z="America\/New_York"/);
});

test("the slots travel packed, the busy times of a connected guest are left out", () => {
  const starts = SLOTS.slice(0, 20).map((s) => Date.parse(s.start));
  assert.deepEqual(K.unpack(K.pack(starts)), starts);
  const r = pages.times({ ...SAMPLES.times, slots: SLOTS.slice(0, 4), busy: [{ start: SLOTS[1].start, end: SLOTS[2].end }] });
  const data = JSON.parse(scriptsOf(r.html).find((s) => /application\/json/.test(s.attrs)).body);
  assert.deepEqual(K.unpack(data.s), [Date.parse(SLOTS[0].start), Date.parse(SLOTS[3].start)]);
  assert.match(r.html, /Hiding your busy times/);
  assert.ok(!r.html.includes("Only times I&#39;m free"));
  assert.match(pages.times(SAMPLES.times).html, /href="\/b\/connect\?return=\/noor\/intro">Only times I'm free/);
});

test("what each page says and offers", () => {
  const times = pages.times({ ...SAMPLES.times, guest: { ...sam, state: "verified", upcoming: [{ manageUrl: "/m/a.b", hostName: "Ana Ruiz", title: "Review", start: SLOTS[2].start, end: SLOTS[2].end }] } }).html;
  assert.match(times, /Your next time: <time[^>]*>[^<]+<\/time> with Ana · <a class="lk" href="\/m\/a.b">Change<\/a>/);
  assert.match(times, /Booking as Sam · <button type="button" class="lk" id="notyou">not you\?<\/button>/);
  assert.match(times, /id="soon"[^>]*><span>Soonest<\/span><time/);
  assert.match(times, /autocomplete="name"/);
  assert.match(times, /autocomplete="email"/);
  assert.ok(!times.includes('autocomplete="tel"'), "no phone field without a phone place");
  assert.ok(!times.includes('name="place"'), "no place choice with one place");
  const several = pages.times({ ...SAMPLES.times, type: type({ places: [MEET, PHONE, ROOM] }) }).html;
  assert.match(several, /autocomplete="tel"/);
  assert.equal((several.match(/name="place"/g) || []).length, 3);
  assert.match(pages.times({ ...SAMPLES.times, slots: [] }).html, /<p class="none" id="none">No times open<\/p>/);

  const conf = pages.confirmed(SAMPLES.confirmed).html;
  assert.match(conf, /Booked/);
  assert.match(conf, /data-copy="https:\/\/meet.google.com\/abc-defg-hij">Copy/);
  assert.match(conf, /Invite sent to sam@example.com/);
  assert.match(conf, /href="\/b\/9f2c4e.ics\?sig=x">Add to calendar/);
  assert.match(conf, /href="\/m\/9f2c4e.sig#cancel">Cancel/);
  const held = pages.confirmed({ ...SAMPLES.confirmed, booking: booking(SLOTS[3], { invite: "held", undoUntil: new Date(Date.now() + 4000).toISOString() }) }).html;
  assert.match(held, /Sending invite to/);
  assert.match(held, /data-undo>Undo/);
  assert.match(pages.confirmed({ ...SAMPLES.confirmed, booking: booking(SLOTS[3], { place: PHONE, placeDetail: "+1 917 555 0142" }) }).html, /Noor calls you on \+1 917 555 0142/);
  assert.match(pages.confirmed({ ...SAMPLES.confirmed, booking: booking(SLOTS[3], { place: ROOM, placeDetail: ROOM.address }) }).html, /61 Wythe Ave, Brooklyn · <a href="https:\/\/www.google.com\/maps\/search\/\?api=1&amp;query=61%20Wythe/);

  const manage = pages.manage(SAMPLES.manage).html;
  assert.match(manage, /<span class="t cur" aria-current="true">[^<]+<span class="sr">, your time<\/span><\/span>/);
  assert.match(manage, /Your time/);
  assert.match(manage, /Reason \(optional\)/);
  assert.match(pages.notTaking(SAMPLES.notTaking).html, /Noor isn't taking bookings right now/);
  assert.match(pages.code(SAMPLES.code).html, /autocomplete="one-time-code" inputmode="numeric"/);
  assert.match(pages.forget(SAMPLES.forget).html, /Your 2 upcoming times stay on the hosts&#39; calendars. Reminders stop./);
  assert.match(pages.forget({ ...SAMPLES.forget, upcomingCount: 1 }).html, /Your upcoming time stays on the host&#39;s calendar./);
  for (const [name, view] of Object.entries(SAMPLES)) assert.ok(!/, never /i.test(pages[name](view).html.replace(/<script[\s\S]*?<\/script>/g, "")), name);
});

test("no page code parses a date-only string", () => {
  for (const f of ["kit.js", "client.js", "index.js"]) {
    const src = readFileSync(new URL(`../src/booking/pages/${f}`, import.meta.url), "utf8").replace(/\/\/.*$/gm, "");
    assert.ok(!/new Date\(\s*["'`]/.test(src), `${f}: new Date("…")`);
    assert.ok(!/Date\.parse\(\s*(k|key|day)\b/.test(src), `${f}: Date.parse of a day key`);
  }
});

test("the first load stays inside its budget", () => {
  const r = pages.times(SAMPLES.times);
  const markup = r.html.replace(/<script nonce[^>]*>[\s\S]*?<\/script>/g, "").replace(/<style>[\s\S]*?<\/style>/, "");
  assert.ok(gz(markup) <= 12000, `HTML ${gz(markup)}`);
  for (const [name, src] of Object.entries(SCRIPTS)) assert.ok(gz(src) <= 10000, `${name} script ${gz(src)}`);
  assert.ok(gz(CSS) <= 6000, `CSS ${gz(CSS)}`);
  assert.ok(HEAD.length < 400);
  const fonts = ["400", "700"].map((w) => readFileSync(new URL(`../public/book/fonts/IBMPlexMono-${w}.woff2`, import.meta.url)).length);
  assert.ok(fonts[0] + fonts[1] <= 50000, `fonts ${fonts}`);
  assert.equal((r.html.match(/rel="preload"/g) || []).length, 2, "the two fonts, preloaded");
});

test("the page scripts are esbuild's output of the current sources, and the kit in them gives what the server's gives", () => {
  assert.equal(SOURCE, hashOf(sources()), "pages/kit.js or pages/client.js changed: run node tools/build-book-scripts.mjs");
  for (const [name, src] of Object.entries(SCRIPTS)) assert.doesNotThrow(() => new vm.Script(src), name);
  const box = {};
  vm.runInNewContext(KIT, box);
  const small = box.__kit();
  const at = Date.parse("2030-11-03T06:30:00Z"), starts = SLOTS.map((s) => Date.parse(s.start));
  for (const z of ["America/New_York", "Asia/Kathmandu", "Pacific/Chatham", "Europe/London"]) {
    assert.equal(small.time(at, z, "en-US"), K.time(at, z, "en-US"));
    assert.equal(small.key(at, z), K.key(at, z));
    assert.equal(small.offset(at, z), K.offset(at, z));
    assert.equal(small.cal(K.days(starts, z), null, "en-US"), K.cal(K.days(starts, z), null, "en-US"));
  }
  assert.equal(small.card({ booking: booking(), zone: "Asia/Tokyo", loc: "en-US", host, type: type() }), K.card({ booking: booking(), zone: "Asia/Tokyo", loc: "en-US", host, type: type() }));
});

test("a time across the guest's midnight, the month grid and links", () => {
  const late = slot("2030-10-22T14:30:00.000Z");
  assert.equal(K.range(late.start, late.end, "Asia/Tokyo", "en-US"), "11:30 pm–12:00 am");
  assert.match(K.card({ booking: booking(late), zone: "Asia/Tokyo", loc: "en-US", host, type: type() }), /<b>Tue, Oct 22, 11:30 pm–12:00 am<\/b>/);
  assert.equal(K.range(SLOTS[0].start, SLOTS[0].end, NY, "en-US"), "9:00–9:30 am");

  const ds = K.days(SLOTS.map((s) => Date.parse(s.start)), NY);
  const us = K.cal(ds, ds[0].k, "en-US"), gb = K.cal(ds, ds[0].k, "en-GB");
  assert.match(us, /<div class="mh"><h3>October 2030<\/h3><button type="button" class="mn" disabled aria-label="Previous month">‹<\/button><button type="button" class="mn" data-m="2030-11" aria-label="Next month">›<\/button><\/div><div class="cg"><b aria-hidden="true">S<\/b><b aria-hidden="true">M<\/b>/);
  assert.match(gb, /<div class="cg"><b aria-hidden="true">M<\/b>/);
  assert.equal((us.match(/<h3>/g) || []).length, 1);
  assert.match(us, /data-k="2030-10-01" disabled>1<span class="sr"> October, no times<\/span>/);
  assert.match(us, /data-k="2030-10-21" aria-pressed="true">21<span class="sr"> October<\/span>/);
  assert.ok(!us.includes('data-k="2030-11-01"'), "November waits for the arrow");
  assert.match(gb, /<\/b><i><\/i><button type="button" class="d" data-k="2030-10-01"/, "1 Oct 2030 is a Tuesday: one blank before it");
  assert.match(us, /<\/b><i><\/i><i><\/i><button type="button" class="d" data-k="2030-10-01"/, "two blanks from Sunday");
  const nov = K.cal(ds, ds[0].k, "en-US", "2030-11");
  assert.match(nov, /<h3>November 2030<\/h3><button type="button" class="mn" data-m="2030-10" aria-label="Previous month">‹<\/button><button type="button" class="mn" disabled aria-label="Next month">›<\/button>/);
  assert.match(nov, /data-k="2030-11-18" aria-pressed="false" tabindex="-1">18</);
  assert.match(nov, /data-k="2030-11-19" disabled>19</, "the horizon ends on the 18th");
  assert.ok(!nov.includes('aria-pressed="true"'), "the picked day is in October");
  assert.equal(K.cal(ds, ds[0].k, "en-US", "2031-03"), nov, "a month past the end shows the last month");
  assert.equal(K.cal(ds, ds[0].k, "en-US", "2030-01"), us, "a month before the start shows the first");
  assert.equal(K.cal(ds, null, "en-US"), us.replace(' aria-pressed="true"', ' aria-pressed="false"'), "no day picked: the first month, nothing pressed, first enabled day tabbable");

  assert.equal(K.href("//evil.example/x"), "#");
  assert.equal(K.href("javascript:alert(1)"), "#");
  assert.equal(K.href("/m/a.b"), "/m/a.b");
});

test("the card: Booking… while sending, a failed invite, no email offers without email", () => {
  const b = booking();
  assert.match(K.card({ booking: b, zone: NY, loc: "en-US", host, type: type(), sending: true }), /<h2 id="card-t" tabindex="-1">Booking…<\/h2>/);
  assert.ok(!K.card({ booking: b, zone: NY, loc: "en-US", host, type: type(), sending: true }).includes("Invite"));
  assert.match(K.card({ booking: { ...b, invite: "failed" }, zone: NY, loc: "en-US", host, type: type() }), /Invite didn't go out. Details emailed to sam@example.com/);
  assert.match(K.card({ booking: { ...b, invite: "failed" }, zone: NY, loc: "en-US", host, type: type(), mail: false }), /Invite didn't go out<\/p>/);
  assert.match(K.card({ booking: b, zone: NY, loc: "en-US", host, type: type() }), /<p class="link"><a href="https:\/\/meet.google.com\/abc-defg-hij"/);
  assert.match(K.card({ booking: { ...b, placeDetail: null, invite: "held" }, zone: NY, loc: "en-US", host, type: type() }), /<p>Google Meet<\/p>/);
  const conf = pages.confirmed({ ...SAMPLES.confirmed, booking: booking(SLOTS[3], { undoMs: 3000, undoUntil: null, invite: "held" }) }).html;
  assert.match(conf, /animation-duration:3000ms/);
});

test("layout and words: the meta line, Time zone beside a next time, lang from an English locale", () => {
  const times = pages.times(SAMPLES.times).html;
  assert.match(times, /<div class="side"><p class="host">Noor Haddad<\/p><h1>Intro call<\/h1><p class="meta">30 min · Google Meet<\/p>/, "the host first, then the type, as Calendly and Cal.com lead");
  assert.match(times, /<div class="grid" id="grid" role="group" aria-labelledby="day" style="--r2:8;--r:6;--r4:4">/);
  const nameless = { ...SAMPLES.times, host: { handle: "noor", name: null, photoUrl: null } };
  assert.match(pages.times(nameless).html, /<div class="side"><h1>Intro call<\/h1><p class="meta">30 min · Google Meet<\/p>/);
  assert.ok(!pages.times(nameless).html.includes("with noor") && !pages.times(nameless).html.includes(">noor<"));
  assert.match(pages.profile({ ...SAMPLES.profile, host: { handle: "noor", name: null } }).html, /<h1>Book a time<\/h1>/);
  assert.match(pages.cancelled({ ...SAMPLES.cancelled, host: { handle: "noor", name: null } }).html, /<p class="meta" data-rl>Intro call, <time/);
  assert.ok(!times.includes('class="mono"'), "no avatar box");
  assert.match(times, /<div class="cal" id="cal"/);
  assert.match(times, /<div id="ts2"><\/div><button class="btn book">Book<\/button>/, "Turnstile sits above Book");
  assert.match(times, /aria-label="Change time zone">Change<\/button>/);
  const verified = pages.times({ ...SAMPLES.times, guest: { ...sam, state: "verified", upcoming: [{ manageUrl: "/m/a.b", hostName: "Ana", start: SLOTS[2].start, end: SLOTS[2].end }] } }).html;
  assert.match(verified, /aria-label="Change time zone">Time zone<\/button>/);
  assert.match(pages.times({ ...SAMPLES.times, locale: "en-GB" }).html, /<html lang="en-GB"/);
  assert.match(pages.times({ ...SAMPLES.times, locale: "de-DE" }).html, /<html lang="en"/);
  const manage = pages.manage(SAMPLES.manage).html;
  assert.match(manage, /id="cx">Cancel time<\/button>/);
  assert.ok(!manage.includes("<h2>Cancel</h2>"));
  assert.match(manage, /Noor knows\./);
  assert.ok(!pages.profile(SAMPLES.profile).html.includes('class="host"'), "no second host row on the profile");
  assert.match(times, /<ul class="zl" id="zl"><li><button type="button" data-z="America\/Los_Angeles">Los Angeles<small>GMT-\d+<\/small><\/button>/);
  assert.match(times, /"za":"America\/Los_Angeles:pst/);
});

test("a booking the host cancelled inside the window, and the manage page's columns", () => {
  const card = K.card({ booking: booking(SLOTS[3], { status: "cancelled", invite: "held" }), zone: NY, loc: "en-US", host, type: type() });
  assert.match(card, /<h2 id="card-t" tabindex="-1">Cancelled<\/h2>/);
  assert.ok(!/Sending invite|Add to calendar|class="ck"/.test(card));
  const manage = pages.manage(SAMPLES.manage).html;
  assert.match(manage, /<main class="w"><div class="cols"><div class="side"><p class="host">Noor Haddad<\/p><h1>Intro call<\/h1>/);
  assert.match(manage, /<div data-rl><div class="cal" id="cal"[\s\S]*<\/div><\/div><div><section class="sec" id="change"/, "the month grid on the left, the times on the right");
  assert.ok(manage.indexOf('id="cancel"') > manage.indexOf('id="grid"'), "Cancel follows the times in the right column");
  assert.match(manage, /style="--r2:\d+;--r:\d+;--r4:\d+"/);
});

test("a move's Undo goes to POST /b/undo, never as a move back", () => {
  const data = JSON.parse(/<script type="application\/json" id="bk">([\s\S]*?)<\/script>/.exec(pages.manage(SAMPLES.manage).html)[1]);
  assert.equal(data.u.undo, "/b/undo");
  const src = sources().manage, revert = src.slice(src.indexOf("function revert(o)"), src.indexOf("function summary()"));
  assert.match(revert, /api\(U\.undo, \{ manage:/);
  assert.ok(!/U\.move/.test(revert), "the undo of a move doesn't post a move");
  assert.match(revert, /Your old time went\. You keep /);
});

test("same-site links and returns: no backslash, so \"/\\host\" never reaches another host", () => {
  for (const bad of ["/\\evil.example/x", "/\\/evil.example", "\\\\evil.example", "/m/a\\b", "//evil.example"]) {
    assert.equal(K.href(bad), "#", bad);
    assert.equal(K.samePath(bad), false, bad);
  }
  assert.equal(K.href("/m/a.b"), "/m/a.b");
  assert.equal(K.href("https://meet.google.com/abc"), "https://meet.google.com/abc");
  assert.equal(JSON.parse(/<script type="application\/json" id="bk">([\s\S]*?)<\/script>/.exec(pages.code({ email: "a@b.co", returnTo: "/\\evil.example" }).html)[1]).u.ret, "/");
  assert.equal(JSON.parse(/<script type="application\/json" id="bk">([\s\S]*?)<\/script>/.exec(pages.code({ email: "a@b.co", returnTo: "/noor/intro" }).html)[1]).u.ret, "/noor/intro");
});

test("the code page carries the Turnstile site key and a place for it", () => {
  const html = pages.code({ email: "a@b.co", turnstileSiteKey: "1x00000000000000000000AA" }).html;
  const data = JSON.parse(/<script type="application\/json" id="bk">([\s\S]*?)<\/script>/.exec(html)[1]);
  assert.equal(data.ts, "1x00000000000000000000AA");
  assert.match(html, /<div id="ts"><\/div>/);
  assert.equal(JSON.parse(/<script type="application\/json" id="bk">([\s\S]*?)<\/script>/.exec(pages.code({ email: "a@b.co" }).html)[1]).ts, null);
});

test("the booking script refreshes D.c from responses and restores the card on non-OK undo answers", () => {
  const src = sources().times;
  const apiSrc = src.slice(src.indexOf("const api ="), src.indexOf("const iso ="));
  assert.match(apiSrc, /headers\.get\("x-csrf-token"\)/);
  assert.match(apiSrc, /j\.csrf/);
  assert.match(apiSrc, /D\.c\s*=/);
  const undoSrc = src.slice(src.indexOf("const undoLate ="), src.indexOf("function revert("));
  assert.match(undoSrc, /if \(ok\(r\)\) return;/);
  assert.match(undoSrc, /shown\(o\)/);
  assert.match(undoSrc, /follow\(o, 0\)/);
  assert.match(undoSrc, /r\.s === 409 \? "Too late to undo" : oops\(r\)/);
});

test("status pages: 500, 429 and ended manage links render styled recovery actions", () => {
  const err = pages.serverError({ retryUrl: "/noor/intro" });
  assert.equal(err.status, 500);
  assert.equal(err.headers["cache-control"], "no-store");
  assert.match(err.html, /<h1>Something went wrong<\/h1>/);
  assert.match(err.html, /href="\/noor\/intro">Try again<\/a>/);
  assert.doesNotMatch(err.html, /Nothing here/);
  assert.match(pages.serverError({ retryUrl: "//evil.example" }).html, /href="">Try again<\/a>/);

  const lim = pages.rateLimited({ retryUrl: "/noor" });
  assert.equal(lim.status, 429);
  assert.equal(lim.headers["cache-control"], "no-store");
  assert.match(lim.html, /<h1>Too many requests<\/h1>/);
  assert.match(lim.html, /Wait a moment and try again\./);
  assert.match(lim.html, /href="\/noor">Try again<\/a>/);

  const exp = pages.manageEnded({ host, type: type(), reason: "expired" });
  assert.equal(exp.status, 200);
  assert.equal(exp.headers["cache-control"], "no-store");
  assert.match(exp.html, /<h1>This time has passed<\/h1>/);
  assert.match(exp.html, /href="\/noor\/intro">Book another time<\/a>/);
  assert.match(pages.manageEnded({ host, type: null, reason: "taken" }).html, /<h1>That time was taken<\/h1>[\s\S]*href="\/noor">Book another time<\/a>/);
  assert.match(pages.manageEnded({ host, type: type(), reason: "failed" }).html, /<h1>Booking didn&#39;t go through<\/h1>[\s\S]*href="\/noor\/intro">Book another time<\/a>/);
});

test("inline alerts, busy-filter toggle, host profile link, and client recovery handlers", () => {
  const manageHtml = pages.manage(SAMPLES.manage).html;
  assert.match(manageHtml, /<p class="err" id="cxerr" role="alert" hidden><\/p><button type="button" class="btn" id="cxgo">Cancel time<\/button>/);
  const forgetHtml = pages.forget(SAMPLES.forget).html;
  assert.match(forgetHtml, /<div class="stack"><p class="err" id="fgerr" role="alert" hidden><\/p><button type="button" class="btn" id="fg">Forget me<\/button><\/div>/);

  const allBusy = pages.times({ ...SAMPLES.times, slots: SLOTS.slice(0, 2), busy: [{ start: SLOTS[0].start, end: SLOTS[1].end }], otherTypes: true });
  const data = JSON.parse(scriptsOf(allBusy.html).find((s) => /application\/json/.test(s.attrs)).body);
  assert.deepEqual(K.unpack(data.s), []);
  assert.deepEqual(K.unpack(data.a), [Date.parse(SLOTS[0].start), Date.parse(SLOTS[1].start)]);
  assert.match(allBusy.html, /<p class="none" id="none">No times open<\/p>/);
  assert.match(allBusy.html, /<p class="more" id="others"><a class="lk" href="\/noor">Other meeting types<\/a><\/p>/);
  assert.match(allBusy.html, /id="fc">Hiding your busy times · <button type="button" class="lk" id="all-t">Show all times<\/button><\/p>/);
  assert.match(allBusy.html, /<p class="err" id="ferr" role="alert" hidden><\/p>/);

  const openWithOthers = pages.times({ ...SAMPLES.times, otherTypes: true }).html;
  assert.match(openWithOthers, /<p class="more" id="others" hidden><a class="lk" href="\/noor">Other meeting types<\/a><\/p>/);
  assert.ok(!pages.times(SAMPLES.times).html.includes('id="others"'));

  const timesSrc = sources().times;
  const takenSrc = timesSrc.slice(timesSrc.indexOf("function taken(o, near)"), timesSrc.indexOf("if (d.s) return tap(+d.s)"));
  assert.match(takenSrc, /if \(!n\.length\)/);
  assert.match(takenSrc, /That time just went<\/h2>/);
  assert.match(takenSrc, /data-refresh>Refresh times<\/button>/);
  assert.match(takenSrc, /data-x>Pick another day<\/button>/);
  const freshSrc = timesSrc.slice(timesSrc.indexOf("function busyBar()"), timesSrc.indexOf("const fb ="));
  assert.match(freshSrc, /id="retry-slots">Try again<\/button>/);
  assert.match(freshSrc, /ferr\.hidden = false/);
  assert.match(freshSrc, /t\.id === "all-t"/);
  assert.match(freshSrc, /Hide busy times/);
  assert.match(freshSrc, /Show all times/);

  const manageSrc = sources().manage;
  const cxSrc = manageSrc.slice(manageSrc.indexOf('if (t.id !== "cxgo")'));
  assert.match(cxSrc, /#cxerr/);
  assert.match(cxSrc, /err\.hidden = true/);
  assert.match(cxSrc, /err\.hidden = false/);
  assert.match(cxSrc, /say\(msg\)/);

  const forgetSrc = sources().forget;
  assert.match(forgetSrc, /#fgerr/);
  assert.match(forgetSrc, /err\.hidden = true/);
  assert.match(forgetSrc, /err\.hidden = false/);
  assert.match(forgetSrc, /say\(msg\)/);
});

test("pages.code starts in request state without claiming a code was sent, and pages.forget supports browser scope", () => {
  const visible = (html) => html.replace(/<script[\s\S]*?<\/script>/g, "");
  const withEmail = pages.code({ email: "sam@example.com", known: true, csrf: "c", returnTo: "/b/forget", forgetBrowser: true }).html;
  assert.doesNotMatch(visible(withEmail), /Code sent to/);
  assert.match(withEmail, /<h1 id="ct">Forget me<\/h1>/);
  assert.match(withEmail, /Verify sam@example\.com to erase your Banana record\./);
  assert.match(withEmail, /<button type="submit" class="btn" id="send">Send code<\/button>/);
  assert.match(withEmail, /<button type="button" class="btn ghost" id="fgb">Forget this browser<\/button>/);
  assert.doesNotMatch(withEmail, /id="ce"/);
  assert.match(withEmail, /<div id="cstep" hidden>/);

  const blankEmail = pages.code({ email: "", csrf: "c", returnTo: "/noor/intro" }).html;
  assert.doesNotMatch(visible(blankEmail), /Code sent to/);
  assert.match(blankEmail, /<h1 id="ct">Verify your email<\/h1>/);
  assert.match(blankEmail, /<input id="ce" name="email" type="email"/);
  assert.match(blankEmail, /<button type="submit" class="btn" id="send">Send code<\/button>/);
  assert.doesNotMatch(blankEmail, /id="fgb"/);

  const browserForget = pages.forget({ guest: sam, upcomingCount: 0, csrf: "c", scope: "browser" }).html;
  assert.match(browserForget, /Clears your saved details on this browser\./);
  assert.match(browserForget, /id="fg">Forget me<\/button>/);

  const codeSrc = sources().code;
  assert.match(codeSrc, /"Code sent to " \+ em/);
  assert.match(codeSrc, /"Enter a valid email\."/);
  assert.match(codeSrc, /"That check didn't pass\. Try again\."/);
  assert.match(codeSrc, /t\.id === "fgb"/);
});

test("code requests ignore repeated submission and allow correcting the address or requesting another code", async () => {
  const controls = new Map(), handlers = [], sent = [];
  const $ = (key) => {
    if (!controls.has(key)) controls.set(key, {
      id: key.slice(1), value: "", disabled: false, textContent: "", hidden: key === "#cstep",
      addEventListener(event, handler) { this[event] = handler; },
      focus() { this.focused = true; }, removeAttribute() {},
    });
    return controls.get(key);
  };
  const doc = { querySelectorAll: () => [] };
  const sandbox = { $, doc, H: handlers, D: {}, U: { code: "/b/code" }, window: {}, say() {},
    api: async (_, payload) => { sent.push(payload.email); return { s: 204 }; }, ok: (r) => r.s === 204 };
  vm.runInNewContext("(" + codePart.toString() + ")()", sandbox);
  const submit = () => $("#rq").submit({ preventDefault() {} });
  const settled = () => new Promise((resolve) => setImmediate(resolve));
  $("#ce").value = "noor@plan.example";
  submit();
  submit();
  await settled();
  assert.deepEqual(sent, ["noor@plan.example"]);
  assert.equal($("#cstep").hidden, false);
  handlers[0]($("#resend"));
  await settled();
  assert.equal($("#resend").disabled, false);
  handlers[0]($("#change-email"));
  assert.equal($("#ce").focused, true);
  assert.equal($("#rq").hidden, false);
  $("#ce").value = "guest@plan.example";
  submit();
  await settled();
  assert.deepEqual(sent, ["noor@plan.example", "noor@plan.example", "guest@plan.example"]);
});

test("verification code boxes forward focus and invalid state and clear aria-invalid on input, resend, and change email", async () => {
  assert.doesNotMatch(CSS, /(?:^|\})\.bx span\.on\{/);
  assert.match(CSS, /\.js \.code input:focus\+\.bx span\.on\{border-color:var\(--ink\)\}/);
  assert.match(CSS, /\.js \.code input:focus-visible\+\.bx span\.on\{outline:3px solid var\(--ink\);outline-offset:2px\}/);
  assert.match(CSS, /\.js \.code input\[aria-invalid="true"\]\+\.bx span,\.js \.code input\[aria-invalid="true"\]\+\.bx span\.on\{border-color:var\(--red\)\}/);

  const controls = new Map(), handlers = [], events = [];
  const makeControl = (key) => {
    const attrs = new Map();
    return {
      id: key.slice(1), value: "", disabled: false, textContent: "", hidden: key === "#cstep",
      addEventListener(event, handler) { this[event] = handler; },
      focus() { this.focused = true; events.push(`${this.id}:focus:${attrs.get("aria-invalid") ?? ""}`); },
      setAttribute(name, val) { attrs.set(name, String(val)); },
      getAttribute(name) { return attrs.has(name) ? attrs.get(name) : null; },
      removeAttribute(name) { attrs.delete(name); },
    };
  };
  const $ = (key) => {
    if (!controls.has(key)) controls.set(key, makeControl(key));
    return controls.get(key);
  };
  const boxes = Array.from({ length: 6 }, () => {
    const classes = new Set();
    return {
      textContent: "",
      classList: {
        toggle(cls, on) { if (on) classes.add(cls); else classes.delete(cls); },
        contains(cls) { return classes.has(cls); },
      },
    };
  });
  const doc = { querySelectorAll: (sel) => (sel === ".bx span" ? boxes : []) };
  const sandbox = {
    $, doc, H: handlers, D: { email: "noor@plan.example" },
    U: { code: "/b/code", verify: "/b/code/verify" },
    window: {}, say() {}, oops: () => "Try again",
    api: async (url) => (url === "/b/code/verify" ? { s: 400 } : { s: 204 }),
    ok: (r) => r.s === 204,
  };
  vm.runInNewContext("(" + codePart.toString() + ")()", sandbox);
  const settled = () => new Promise((resolve) => setImmediate(resolve));

  const cd = $("#cd");
  const cerr = $("#cerr");
  assert.equal(cd.getAttribute("aria-invalid"), null);

  cd.value = "123456";
  cd.input();
  await settled();
  assert.equal(cd.value, "");
  assert.equal(cd.getAttribute("aria-invalid"), "true");
  assert.equal(cerr.textContent, "Wrong code");
  assert.equal(boxes[0].classList.contains("on"), true);
  assert.equal(events.at(-1), "cd:focus:true");

  cd.value = "1";
  cd.input();
  assert.equal(cd.getAttribute("aria-invalid"), null);
  assert.equal(cerr.textContent, "");
  assert.equal(boxes[0].textContent, "1");
  assert.equal(boxes[1].classList.contains("on"), true);

  cd.value = "123456";
  cd.input();
  await settled();
  assert.equal(cd.getAttribute("aria-invalid"), "true");
  assert.equal(cerr.textContent, "Wrong code");

  handlers[0]($("#resend"));
  assert.equal(cd.getAttribute("aria-invalid"), null);
  assert.equal(cerr.textContent, "");
  await settled();

  cd.value = "654321";
  cd.input();
  await settled();
  assert.equal(cd.getAttribute("aria-invalid"), "true");

  handlers[0]($("#change-email"));
  assert.equal(cd.getAttribute("aria-invalid"), null);
  assert.equal(cerr.textContent, "");
  assert.equal($("#rq").hidden, false);
});

test("slot refresh ignores older responses and clears stale busy filters and unavailable messages", async () => {
  const src = sources().times;
  const refresh = src.slice(src.indexOf("function busyBar()"), src.indexOf("const fb ="));
  const pending = [], states = [];
  const filter = { innerHTML: "", replaceChildren() { this.innerHTML = ""; } };
  const empty = {};
  const sandbox = {
    api: () => new Promise(resolve => pending.push(resolve)), U: { slots: "/slots" },
    K, dur: 30 * 60000, host: { name: "Noor" }, H: [], refreshID: 0, showAll: false,
    $: key => key === "#fc" ? filter : key === "#all-t" ? filter.innerHTML : key === "#none" ? empty : null,
    draw: () => states.push("draw"),
  };
  vm.runInNewContext(refresh, sandbox);
  sandbox.fresh("");
  sandbox.fresh("");
  pending[1]({ s: 200, j: { slots: [], busy: [] } });
  await Promise.resolve();
  assert.match(filter.innerHTML, /Show all times/);
  pending[0]({ s: 200, j: { slots: [], taking: false } });
  await Promise.resolve();
  assert.equal(states.length, 1);
  sandbox.fresh("");
  pending[2]({ s: 200, j: { slots: [], taking: false } });
  await Promise.resolve();
  assert.equal(filter.innerHTML, "");
  assert.match(empty.textContent, /taking bookings/);
  sandbox.fresh("");
  pending[3]({ s: 200, j: { slots: [] } });
  await Promise.resolve();
  assert.equal(empty.textContent, "No times open");
});

function parseCal(html) {
  const headingMatch = /<h3>([^<]*)<\/h3>/.exec(html);
  const heading = headingMatch ? { textContent: headingMatch[1] } : null;
  const buttons = [];
  for (const m of html.matchAll(/<button\b([^>]*)>([\s\S]*?)<\/button>/g)) {
    const raw = m[1], attrs = new Map();
    for (const a of raw.matchAll(/([a-z-]+)(?:="([^"]*)")?/g)) attrs.set(a[1], a[2] ?? "");
    const btn = {
      tagName: "BUTTON",
      attrs,
      dataset: {},
      disabled: attrs.has("disabled"),
      getAttribute(name) { return this.attrs.has(name) ? this.attrs.get(name) : null; },
      setAttribute(name, value) { this.attrs.set(name, String(value)); },
      removeAttribute(name) { this.attrs.delete(name); },
      closest(sel) { return sel.includes("button") ? this : null; },
    };
    if (attrs.has("data-k")) btn.dataset.k = attrs.get("data-k");
    if (attrs.has("data-m")) btn.dataset.m = attrs.get("data-m");
    buttons.push(btn);
  }
  return { heading, buttons };
}

function makeDayPickerHarness(pageHtml, pageData) {
  let activeElement = null;
  const listeners = {};
  const live = { textContent: "" };
  const dayHeading = { textContent: "", scrollIntoView() {} };
  const grid = { innerHTML: "", style: { setProperty() {} } };
  let calRenders = 0;
  let calState = parseCal(/<div class="cal" id="cal"[^>]*>([\s\S]*?)<\/div><\/div><\/div>/.exec(pageHtml)?.[1] || "");
  const attachFocus = (state) => {
    for (const b of state.buttons) b.focus = () => { activeElement = b; };
  };
  attachFocus(calState);
  const matches = (btn, selector) => {
    if (selector.includes(".mn") && btn.getAttribute("class") !== "mn") return false;
    if (selector.includes(".d") && btn.getAttribute("class") !== "d") return false;
    if (selector.includes(":not(:disabled)") && btn.disabled) return false;
    if (selector.includes(':not([tabindex="-1"])') && btn.getAttribute("tabindex") === "-1") return false;
    const labelMatch = /\[aria-label="([^"]+)"\]/.exec(selector);
    if (labelMatch && btn.getAttribute("aria-label") !== labelMatch[1]) return false;
    const keyMatch = /\[data-k="([^"]+)"\]/.exec(selector);
    if (keyMatch && btn.dataset.k !== keyMatch[1]) return false;
    if (selector.includes("[aria-pressed=true]") && btn.getAttribute("aria-pressed") !== "true") return false;
    return true;
  };
  const calEl = {
    get innerHTML() { return this._html || ""; },
    set innerHTML(v) {
      this._html = v;
      calRenders++;
      calState = parseCal(v);
      attachFocus(calState);
      if (activeElement && !calState.buttons.includes(activeElement)) activeElement = null;
    },
    querySelector(sel) {
      if (sel === "h3") return calState.heading;
      return calState.buttons.find((b) => matches(b, sel)) || null;
    },
    querySelectorAll(sel) {
      return calState.buttons.filter((b) => matches(b, sel));
    },
  };
  const doc = {
    documentElement: { classList: { remove() {} } },
    querySelector(sel) {
      if (sel === "#cal") return calEl;
      if (sel === "#grid") return grid;
      if (sel === "#day") return dayHeading;
      if (sel === "#live") return live;
      if (sel === ".d[aria-pressed=true]") return calEl.querySelector(sel);
      return null;
    },
    querySelectorAll() { return []; },
    addEventListener(type, fn) { listeners[type] = fn; },
    get activeElement() { return activeElement; },
  };
  const announcements = [];
  const sandbox = {
    document: doc,
    Intl: {
      DateTimeFormat: function (...args) {
        const fmt = new Intl.DateTimeFormat(...args);
        return {
          resolvedOptions: () => ({ timeZone: pageData.z, locale: pageData.l }),
          format: (...a) => fmt.format(...a),
          formatToParts: (...a) => fmt.formatToParts(...a),
          formatRangeToParts: (...a) => fmt.formatRangeToParts(...a),
        };
      },
    },
    localStorage: { getItem() { return null; }, setItem() {} },
    setInterval() {},
    clearTimeout() {},
    setTimeout(fn) { fn(); if (live.textContent) announcements.push(live.textContent); },
    innerWidth: 1024,
    matchMedia: () => ({ matches: false }),
    K,
    D: pageData,
  };
  vm.runInNewContext("(" + core.toString() + ")(K, D)", sandbox);
  return {
    calEl,
    grid,
    dayHeading,
    live,
    announcements,
    get activeElement() { return activeElement; },
    get calRenders() { return calRenders; },
    click(btn) { listeners.click({ target: btn }); },
    keydown(btn, key) {
      activeElement = btn;
      let prevented = false;
      listeners.keydown({ key, target: btn, preventDefault() { prevented = true; } });
      return prevented;
    },
  };
}

test("shared day picker keeps one tabbable day per month, preserves focus, navigates from focused day, and announces month changes", () => {
  const threeMonths = nineToFive(Date.UTC(2030, 9, 21), 55);
  const ds = K.days(threeMonths.map((s) => Date.parse(s.start)), NY);
  const oct = parseCal(K.cal(ds, "2030-10-21", "en-US", "2030-10"));
  const octTabbable = oct.buttons.filter((b) => b.dataset.k && !b.disabled && b.getAttribute("tabindex") !== "-1");
  assert.deepEqual(octTabbable.map((b) => [b.dataset.k, b.getAttribute("aria-pressed")]), [["2030-10-21", "true"]]);

  const nov = parseCal(K.cal(ds, "2030-10-21", "en-US", "2030-11"));
  const novTabbable = nov.buttons.filter((b) => b.dataset.k && !b.disabled && b.getAttribute("tabindex") !== "-1");
  assert.deepEqual(novTabbable.map((b) => [b.dataset.k, b.getAttribute("aria-pressed")]), [["2030-11-01", "false"]]);
  assert.equal(nov.buttons.filter((b) => b.getAttribute("aria-pressed") === "true").length, 0);

  const views = [
    ["times", pages.times({ ...SAMPLES.times, slots: threeMonths, zone: NY })],
    ["manage", pages.manage({ ...SAMPLES.manage, slots: threeMonths, booking: booking(threeMonths[0]), zone: NY })],
  ];
  for (const [name, rendered] of views) {
    const data = JSON.parse(/<script type="application\/json" id="bk">([\s\S]*?)<\/script>/.exec(rendered.html)[1]);
    const h = makeDayPickerHarness(rendered.html, data);

    const nextBtn = h.calEl.querySelector('.mn[aria-label="Next month"]:not(:disabled)');
    h.click(nextBtn);
    assert.equal(h.calEl.querySelector("h3").textContent, "November 2030", name);
    assert.equal(h.live.textContent, "November 2030", name);
    assert.equal(h.activeElement.getAttribute("aria-label"), "Next month", name);

    const novTab = h.calEl.querySelectorAll('.d:not(:disabled):not([tabindex="-1"])');
    assert.deepEqual(novTab.map((b) => [b.dataset.k, b.getAttribute("aria-pressed")]), [["2030-11-01", "false"]], name);

    const rendersBeforeArrow = h.calRenders;
    assert.equal(h.keydown(novTab[0], "ArrowRight"), true, name);
    assert.equal(h.calRenders, rendersBeforeArrow, `${name}: intra-month arrow updates in place`);
    assert.equal(h.activeElement.dataset.k, "2030-11-04", name);
    assert.equal(h.activeElement.getAttribute("aria-pressed"), "true", name);
    assert.equal(h.activeElement.getAttribute("tabindex"), null, name);
    assert.equal(h.calEl.querySelector('.d[data-k="2030-11-01"]').getAttribute("tabindex"), "-1", name);
    assert.equal(h.dayHeading.textContent, K.dayName("2030-11-04", undefined), name);

    const nov6 = h.calEl.querySelector('.d[data-k="2030-11-06"]');
    h.click(nov6);
    assert.equal(h.calRenders, rendersBeforeArrow, `${name}: clicking day in current month updates in place`);
    assert.equal(h.activeElement, nov6, `${name}: focus stays on activated day button`);
    assert.equal(nov6.getAttribute("aria-pressed"), "true", name);
    assert.equal(nov6.getAttribute("tabindex"), null, name);
    assert.equal(h.calEl.querySelector('.d[data-k="2030-11-04"]').getAttribute("aria-pressed"), "false", name);
    assert.equal(h.calEl.querySelector('.d[data-k="2030-11-04"]').getAttribute("tabindex"), "-1", name);
    assert.match(h.grid.innerHTML, /class="t"/, name);

    const prevBtn = h.calEl.querySelector('.mn[aria-label="Previous month"]:not(:disabled)');
    h.click(prevBtn);
    assert.equal(h.calEl.querySelector("h3").textContent, "October 2030", name);
    assert.equal(h.live.textContent, "October 2030", name);
    assert.equal(h.activeElement.dataset.k, "2030-10-21", `${name}: boundary month click focuses tabbable day`);

    const oct31 = h.calEl.querySelector('.d[data-k="2030-10-31"]');
    assert.equal(h.keydown(oct31, "ArrowRight"), true, name);
    assert.equal(h.calEl.querySelector("h3").textContent, "November 2030", name);
    assert.equal(h.activeElement.dataset.k, "2030-11-01", `${name}: cross-month arrow restores focus`);
    assert.equal(h.activeElement.getAttribute("aria-pressed"), "true", name);
    assert.equal(h.activeElement.getAttribute("tabindex"), null, name);
  }
});

test("dialog IDs are scoped, #sheet has persistent #sheet-body and #sheet-live, and confirmed Undone heading is focusable", () => {
  const b = booking();
  assert.match(K.card({ booking: b, zone: NY, loc: "en-US", host, type: type(), headId: "mine-t" }), /<h2 id="mine-t" tabindex="-1">Booked<\/h2>/);
  assert.match(K.card({ booking: { ...b, status: "cancelled" }, zone: NY, loc: "en-US", host, type: type(), headId: "sheet-t" }), /<h2 id="sheet-t" tabindex="-1">Cancelled<\/h2>/);

  for (const name of ["times", "manage"]) {
    const html = pages[name](SAMPLES[name]).html;
    assert.match(html, /<dialog id="sheet" aria-labelledby="sheet-t"><p id="sheet-live" class="sr" role="status" aria-live="polite"><\/p><div id="sheet-body"><\/div><\/dialog>/, name);
    const ids = [...html.replace(/<script[\s\S]*?<\/script>/g, "").matchAll(/\bid="([^"]+)"/g)].map((m) => m[1]);
    assert.equal(new Set(ids).size, ids.length, `${name} has duplicate ids: ${ids.filter((x, i) => ids.indexOf(x) !== i)}`);
  }

  const manageHtml = pages.manage(SAMPLES.manage).html;
  assert.match(manageHtml, /id="mine"[^>]*><h2 id="mine-t" tabindex="-1">Your time<\/h2>/);
  assert.doesNotMatch(manageHtml.replace(/<script[\s\S]*?<\/script>/g, ""), /id="card-t"/);

  const timesHtml = pages.times(SAMPLES.times).html;
  assert.match(timesHtml, /<template id="tf">[\s\S]*<h2 id="sheet-t"><\/h2>/);

  const confData = JSON.parse(/<script type="application\/json" id="bk">([\s\S]*?)<\/script>/.exec(pages.confirmed(SAMPLES.confirmed).html)[1]);
  assert.match(confData.bye, /^<h1 tabindex="-1">Undone<\/h1>/);

  for (const name of ["times", "manage"]) {
    const src = sources()[name];
    assert.doesNotMatch(src, /\$\("#card-t"\)/, `${name} should not query #card-t`);
    assert.doesNotMatch(src, /id="card-t"/, `${name} should not emit id="card-t" in modal`);
    assert.match(src, /sheet\.querySelector\("#sheet-t"\)/, `${name} scopes heading query to sheet`);
  }

  const timesSrc = sources().times;
  const undoSrc = timesSrc.slice(timesSrc.indexOf("const undoLate ="), timesSrc.indexOf("function revert("));
  assert.match(undoSrc, /focusHead\(\)/);
  assert.match(undoSrc, /say\(r\.s === 409 \? "Too late to undo" : oops\(r\), true\)/);

  const manageSrc = sources().manage;
  const moveSrc = manageSrc.slice(manageSrc.indexOf("function moveTo(s)"), manageSrc.indexOf("const tap = moveTo"));
  assert.match(moveSrc, /shown\(o\);\s*focusHead\(\);/);
  assert.match(moveSrc, /<p role="alert" id="sheet-t" tabindex="-1">/);
  assert.match(moveSrc, /pop\([^)]*id="sheet-t" tabindex="-1"[\s\S]*focusHead\(\);/);
});

test("say() routes announcements to #sheet-live when #sheet is open and #live when closed", async () => {
  const mk = (attrs = {}) => ({
    textContent: "",
    attrs: { ...attrs },
    setAttribute(k, v) { this.attrs[k] = v; },
    getAttribute(k) { return this.attrs[k]; },
  });
  const live = mk({ "aria-live": "polite" });
  const sheetLive = mk({ role: "status", "aria-live": "polite" });
  const sheet = { open: false, querySelector: (s) => (s === "#sheet-live" ? sheetLive : null) };
  const doc = {
    documentElement: { classList: { remove() {} } },
    querySelector: (s) => (s === "#live" ? live : s === "#sheet" ? sheet : null),
    querySelectorAll: () => [],
    addEventListener() {},
  };
  let timerFn = null;
  const sandbox = {
    document: doc,
    Intl,
    setInterval() { return 0; },
    clearTimeout() {},
    setTimeout(fn) { timerFn = fn; return 1; },
    localStorage: { getItem: () => null, setItem() {} },
    K,
    D: { z: "UTC", l: "en-US" },
  };
  const body = core.toString();
  const wrapped = "(" + body.slice(0, body.lastIndexOf("}")) + "; return { say }; })";
  const { say } = vm.runInNewContext(wrapped, sandbox)(K, sandbox.D);

  say("Times in UTC");
  timerFn();
  assert.equal(live.textContent, "Times in UTC");
  assert.equal(sheetLive.textContent, "");

  sheet.open = true;
  say("Copied");
  timerFn();
  assert.equal(sheetLive.textContent, "Copied");
  assert.equal(sheetLive.attrs.role, "status");
  assert.equal(sheetLive.attrs["aria-live"], "polite");

  say("Too late to undo", true);
  timerFn();
  assert.equal(sheetLive.textContent, "Too late to undo");
  assert.equal(sheetLive.attrs.role, "alert");
  assert.equal(sheetLive.attrs["aria-live"], "assertive");
});

test("confirmedPart focuses h1 Undone after successful undo", async () => {
  const handlers = [];
  const main = { innerHTML: "" };
  const h1 = { focused: false, focus() { this.focused = true; } };
  const said = [];
  const sandbox = {
    D: { b: { manageUrl: "/m/abc.sig" }, bye: '<h1 tabindex="-1">Undone</h1>' },
    U: { undo: "/b/undo" },
    H: handlers,
    $: (s) => (s === "main" ? main : s === "h1" ? h1 : null),
    setTimeout() {},
    api: async () => ({ s: 204 }),
    ok: (r) => r.s === 204,
    say: (t) => said.push(t),
  };
  vm.runInNewContext("(" + confirmedPart.toString() + ")()", sandbox);
  const btn = { disabled: false };
  handlers[0](btn, { undo: "" });
  await new Promise((r) => setImmediate(r));
  assert.equal(main.innerHTML, '<h1 tabindex="-1">Undone</h1>');
  assert.equal(h1.focused, true);
  assert.deepEqual(said, ["Undone"]);
});

test("a booking update preserves the focused Undo control, then restores focus when it expires", () => {
  const doc = { activeElement: null };
  function node(name, children = []) {
    const el = {
      children,
      getAttribute: () => name,
      get firstElementChild() { return children[0] ?? null; },
      get nextElementSibling() { return this.parent.children[this.parent.children.indexOf(this) + 1] ?? null; },
      contains: target => target === el || children.some(child => child.contains(target)),
      querySelector: selector => children.find(child => selector === "." + child.getAttribute("class")),
      isEqualNode: other => !children.length && name === other.getAttribute("class"),
      focus() { doc.activeElement = this; },
      remove() { this.parent.children.splice(this.parent.children.indexOf(this), 1); },
      insertBefore(child, at) {
        child.remove();
        children.splice(at ? children.indexOf(at) : children.length, 0, child);
        child.parent = el;
      },
    };
    for (const child of children) child.parent = el;
    return el;
  }
  const undo = node("btn"), card = node("card", [node("undo", [undo])]);
  const source = sources().times;
  const patch = vm.runInNewContext("(" + source.slice(source.indexOf("function patch("), source.indexOf("function shown(")) + ")", { doc });
  undo.focus();
  doc.createElement = () => node("root", [node("undo", [node("progress"), node("btn")])]);
  patch(card, "");
  assert.equal(card.children[0].children[1], undo);
  assert.equal(doc.activeElement, undo);
  const close = node("x");
  doc.createElement = () => node("root", [close]);
  patch(card, "");
  assert.equal(doc.activeElement, close);
});
