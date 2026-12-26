import { kit } from "./kit.js";
import { CSS } from "./style.js";
import { HEAD, SCRIPTS } from "./scripts.gen.js";
import { ALIASES, MAJOR } from "./zones.js";

const K = kit();
const { esc, href } = K;
const TURNSTILE = "https://challenges.cloudflare.com";
const FONTS = ["/book/fonts/IBMPlexMono-400.woff2", "/book/fonts/IBMPlexMono-700.woff2"];

import { LOGO, ICON } from "./brand.gen.js";

function nonce() {
  const b = crypto.getRandomValues(new Uint8Array(16));
  return btoa(String.fromCharCode(...b)).replace(/=+$/, "");
}

export function headers(n, extra = {}) {
  return {
    "content-type": "text/html; charset=utf-8",
    "content-security-policy": [
      "default-src 'none'",
      `script-src 'nonce-${n}' ${TURNSTILE}`,
      "style-src 'unsafe-inline'",
      "font-src 'self'",
      "img-src 'self' data:",
      `connect-src 'self' ${TURNSTILE}`,
      `frame-src ${TURNSTILE}`,
      "form-action 'self'",
      "base-uri 'none'",
      "frame-ancestors 'none'",
    ].join("; "),
    "referrer-policy": "no-referrer",
    "x-content-type-options": "nosniff",
    "x-frame-options": "DENY",
    "cross-origin-opener-policy": "same-origin",
    "permissions-policy": "camera=(), microphone=(), geolocation=(), payment=(), usb=()",
    "x-robots-tag": "noindex",
    "cache-control": "private, no-cache",
    ...extra,
  };
}

export const jsonData = (value) => JSON.stringify(value)
  .replace(/</g, "\\u003c").replace(/>/g, "\\u003e").replace(/&/g, "\\u0026")
  .replace(/\u2028/g, "\\u2028").replace(/\u2029/g, "\\u2029");

const zoneOf = (view) => K.zoneOk(view?.zone) || K.zoneOk(view?.guest?.zone) || K.zoneOk(view?.type?.hostZone) || "UTC";
function localeOf(view) {
  try {
    const l = Intl.DateTimeFormat.supportedLocalesOf(String(view?.locale || ""))[0];
    return l ? new Intl.DateTimeFormat(l).resolvedOptions().locale : "en-US";
  } catch {
    return "en-US";
  }
}
const langOf = (loc) => (/^en(-|$)/i.test(loc || "") ? loc : "en");
const known = (g) => g && g.state && g.state !== "none" && g.email && (g.name || g.state === "verified") ? g : null;
const t = (iso, f, z, loc, now) => {
  const ms = Date.parse(iso);
  const text = `${f === "w" ? `${K.when(ms, z, loc, now)} ` : `${K.day(ms, z, loc)}, `}${K.time(ms, z, loc)}`;
  return `<time datetime="${esc(new Date(ms).toISOString())}" data-f="${f}">${esc(text)}</time>`;
};
const metaLine = (type) => [`${type.minutes} min`, ...(type.places || []).map((p) => p.label).filter(Boolean)].filter(Boolean).map(esc).join(" · ");
const hostLine = (host) => (host?.name ? `<p class="host">${esc(host.name)}</p>` : "");
const zoneLink = (z, label = "Change") =>
  `<p class="zone"><span data-zn>${esc(K.zoneName(z))}</span> · <button type="button" class="lk" id="zc" aria-label="Change time zone">${label}</button></p>`;
function zonesDialog(now) {
  const off = (z) => { const m = K.offset(now, z), a = Math.abs(m); return { m, o: `GMT${m ? `${m < 0 ? "-" : "+"}${Math.floor(a / 60)}${a % 60 ? `:${String(a % 60).padStart(2, "0")}` : ""}` : ""}` }; };
  const list = MAJOR.map((z) => ({ z, ...off(z) })).sort((a, b) => a.m - b.m)
    .map((x) => `<li><button type="button" data-z="${esc(x.z)}">${esc(K.city(x.z))}<small>${x.o}</small></button></li>`).join("");
  return `<dialog id="zones" aria-labelledby="zt"><div class="sh zs"><header><h2 id="zt">Time zone</h2><button type="button" class="x" data-x aria-label="Close">×</button></header>` +
    `<input id="zq" type="search" placeholder="City, country or EST" aria-label="Search time zones" autocomplete="off" autocapitalize="off" spellcheck="false" enterkeyhint="search"><ul class="zl" id="zl">${list}</ul></div></dialog>`;
}
const SHEET = `<dialog id="sheet" aria-labelledby="sheet-t"><p id="sheet-live" class="sr" role="status" aria-live="polite"></p><div id="sheet-body"></div></dialog>`;
const page = (handle, slug) => `/${encodeURIComponent(handle || "")}/${encodeURIComponent(slug || "")}`;

function nextTime(guest, now) {
  const g = known(guest);
  return g && g.state === "verified" ? (g.upcoming || []).filter((u) => Date.parse(u.end || u.start) > now).sort((a, b) => Date.parse(a.start) - Date.parse(b.start))[0] || null : null;
}
function guestBars(guest, z, loc, now, { asWho = true } = {}) {
  const g = known(guest), next = nextTime(guest, now);
  if (!g) return "";
  return (next ? `<p class="bar" data-rl>Your next time: ${t(next.start, "dt", z, loc, now)} with ${esc(K.firstName(next.hostName))} · <a class="lk" href="${href(next.manageUrl)}">Change</a></p>` : "") +
    (asWho ? `<p class="bar" id="as">Booking as ${esc(g.name ? K.firstName(g.name) : g.email)} · <button type="button" class="lk" id="notyou">not you?</button></p>` : "");
}

function footer(guest) {
  return `<footer><a class="brand" href="https://bananatheapp.com">${LOGO}Banana</a><a class="lk" href="/source">Source code</a>${known(guest) ? '<a class="lk" href="/b/forget">Forget me</a>' : ""}</footer>`;
}

const dayPicker = (ds, sel, loc) => `<div class="cal" id="cal" role="group" aria-label="Days">${K.cal(ds, sel, loc)}</div>`;
const timesGrid = (d, z, loc, cur) => {
  const n = d ? d.s.length : 1;
  return `<div class="grid" id="grid" role="group" aria-labelledby="day" style="--r2:${Math.ceil(n / 2)};--r:${Math.ceil(n / 3)};--r4:${Math.ceil(n / 4)}">${K.grid(d, z, loc, cur)}</div>`;
};

function shell({ title, body, data, zone, loc, status = 200, extra = {}, head = "", started }) {
  const n = nonce();
  const html = `<!doctype html><html lang="${esc(langOf(loc))}"${zone ? ` data-z="${esc(zone)}" data-l="${esc(loc)}"` : ""}><head><meta charset="utf-8">` +
    `<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover,interactive-widget=resizes-content">` +
    `<title>${esc(title)}</title><meta name="robots" content="noindex"><meta name="theme-color" content="#fbf6ea"><meta name="color-scheme" content="light">` +
    `<link rel="icon" href="${ICON}">` + FONTS.map((f) => `<link rel="preload" href="${f}" as="font" type="font/woff2" crossorigin>`).join("") +
    `<style>${CSS}</style><script nonce="${n}">${HEAD}</script>${head.replaceAll("{nonce}", n)}</head><body>${body}` +
    `<p id="live" class="sr" aria-live="polite"></p>` +
    (data ? `<script type="application/json" id="bk">${jsonData(data)}</script><script nonce="${n}">${SCRIPTS[data.p]}</script>` : "") +
    `</body></html>`;
  const timing = started ? `render;dur=${Math.max(0, Date.now() - started)}` : "render";
  return { status, headers: headers(n, { "server-timing": timing, ...extra }), html };
}

const typeData = (type) => ({ slug: type.slug, title: type.title, minutes: type.minutes, places: type.places || [], hostZone: type.hostZone });

export function profile(view) {
  const started = Date.now(), now = Date.now();
  const { host = {}, types = [], guest = null } = view || {};
  const z = zoneOf({ ...view, type: types[0] }), loc = localeOf(view);
  const rows = types.map((type) => `<li><a class="type" href="${esc(page(host.handle, type.slug))}"><span><b>${esc(type.title)}</b>` +
    `<small>${esc(type.minutes)} min · ${type.nextSlot ? `Next: ${t(type.nextSlot.start, "w", z, loc, now)}` : "No times open"}</small></span><span aria-hidden="true">›</span></a></li>`).join("");
  const body = `<main class="w narrow"><h1>${esc(host.name || "Book a time")}</h1>${guestBars(guest, z, loc, now, { asWho: false })}` +
    (types.length ? `<ul class="types" data-rl>${rows}</ul><div data-rl>${zoneLink(z, nextTime(guest, now) ? "Time zone" : "Change")}</div>` : '<p class="none">No times open</p>') +
    `</main>${footer(guest)}${zonesDialog(now)}`;
  const spec = `<script type="speculationrules" nonce="{nonce}">${jsonData({ prefetch: [{ where: { href_matches: `/${host.handle}/*` }, eagerness: "moderate" }] })}</script>`;
  return shell({ title: host.name || "Book", body, zone: z, loc, started, head: spec,
    data: { p: "profile", z, l: loc, h: { name: host.name, handle: host.handle }, ty: { hostZone: types[0]?.hostZone }, za: ALIASES } });
}

export function times(view) {
  const started = Date.now(), now = Date.now();
  const { host = {}, type = {}, slots = [], guest = null, turnstileSiteKey = null, connect = null, busy = null, csrf = "", canEmail = true, otherTypes = false } = view || {};
  const z = zoneOf(view), loc = localeOf(view), len = (type.minutes || 30) * 60000;
  const busyMs = (busy || []).map((b) => [Date.parse(b.start), Date.parse(b.end)]);
  const allStarts = slots.map((s) => Date.parse(s.start)).filter((s) => Number.isFinite(s)).sort((a, b) => a - b);
  const starts = K.free(allStarts, len, busyMs);
  const ds = K.days(starts, z), first = ds[0];
  const g = known(guest), base = page(host.handle, type.slug);
  const side = `<div class="side">${hostLine(host)}<h1>${esc(type.title)}</h1><p class="meta">${metaLine(type)}</p>` + guestBars(guest, z, loc, now) +
    (first ? `<button type="button" class="btn soon" id="soon" data-s="${starts[0]}" data-rl><span>Soonest</span>${t(new Date(starts[0]).toISOString(), "w", z, loc, now)}</button>` : "") +
    `<div data-rl>${dayPicker(ds, first?.k, loc)}</div></div>`;
  const main = `<div data-rl><div class="row"><h2 id="day">${first ? esc(K.dayName(first.k, loc)) : ""}</h2>${zoneLink(z, nextTime(guest, now) ? "Time zone" : "Change")}</div>` +
    timesGrid(first, z, loc) + `<p class="none" id="none"${starts.length ? " hidden" : ""}>No times open</p>` +
    (otherTypes && host.handle ? `<p class="more" id="others"${starts.length ? " hidden" : ""}><a class="lk" href="${esc(`/${encodeURIComponent(host.handle)}`)}">Other meeting types</a></p>` : "") +
    (busy ? `<p class="more" id="fc">Hiding your busy times · <button type="button" class="lk" id="all-t">Show all times</button></p>` : connect?.url ? `<p class="more" id="fc"><a class="lk" href="${href(connect.url)}">Only times I'm free</a></p>` : "") +
    `<p class="err" id="ferr" role="alert" hidden></p></div>`;
  const body = `<main class="w"><div class="cols">${side}${main}</div><div id="ts"></div></main>${footer(guest)}${SHEET}${zonesDialog(now)}${bookForm(type)}`;
  return shell({
    title: `${type.title || "Book"} · ${host.name || ""}`, body, zone: z, loc, started,
    data: {
      p: "times", z, l: loc, h: { name: host.name, handle: host.handle }, ty: typeData(type), mail: canEmail !== false, za: ALIASES,
      g: g ? { state: g.state, name: g.name, email: g.email, phone: g.phone || "" } : null,
      s: K.pack(starts), ...(busy ? { a: K.pack(allStarts) } : {}), ts: turnstileSiteKey || null, c: csrf,
      u: { book: `${base}/book`, slots: `${base}/slots`, undo: "/b/undo", notMe: "/b/not-me" },
    },
  });
}

function bookForm(type) {
  const places = type.places || [];
  const field = (name, label, attrs) => `<label${name === "phone" ? ' id="pl"' : ""}>${label}<input name="${name}" ${attrs} aria-describedby="e-${name}"><span class="err" id="e-${name}" hidden></span></label>`;
  return `<template id="tf"><form class="sh" id="f" novalidate><header><div><h2 id="sheet-t"></h2><p class="zone"></p></div><button type="button" class="x" data-x aria-label="Close">×</button></header>` +
    field("name", "Name", 'autocomplete="name" maxlength="80" required enterkeyhint="next"') +
    field("email", "Email", 'type="email" inputmode="email" autocomplete="email" autocapitalize="off" spellcheck="false" maxlength="254" required enterkeyhint="go"') +
    (places.length > 1 ? `<fieldset class="places"><legend>Where</legend>${places.map((p, i) => `<label class="pl"><input type="radio" name="place" value="${esc(p.id)}"${i ? "" : " checked"}><span>${esc(p.label)}</span></label>`).join("")}</fieldset>` : "") +
    (places.some((p) => p.kind === "phone_host_calls") ? field("phone", "Phone", 'type="tel" inputmode="tel" autocomplete="tel" maxlength="32" required enterkeyhint="go"') : "") +
    `<p id="nb"><button type="button" class="lk" data-note>Add a note</button></p><label id="nl" hidden>Note<textarea name="note" maxlength="1000"></textarea></label>` +
    `<p class="err" id="e-all" role="alert" hidden></p><div id="ts2"></div><button class="btn book">Book</button></form></template>`;
}

export function confirmed(view) {
  const started = Date.now(), now = Date.now();
  const { host = {}, type = {}, booking = {}, guest = null, csrf = "", canEmail = true } = view || {};
  const z = zoneOf(view), loc = localeOf(view);
  const left = booking.undoMs != null ? booking.undoMs : booking.undoUntil ? Date.parse(booking.undoUntil) - now : 0;
  const undo = left > 0 ? `<div class="undo"><i style="animation-duration:${left}ms"></i><button type="button" class="btn" data-undo>Undo</button></div>` : "";
  const body = `<main class="w narrow"><div class="sh card panel" id="c" data-rl>${K.card({ booking, zone: z, loc, host, type, pending: booking.status === "pending", mail: canEmail !== false })}${undo}</div></main>${footer(guest)}`;
  const bye = `<h1 tabindex="-1">Undone</h1><p class="stack"><a class="btn" href="${esc(page(host.handle, type.slug))}">Pick another time</a></p>`;
  return shell({ title: `Booked · ${type.title || ""}`, body, zone: z, loc, started, extra: { "cache-control": "no-store" },
    data: { p: "confirmed", z, l: loc, h: { name: host.name }, ty: typeData(type), b: { ...booking, undoUntil: left > 0 ? new Date(now + left).toISOString() : null },
      c: csrf, u: { undo: "/b/undo" }, bye } });
}

export function manage(view) {
  const started = Date.now(), now = Date.now();
  const { host = {}, type = {}, booking = {}, slots = [], guest = null, csrf = "", canEmail = true } = view || {};
  const z = zoneOf(view), loc = localeOf(view);
  const cur = Date.parse(booking.start);
  const starts = [...new Set([...slots.map((s) => Date.parse(s.start)), cur].filter((s) => Number.isFinite(s) && s > now))].sort((a, b) => a - b);
  const ds = K.days(starts, z), first = ds.find((d) => d.s.includes(cur)) || ds[0];
  const url = String(booking.manageUrl || "");
  const side = `<div class="side">${hostLine(host)}<h1>${esc(type.title)}</h1><p class="meta">${metaLine(type)}</p>` +
    `<div class="sh card panel" id="mine" data-rl>${K.card({ booking, zone: z, loc, host, type, head: "Your time", headId: "mine-t", mail: canEmail !== false })}</div><div data-rl>${dayPicker(ds, first?.k, loc)}</div></div>`;
  const main = `<div><section class="sec" id="change" data-rl><div class="row"><h2 id="day">${first ? esc(K.dayName(first.k, loc)) : ""}</h2>${zoneLink(z)}</div>` +
    timesGrid(first, z, loc, cur) + `</section>` +
    `<section class="sec" id="cancel"><div class="stack"><button type="button" class="btn ghost" id="cx">Cancel time</button>` +
    `<div id="cxf" class="stack" hidden><label>Reason (optional)<textarea maxlength="1000"></textarea></label><p class="err" id="cxerr" role="alert" hidden></p><button type="button" class="btn" id="cxgo">Cancel time</button></div></div></section></div>`;
  const body = `<main class="w"><div class="cols">${side}${main}</div></main>${footer(guest)}${SHEET}${zonesDialog(now)}`;
  const bye = `<h1 tabindex="-1">Cancelled</h1><p class="meta">${esc(K.firstName(host.name))} knows.</p><p class="stack"><a class="btn" href="${esc(page(host.handle, type.slug))}">Book another time</a></p>`;
  return shell({
    title: `${type.title || "Your time"} · ${host.name || ""}`, body, zone: z, loc, started, extra: { "cache-control": "no-store" },
    data: { p: "manage", z, l: loc, h: { name: host.name, handle: host.handle }, ty: typeData(type), mail: canEmail !== false, za: ALIASES,
      s: K.pack(starts), cur, b: booking, c: csrf, bye, u: { move: `${url}/move`, cancel: `${url}/cancel`, undo: "/b/undo" } },
  });
}

export function cancelled(view) {
  const started = Date.now(), now = Date.now();
  const { host = {}, type = {}, booking = {} } = view || {};
  const z = zoneOf(view), loc = localeOf(view);
  const body = `<main class="w narrow"><h1>Cancelled</h1><p class="meta" data-rl>${esc(type.title)}${host.name ? ` with ${esc(host.name)}` : ""}, ${booking.start ? t(booking.start, "dt", z, loc, now) : ""}</p>` +
    `<p class="stack"><a class="btn" href="${esc(page(host.handle, type.slug))}">Book another time</a></p></main>${footer(null)}`;
  return shell({ title: "Cancelled", body, zone: z, loc, started, extra: { "cache-control": "no-store" }, data: { p: "cancelled", z, l: loc } });
}

export function notTaking(view) {
  const host = view?.host || {};
  const body = `<main class="w narrow"><h1>${esc(K.firstName(host.name) || "This person")} isn't taking bookings right now</h1></main>${footer(null)}`;
  return shell({ title: host.name || "Not taking bookings", body, started: Date.now() });
}

export function notFound() {
  const body = `<main class="w narrow"><h1>Nothing here</h1><p class="meta">Check the link.</p></main>${footer(null)}`;
  return shell({ title: "Nothing here", body, status: 404, started: Date.now() });
}

export function serverError(view) {
  const to = typeof view?.retryUrl === "string" && K.samePath(view.retryUrl) ? href(view.retryUrl) : "";
  const body = `<main class="w narrow"><h1>Something went wrong</h1><p class="meta">Try again in a moment.</p><p class="stack"><a class="btn" href="${to}">Try again</a></p></main>${footer(null)}`;
  return shell({ title: "Something went wrong", body, status: 500, started: Date.now(), extra: { "cache-control": "no-store" } });
}

export function rateLimited(view) {
  const to = typeof view?.retryUrl === "string" && K.samePath(view.retryUrl) ? href(view.retryUrl) : "";
  const body = `<main class="w narrow"><h1>Too many requests</h1><p class="meta">Wait a moment and try again.</p><p class="stack"><a class="btn" href="${to}">Try again</a></p></main>${footer(null)}`;
  return shell({ title: "Too many requests", body, status: 429, started: Date.now(), extra: { "cache-control": "no-store" } });
}

export function manageEnded(view) {
  const { host = {}, type = null, reason = "expired" } = view || {};
  const copy = reason === "taken"
    ? ["That time was taken", "This booking didn't go through."]
    : reason === "failed"
      ? ["Booking didn't go through", "Something went wrong while saving it."]
      : ["This time has passed", "This booking can no longer be changed."];
  const to = host?.handle ? (type?.slug ? page(host.handle, type.slug) : `/${encodeURIComponent(host.handle)}`) : "";
  const body = `<main class="w narrow"><h1>${esc(copy[0])}</h1><p class="meta">${esc(copy[1])}</p>` +
    (to ? `<p class="stack"><a class="btn" href="${esc(to)}">Book another time</a></p>` : "") + `</main>${footer(null)}`;
  return shell({ title: copy[0], body, status: 200, started: Date.now(), extra: { "cache-control": "no-store" } });
}

const EMAIL = /^[^\s@<>()[\]\\,;:"]{1,64}@[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)+$/;

export function code(view) {
  const { email = "", csrf = "", returnTo = null, turnstileSiteKey = null, known = false, forgetBrowser = false } = view || {};
  const knownEmail = typeof email === "string" && email.length <= 254 && EMAIL.test(email) ? email : "";
  const ret = typeof returnTo === "string" && K.samePath(returnTo) ? returnTo : "/";
  const forForget = ret === "/b/forget";
  const heading = forForget ? "Forget me" : "Verify your email";
  const intro = forForget
    ? knownEmail ? `Verify ${knownEmail} to erase your Banana record.` : "Verify your email to erase your Banana record."
    : knownEmail ? `Send a 6-digit code to ${knownEmail}.` : "Enter your email for a 6-digit code.";
  const emailField = knownEmail ? "" : '<label>Email<input id="ce" name="email" type="email" inputmode="email" autocomplete="email" autocapitalize="off" spellcheck="false" maxlength="254" required autofocus aria-describedby="cerr"></label>';
  const browserBtn = forgetBrowser ? '<button type="button" class="btn ghost" id="fgb">Forget this browser</button>' : "";
  const body = `<main class="w narrow"><h1 id="ct">${heading}</h1><p class="meta" id="csub">${esc(intro)}</p>` +
    `<form id="rq" class="stack" novalidate>${emailField}<button type="submit" class="btn" id="send">Send code</button>${browserBtn}</form>` +
    `<div id="cstep" hidden><div class="code"><input id="cd" name="code" autocomplete="one-time-code" inputmode="numeric" pattern="[0-9]*" maxlength="6" aria-label="6-digit code" aria-describedby="cerr">` +
    `<div class="bx" aria-hidden="true">${"<span></span>".repeat(6)}</div></div>` +
    `<p><button type="button" class="lk" id="resend">Send a new code</button>${knownEmail ? "" : ' <button type="button" class="lk" id="change-email">Change email</button>'}</p></div>` +
    `<p class="err" id="cerr" role="alert"></p><div id="ts"></div></main>${footer(null)}`;
  return shell({ title: heading, body, started: Date.now(), extra: { "cache-control": "no-store" },
    data: { p: "code", email: knownEmail, known: Boolean(known && knownEmail), c: csrf, ts: turnstileSiteKey || null,
      u: { verify: "/b/code/verify", code: "/b/code", forget: "/b/forget", ret } } });
}

export function forget(view) {
  const { guest = null, upcomingCount = 0, csrf = "", scope = "account" } = view || {};
  const n = Number(upcomingCount) || 0;
  const cost = scope === "browser" ? "Clears your saved details on this browser."
    : n > 1 ? `Your ${n} upcoming times stay on the hosts' calendars. Reminders stop.`
      : n === 1 ? "Your upcoming time stays on the host's calendar. Reminders stop."
        : "Banana forgets your name, email and number.";
  const body = `<main class="w narrow"><h1>Forget me</h1><p class="meta">${esc(cost)}</p>` +
    `<div class="stack"><p class="err" id="fgerr" role="alert" hidden></p><button type="button" class="btn" id="fg">Forget me</button></div></main>${footer(null)}`;
  return shell({ title: "Forget me", body, started: Date.now(), extra: { "cache-control": "no-store" },
    data: { p: "forget", c: csrf, g: known(guest) ? { state: guest.state } : null, u: { forget: "/b/forget" } } });
}
