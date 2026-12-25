/* eslint-disable no-undef, no-unused-vars */

export function core(K, D) {
  const doc = document, $ = (s) => doc.querySelector(s), U = D.u || {}, ty = D.ty || {}, host = D.h || {};
  const dur = (ty.minutes || 30) * 60000, spots = ty.places || [], H = [];
  const store = (k, v) => { try { if (v === undefined) return localStorage.getItem(k); localStorage.setItem(k, v); } catch (e) { return null; } };
  const device = K.zoneOk(Intl.DateTimeFormat().resolvedOptions().timeZone);
  let zone = K.zoneOk(store("bk.zone")) || device || D.z || "UTC";
  const loc = undefined, live = $("#live"), sheet = $("#sheet"), sheetLive = sheet && sheet.querySelector("#sheet-live");
  let sayTimer = 0;
  const say = (t, a) => {
    const set = (v) => {
      const el = sheet && sheet.open && sheetLive ? sheetLive : live;
      if (!el) return;
      if (el === sheetLive) { el.setAttribute("role", a ? "alert" : "status"); el.setAttribute("aria-live", a ? "assertive" : "polite"); }
      el.textContent = v;
    };
    clearTimeout(sayTimer);
    set("");
    sayTimer = setTimeout(() => set(t), 50);
  };
  let g = D.g && D.g.state !== "none" && D.g.name && D.g.email ? D.g : null, cur = null;
  const api = (url, body, keep) => fetch(url, body === undefined ? { credentials: "same-origin" } : {
    method: "POST", keepalive: !!keep, credentials: "same-origin",
    headers: { "content-type": "application/json", "x-csrf-token": D.c || "" }, body: JSON.stringify(body),
  }).then((r) => r.text().then((t) => {
    let j = null;
    try { j = t ? JSON.parse(t) : null; } catch (e) { j = null; }
    const c = (r.headers && r.headers.get("x-csrf-token")) || (j && j.csrf);
    if (c) D.c = c;
    return { s: r.status, j };
  }), () => ({ s: 0, j: null }));
  const iso = (s) => new Date(s).toISOString();
  const ok = (r) => r.s === 200 || r.s === 204;
  const oops = (r) => (r.s === 429 ? "Too many tries. Wait a minute." : r.s ? "That didn't work. Try again." : "No connection. Try again.");
  function relabel() {
    for (const el of doc.querySelectorAll("time[data-f]")) {
      const t = Date.parse(el.dateTime), f = el.dataset.f;
      el.textContent = (f === "w" ? K.when(t, zone, loc, Date.now()) + " " : K.day(t, zone, loc) + ", ") + K.time(t, zone, loc);
    }
    for (const el of doc.querySelectorAll("[data-zn]")) el.textContent = K.zoneName(zone);
  }
  let starts = D.s ? K.unpack(D.s) : [], ds = [], sel = null;
  const calEl = $("#cal"), gridEl = $("#grid");
  function draw() {
    if (!gridEl) return;
    ds = K.days(starts, zone);
    if (!ds.some((d) => d.k === sel)) sel = (ds.find((d) => d.s.indexOf(D.cur) >= 0) || ds[0] || {}).k || null;
    pick(sel, false, true);
    const soon = $("#soon");
    if (soon) { soon.hidden = !starts.length; if (starts.length) { soon.dataset.s = starts[0]; $("#soon time").textContent = K.when(starts[0], zone, loc, Date.now()) + " " + K.time(starts[0], zone, loc); } }
    const none = $("#none");
    if (none) none.hidden = !!starts.length;
    const others = $("#others");
    if (others) others.hidden = !!starts.length;
  }
  function month(m, focusLabel) {
    if (!calEl) return;
    calEl.innerHTML = K.cal(ds, sel, loc, m);
    if (focusLabel) {
      const h = calEl.querySelector("h3");
      if (h) say(h.textContent);
      const f = calEl.querySelector('.mn[aria-label="' + focusLabel + '"]:not(:disabled)') ||
        calEl.querySelector('.d:not(:disabled):not([tabindex="-1"])') ||
        calEl.querySelector(".d:not(:disabled)") ||
        calEl.querySelector(".mn:not(:disabled)");
      if (f) f.focus();
    }
  }
  function pick(k, focus, redraw) {
    sel = k;
    const d = ds.find((x) => x.k === k);
    const n = d ? d.s.length : 1;
    gridEl.style.setProperty("--r2", Math.ceil(n / 2));
    gridEl.style.setProperty("--r", Math.ceil(n / 3));
    gridEl.style.setProperty("--r4", Math.ceil(n / 4));
    gridEl.innerHTML = K.grid(d, zone, loc, D.cur);
    $("#day").textContent = k ? K.dayName(k, loc) : "";
    const curBtn = !redraw && k && calEl && calEl.querySelector('.d[data-k="' + k + '"]:not(:disabled)');
    if (curBtn) {
      for (const el of calEl.querySelectorAll(".d:not(:disabled)")) {
        const on = el === curBtn;
        el.setAttribute("aria-pressed", on ? "true" : "false");
        if (on) el.removeAttribute("tabindex");
        else el.setAttribute("tabindex", "-1");
      }
      if (focus) curBtn.focus();
      return;
    }
    month(k ? k.slice(0, 7) : null);
    const b = k && calEl && calEl.querySelector('.d[data-k="' + k + '"]');
    if (b && focus) b.focus();
  }
  if (D.cur && starts.indexOf(D.cur) < 0) starts = starts.concat(D.cur).sort((a, b) => a - b);
  ds = K.days(starts, zone);
  const on0 = $(".d[aria-pressed=true]");
  sel = on0 ? on0.dataset.k : null;
  try { if (zone !== D.z || Intl.DateTimeFormat().resolvedOptions().locale !== D.l) { relabel(); draw(); } } finally { doc.documentElement.classList.remove("rz"); }
  setInterval(() => {
    const n = starts.filter((s) => s > Date.now() || s === D.cur);
    if (n.length !== starts.length) { starts = n; draw(); }
  }, 60000);
  doc.addEventListener("click", (e) => {
    const t = e.target.closest("button,a,dialog");
    if (!t) return;
    if (t.tagName === "DIALOG") { if (e.target === t) t.close(); return; }
    for (const h of H) if (h(t, t.dataset)) return;
  });
  H.push((t, d) => {
    if (d.k) { pick(d.k, true); if (innerWidth < 768) $("#day").scrollIntoView({ block: "start", behavior: matchMedia("(prefers-reduced-motion: reduce)").matches ? "auto" : "smooth" }); return 1; }
    if (d.m) return month(d.m, t.getAttribute("aria-label")), 1;
    if ("x" in d) return t.closest("dialog").close(), 1;
    if (d.copy) return navigator.clipboard.writeText(d.copy).then(() => { t.textContent = "Copied"; say("Copied"); setTimeout(() => { t.textContent = "Copy"; }, 2000); }), 1;
    if (t.id === "notyou") { g = null; api(U.notMe || "/b/not-me", {}); $("#as").remove(); const s = $("#soon") || $("#grid .t"); if (s) s.focus(); return 1; }
  });
  doc.addEventListener("keydown", (e) => {
    const n = { ArrowRight: 1, ArrowLeft: -1, ArrowDown: 7, ArrowUp: -7 }[e.key];
    if (!n || !e.target.dataset || !e.target.dataset.k) return;
    e.preventDefault();
    const from = e.target.dataset.k, i = ds.findIndex((d) => d.k === from), want = K.step(from, n);
    const to = Math.abs(n) === 1 ? (i >= 0 ? ds[i + n] : null) : n > 0 ? ds.find((d) => d.k >= want) : ds.slice().reverse().find((d) => d.k <= want);
    if (to) pick(to.k, true);
  });
}

export function zones() {
  const zd = $("#zones"), zl = [];
  const ALIAS = {}, base = $("#zl").innerHTML;
  (D.za || "").split("|").forEach((x) => { const i = x.indexOf(":"); ALIAS[x.slice(0, i)] = x.slice(i + 1); });
  const off = (z) => { const m = K.offset(Date.now(), z), a = Math.abs(m); return "GMT" + (m ? (m < 0 ? "-" : "+") + Math.floor(a / 60) + (a % 60 ? ":" + String(a % 60).padStart(2, "0") : "") : ""); };
  const row = (z, sub) => '<li><button type="button" data-z="' + K.esc(z) + '">' + K.esc(K.city(z)) + (sub ? "<small>" + K.esc(sub) + "</small>" : "") + "</button></li>";
  function search(q) {
    if (!zl.length) {
      const seen = {};
      for (const z0 of (Intl.supportedValuesOf ? Intl.supportedValuesOf("timeZone") : []).concat("UTC")) {
        const z = K.zoneOk(z0);
        if (z && !seen[z]) { seen[z] = 1; zl.push({ z, o: off(z), h: " " + (z.replace(/[/_]/g, " ") + " " + (ALIAS[z] || "") + " " + off(z)).toLowerCase() }); }
      }
    }
    const w = q.toLowerCase().split(/\s+/).filter(Boolean);
    let h = "", n = 0;
    if (!w.length) {
      h = (device ? '<li class="og">This device</li>' + row(device, off(device)) : "") +
        (ty.hostZone && ty.hostZone !== device ? '<li class="og">' + K.esc(K.firstName(host.name)) + "</li>" + row(ty.hostZone, off(ty.hostZone)) : "") + base;
    } else {
      const top = (x) => " " + K.city(x.z).toLowerCase() + " " + (ALIAS[x.z] || "") + " ";
      const rank = (x) => (w.every((s) => top(x).indexOf(" " + s + " ") >= 0) ? 0 : w.every((s) => top(x).indexOf(" " + s) >= 0) ? 1 : w.every((s) => x.h.indexOf(" " + s) >= 0) ? 2 : 3);
      for (const x of zl.map((x) => [rank(x), x]).filter((a) => a[0] < 3).sort((a, b) => a[0] - b[0]).map((a) => a[1])) if (n++ < 60) h += row(x.z, x.o);
    }
    $("#zl").innerHTML = h || '<li class="none">No match</li>';
    for (const z of [device, ty.hostZone]) [].slice.call(doc.querySelectorAll('#zl [data-z="' + z + '"]'), 1).forEach((x) => x.parentNode.remove());
    const b = $('#zl [data-z="' + zone + '"]');
    if (b) b.setAttribute("aria-current", "true");
  }
  H.push((t, d) => {
    if (t.id === "zc") { zd.showModal(); const i = $("#zq"); i.value = ""; search(""); return i.focus(), 1; }
    if (!d.z) return;
    zone = d.z;
    store("bk.zone", zone);
    zd.close();
    relabel();
    draw();
    if (typeof summary === "function") summary();
    return say("Times in " + K.zoneName(zone)), 1;
  });
  doc.addEventListener("input", (e) => { if (e.target.id === "zq") search(e.target.value); });
}

export function sheetPart() {
  const sheetBody = sheet.querySelector("#sheet-body") || sheet;
  const sheetHead = () => sheet.querySelector("#sheet-t");
  const focusHead = () => { const h = sheetHead(); if (h) h.focus(); };
  let opener = null;
  function openSheet() {
    if (!sheet.open) {
      if (!opener || opener === doc.body) opener = doc.activeElement;
      sheet.showModal();
    }
    fit();
  }
  function pop(html) {
    sheetBody.innerHTML = html;
    openSheet();
  }
  function fit() {
    const v = window.visualViewport;
    if (v && sheet.open) sheet.style.marginBottom = Math.max(0, innerHeight - v.height - v.offsetTop) + "px";
  }
  if (window.visualViewport) visualViewport.addEventListener("resize", fit);
  sheet.addEventListener("close", () => {
    const b = opener;
    opener = null;
    if (b && b !== doc.body && b.isConnected && !b.disabled) return b.focus();
    const f = $("#grid button.t") || $("#day");
    if (f) { if (f.id === "day") f.tabIndex = -1; f.focus(); }
  });
  function patch(card, html) {
    const inCard = card.contains(doc.activeElement), tmp = doc.createElement("div");
    tmp.innerHTML = html;
    function reconcile(parent, next) {
      const keyed = r => new Map(Array.from(r.children, (el, i) => [el.id || el.getAttribute("class") || i, el]));
      const existing = keyed(parent), wanted = keyed(next);
      for (const [key, el] of existing) if (!wanted.has(key)) el.remove();
      let at = parent.firstElementChild;
      for (const [key, fresh] of wanted) {
        const el = existing.get(key);
        if (!el) { parent.insertBefore(fresh, at); continue; }
        if (el !== at) parent.insertBefore(el, at); else at = at.nextElementSibling;
        if (el.isEqualNode(fresh) || (key === "link" && el.firstChild.isEqualNode(fresh.firstChild))) continue;
        if (key === "acts" || key === "undo") reconcile(el, fresh);
        else if (key === "sheet-t") el.textContent = fresh.textContent;
        else el.replaceWith(fresh);
      }
    }
    reconcile(card, tmp);
    if (inCard && !card.contains(doc.activeElement)) { const to = card.querySelector(".x") || sheetHead(); if (to) to.focus(); }
  }
  function shown(o) {
    const b = o.b, left = o.state === "held" && b.status !== "cancelled" ? o.until - Date.now() : 0, open = (o.state === "sending" || left > 0) && b.status !== "cancelled";
    const html = (open ? "" : '<button type="button" class="x" data-x aria-label="Close">×</button>') +
      K.card({ booking: b, zone, loc, host, type: ty, pending: b.status !== "confirmed", moved: o.moved, sending: o.state === "sending", mail: D.mail, headId: "sheet-t" }) +
      (open ? '<div class="undo">' + (left > 0 ? '<i style="animation-duration:' + left + 'ms"></i>' : "") + '<button type="button" class="btn" data-undo>Undo</button>' +
        (o.edit ? '<button type="button" class="lk" data-edit>Edit</button>' : "") + "</div>" : "");
    const card = sheetBody.querySelector("#c");
    if (card) { patch(card, html); openSheet(); } else pop('<div class="sh card" id="c">' + html + "</div>");
    clearTimeout(o.timer);
    if (left > 0) o.timer = setTimeout(() => { if (cur === o && sheet.open && o.state !== "undone") shown(o); }, left + 30);
  }
  function held(o, b) {
    Object.assign(o.b, b);
    o.state = "held";
    o.until = Date.now() + Math.max(0, Math.min(15000, b.undoMs != null ? b.undoMs : b.undoUntil ? Date.parse(b.undoUntil) - Date.now() : 5000));
    if (cur === o && sheet.open) shown(o);
  }
  function notice(text) {
    pop('<div class="sh"><header><h2 id="sheet-t" tabindex="-1">' + K.esc(text) + '</h2><button type="button" class="x" data-x aria-label="Close">×</button></header></div>');
    focusHead();
  }
  function taken(o, near) {
    const n = (near || []).map((x) => Date.parse(x.start)).filter((x) => x > Date.now());
    if (!n.length) {
      pop('<div class="sh"><header><h2 id="sheet-t" tabindex="-1">That time just went</h2><button type="button" class="x" data-x aria-label="Close">×</button></header>' +
        '<p class="meta">Pick another day or refresh open times.</p><p class="two"><button type="button" class="btn" data-refresh>Refresh times</button>' +
        '<button type="button" class="btn ghost" data-x>Pick another day</button></p></div>');
      sheet.det = o.det;
      focusHead();
      return;
    }
    pop('<div class="sh"><header><h2 id="sheet-t" tabindex="-1">That time just went. Nearest:</h2><button type="button" class="x" data-x aria-label="Close">×</button></header>' +
      '<div class="grid near">' + n.map((x) => '<button type="button" class="t" data-n="' + x + '">' + K.esc(K.day(x, zone, loc) + ", " + K.time(x, zone, loc)) + "</button>").join("") + "</div></div>");
    sheet.det = o.det;
    focusHead();
  }
  H.push((t, d) => {
    if (d.s) opener = t;
    if (d.s) return tap(+d.s), 1;
    if (d.n) return retry(+d.n), 1;
    if ("refresh" in d) { sheet.close(); if (typeof fresh === "function" && U.slots) fresh(""); else location.reload(); return 1; }
    if (!("undo" in d || "edit" in d) || !cur) return;
    cur.state = "undone";
    say("Undone");
    return revert(cur, "edit" in d), 1;
  });
}

export function bookPart() {
  const ikeys = {};
  let draft = null, allStarts = D.a ? K.unpack(D.a) : null, freeStarts = starts, showAll = false, lastQ = "", refreshID = 0;
  const placeOf = (id) => spots.find((p) => p.id === id) || spots[0] || null;
  const needsPhone = (id) => { const p = placeOf(id); return !!p && p.kind === "phone_host_calls"; };
  const uid = () => (crypto.randomUUID ? crypto.randomUUID() : String(Math.random()).slice(2) + Date.now());
  const ERR = { name: "Add your name", email: "Check your email", phone: "Add your number" };
  const typed = (f) => { const v = {}; for (const kv of new FormData(f)) v[kv[0]] = String(kv[1]).trim(); return v; };
  sheet.addEventListener("close", () => { const f = $("#f"); if (f) draft = typed(f); });
  function form(s, v, err) {
    v = v || {};
    err = err || {};
    pop($("#tf").innerHTML);
    sheet.dataset.s = s;
    const f = $("#f"), el = f.elements;
    sheetHead().textContent = K.day(s, zone, loc) + ", " + K.range(s, s + dur, zone, loc);
    f.querySelector(".zone").textContent = K.zoneName(zone);
    if (el.place && v.place) el.place.value = v.place;
    for (const n of ["name", "email", "phone", "note"]) {
      const i = el[n], e = $("#e-" + n);
      if (!i) continue;
      i.value = v[n] || "";
      if (e && err[n]) { e.textContent = err[n]; e.hidden = false; i.setAttribute("aria-invalid", "true"); }
    }
    if (v.note) showNote();
    if (err.all) { const a = $("#e-all"); a.textContent = err.all; a.hidden = false; }
    phone();
    const first = f.querySelector("[aria-invalid]") || [].slice.call(f.querySelectorAll("input:not([type=radio]):not([disabled])")).find((i) => !i.value);
    (first || f.querySelector(".book")).focus();
    tsInto("#ts2");
  }
  function phone() {
    const f = $("#f"), l = $("#pl");
    if (!l) return;
    const on = needsPhone(f.elements.place ? f.elements.place.value : spots[0] && spots[0].id);
    l.hidden = !on;
    f.elements.phone.disabled = !on;
  }
  function showNote() {
    $("#nb").hidden = true;
    $("#nl").hidden = false;
  }
  function tap(s) {
    const p = spots[0] && spots[0].id;
    mark(s);
    if (g && !(needsPhone(p) && !g.phone)) reserve(s, { name: g.name, email: g.email, phone: g.phone || "", place: p }, true);
    else form(s, draft || g || (cur && cur.det));
  }
  function retry(s) {
    if (!(sheet.det && sheet.det.email)) return tap(s);
    mark(s);
    reserve(s, sheet.det, !!g);
  }
  function mark(s) {
    for (const b of gridEl.querySelectorAll(".t.on")) b.classList.remove("on");
    const b = s && gridEl.querySelector('[data-s="' + s + '"]');
    if (b) b.classList.add("on");
  }
  function reserve(s, det, oneTap, check, also) {
    const skip = !check && g && det.email.toLowerCase() === g.email.toLowerCase();
    if (D.ts && !skip && !dead && needs && !tok) return form(s, det, { all: "Pass the check first" });
    const k = s + "|" + det.email, key = (ikeys[k] = ikeys[k] || uid()), p = placeOf(det.place);
    const o = (cur = { s, det, state: "sending", edit: oneTap,
      b: { start: iso(s), end: iso(s + dur), place: p, placeDetail: needsPhone(det.place) ? det.phone : null, guestEmail: det.email } });
    draft = null;
    shown(o);
    focusHead();
    (skip ? Promise.resolve("") : token()).then((tk) => api(U.book, { key, start: iso(s), place: p && p.id, name: det.name, email: det.email, phone: det.phone || undefined,
      note: det.note || undefined, zone, turnstile: tk, also: also || undefined }, true)).then((r) => {
      const b = r.j && r.j.booking;
      if (o.state === "undone") return r.s === 200 && b && (Object.assign(o.b, b), undoLate(o));
      if (r.s === 200 && b) {
        held(o, b);
        say("Booked, " + K.day(s, zone, loc) + " " + K.time(s, zone, loc));
        return follow(o, 0);
      }
      cur = null;
      mark(null);
      const j = r.j || {};
      if (r.s === 400 && j.field === "turnstile" && skip) return reserve(s, det, oneTap, true, also);
      if (r.s === 409 && j.existing) return ask(s, det, oneTap, j.existing);
      if (r.s === 409 && j.error) return notice(K.firstName(host.name) + " isn't taking bookings right now");
      if (r.s === 409) return gone(s), taken(o, j.nearest || []);
      const e = {};
      if (r.s === 400 && j.field === "turnstile") e.all = "That check didn't pass. Try again.";
      else if (r.s === 400 && j.field) e[j.field] = ERR[j.field] || "Check this"; else e.all = oops(r);
      form(s, det, e);
    });
  }
  function follow(o, n) {
    const url = o.b.statusUrl, wait = n ? n === 1 ? Math.max(1000, o.until - Date.now() + 1000) : 3000 : 2000;
    if (!url || n > 4) return;
    setTimeout(() => api(url).then((r) => {
      const b = r.j && r.j.booking;
      if (o.state === "undone") return;
      if (r.s === 200 && b) {
        Object.assign(o.b, b);
        if (b.status === "taken" || b.status === "failed") return (cur = null), gone(o.s), taken(o, b.nearest || []);
        if (cur === o && sheet.open) shown(o);
        if (b.status === "cancelled") return say("Cancelled");
        if (b.invite === "sent" && b.meet !== "pending") return say("Invite sent");
      }
      follow(o, n + 1);
    }), wait);
  }
  function gone(s) {
    starts = starts.filter((x) => x !== s);
    freeStarts = freeStarts.filter((x) => x !== s);
    if (allStarts) allStarts = allStarts.filter((x) => x !== s);
    draw();
  }
  const unbook = (b) => api(U.undo, { manage: String(b.manageUrl || "").split("/").pop() });
  const undoLate = (o) => unbook(o.b).then((r) => {
    if (ok(r)) return;
    o.state = "held";
    o.until = 0;
    cur = o;
    shown(o);
    focusHead();
    follow(o, 0);
    say(r.s === 409 ? "Too late to undo" : oops(r), true);
  });
  function revert(o, edit) {
    if (o.b.manageUrl) undoLate(o);
    mark(null);
    if (edit || !o.edit) return form(o.s, o.det);
    cur = null;
    sheet.close();
  }
  function ask(s, det, oneTap, ex) {
    const at = Date.parse(ex.start), when = (x) => K.day(x, zone, loc) + ", " + K.time(x, zone, loc);
    pop('<div class="sh"><header><h2 id="sheet-t" tabindex="-1">You already have ' + K.esc(ex.title || "a meeting") + " on " + K.esc(when(at)) +
      '</h2><button type="button" class="x" data-x aria-label="Close">×</button></header><p class="two">' +
      '<button type="button" class="btn" data-mv>Move it to ' + K.esc(when(s)) + '</button><button type="button" class="btn" data-also>Book both</button></p></div>');
    sheet.ask = { s, det, oneTap, ex };
    focusHead();
  }
  function moveExisting(a) {
    const o = (cur = { s: a.s, det: a.det, state: "sending", moved: true,
      b: { start: iso(a.s), end: iso(a.s + dur), place: placeOf(a.det.place), guestEmail: a.det.email } });
    shown(o);
    focusHead();
    api("/m/" + a.ex.manage + "/move", { start: iso(a.s), zone }).then((r) => {
      const b = r.j && r.j.booking, j = r.j || {};
      cur = null;
      if (r.s === 200 && b) {
        Object.assign(o.b, b);
        o.state = "done";
        shown(o);
        return say("Moved, " + K.day(a.s, zone, loc) + " " + K.time(a.s, zone, loc));
      }
      mark(null);
      if (r.s === 409 && j.taken) return gone(a.s), taken(o, j.nearest || []);
      notice(oops(r));
    });
  }
  H.push((t, d) => {
    const a = sheet.ask;
    if (!a || !("mv" in d || "also" in d)) return;
    sheet.ask = null;
    if ("mv" in d) return moveExisting(a), 1;
    return reserve(a.s, a.det, a.oneTap, false, true), 1;
  });
  H.push((t, d) => {
    if (!("note" in d)) return;
    showNote();
    return $("#nl textarea").focus(), 1;
  });
  doc.addEventListener("change", (e) => { if (e.target.name === "place") phone(); });
  doc.addEventListener("submit", (e) => {
    e.preventDefault();
    const v = typed(e.target), s = +sheet.dataset.s, err = {};
    if (!v.name) err.name = ERR.name;
    if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(v.email || "")) err.email = ERR.email;
    if (needsPhone(v.place) && !/\d{5}/.test((v.phone || "").replace(/\D/g, ""))) err.phone = ERR.phone;
    if (Object.keys(err).length) return form(s, v, err);
    reserve(s, v, false);
  });
  let ts = null, tsId = null, tok = null, waiting = [], needs = false, where = null, dead = !D.ts;
  const flush = (t) => waiting.splice(0).forEach((f) => f(t));
  function token() {
    const done = (t) => { tok = null; try { if (where === "#ts") ts.reset(tsId); else tsInto("#ts"); } catch (e) { dead = true; } return t; };
    if (dead) return Promise.resolve("");
    if (tok) return Promise.resolve(done(tok));
    return new Promise((res) => { waiting.push(res); setTimeout(() => res(""), 5000); }).then(done);
  }
  function tsInto(s) {
    const el = $(s);
    if (!ts || tok || !el || (where === s && el.firstChild) || (s === "#ts2" && !needs)) return;
    if (tsId) ts.remove(tsId);
    where = s;
    tsId = ts.render(s, { sitekey: D.ts, appearance: "interaction-only", callback: (t) => { tok = t; needs = false; flush(t); },
      "expired-callback": () => { tok = null; }, "error-callback": () => { dead = true; flush(""); },
      "before-interactive-callback": () => { needs = true; if (where === "#ts") tsInto("#ts2"); } });
  }
  window.bkTs = () => { ts = window.turnstile; tsInto("#ts"); };
  if (D.ts) addEventListener("load", () => setTimeout(() => {
    const sc = doc.createElement("script");
    sc.src = "https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit&onload=bkTs";
    sc.async = true;
    sc.onerror = () => { dead = true; flush(""); };
    doc.head.appendChild(sc);
  }, 0));
  let at = Date.now();
  function busyBar() {
    const fc = $("#fc");
    if (fc) fc.innerHTML = showAll
      ? 'Showing all times · <button type="button" class="lk" id="all-t">Hide busy times</button>'
      : 'Hiding your busy times · <button type="button" class="lk" id="all-t">Show all times</button>';
  }
  function fresh(q) {
    const request = ++refreshID;
    lastQ = q;
    at = Date.now();
    const ferr = $("#ferr");
    if (ferr) { ferr.innerHTML = ""; ferr.hidden = true; }
    api(U.slots + q).then((r) => {
      if (request !== refreshID) return;
      const j = r.j;
      if (r.s !== 200 || !j || !j.slots) {
        const msg = oops(r);
        if (ferr) { ferr.innerHTML = K.esc(msg) + ' <button type="button" class="lk" id="retry-slots">Try again</button>'; ferr.hidden = false; }
        return say(msg);
      }
      const raw = j.taking === false ? [] : j.slots.map((x) => Date.parse(x.start));
      freeStarts = j.taking === false ? [] : K.free(raw, dur, (j.busy || []).map((x) => [Date.parse(x.start), Date.parse(x.end)]));
      allStarts = j.busy ? raw : null;
      if (!j.busy) showAll = false;
      starts = j.busy && showAll ? allStarts : freeStarts;
      draw();
      if (j.busy) busyBar();
      else if ($("#all-t")) $("#fc").replaceChildren();
      $("#none").textContent = j.taking === false ? K.firstName(host.name) + " isn't taking bookings right now" : "No times open";
    });
  }
  H.push((t) => {
    if (t.id === "all-t" && allStarts) {
      showAll = !showAll;
      starts = showAll ? allStarts : freeStarts;
      draw();
      busyBar();
      return say(showAll ? "Showing all times" : "Hiding your busy times"), 1;
    }
    if (t.id === "retry-slots") return fresh(lastQ), 1;
  });
  const fb = new URLSearchParams(location.search).get("fb");
  if (fb && U.slots) { history.replaceState(null, "", location.pathname); fresh("?fb=" + encodeURIComponent(fb)); }
  const back = () => { if (!doc.hidden && U.slots && Date.now() - at > 120000) fresh(""); };
  doc.addEventListener("visibilitychange", back);
  addEventListener("focus", back);
}

export function managePart() {
  function moveTo(s) {
    const was = D.cur, o = (cur = { s, back: was, state: "sending", moved: true, b: Object.assign({}, D.b, { start: iso(s), end: iso(s + dur) }) });
    D.cur = s;
    draw();
    shown(o);
    focusHead();
    o.req = api(U.move, { start: iso(s), zone }).then((r) => {
      const ok200 = r.s === 200 && r.j && r.j.booking;
      if (ok200) o.done = true;
      if (o.state === "undone") return;
      if (ok200) {
        D.b = o.b;
        held(o, r.j.booking);
        summary();
        return say("Moved to " + K.day(s, zone, loc) + " " + K.time(s, zone, loc));
      }
      D.cur = was;
      if (r.s === 409) starts = starts.filter((x) => x !== s);
      draw();
      if (r.s === 409) return taken(o, (r.j && r.j.nearest) || []);
      pop('<div class="sh"><p role="alert" id="sheet-t" tabindex="-1">' + oops(r) + '</p><button type="button" class="btn" data-x>OK</button></div>');
      focusHead();
    });
  }
  const tap = moveTo, retry = moveTo;
  function revert(o) {
    const kept = Object.assign({}, D.b, o.b);
    D.cur = o.back;
    D.b = Object.assign({}, D.b, { start: iso(o.back), end: iso(o.back + dur) });
    draw();
    summary();
    sheet.close();
    o.req.then(() => (o.done ? api(U.undo, { manage: String(D.b.manageUrl || "").split("/").pop() }) : { s: 204 })).then((r) => {
      if (ok(r)) return;
      const j = r.j || {};
      D.cur = o.s;
      D.b = Object.assign(kept, j.booking || {});
      draw();
      summary();
      notice(j.kept ? "Your old time went. You keep " + K.day(o.s, zone, loc) + ", " + K.time(o.s, zone, loc) : r.s === 409 ? "Too late to undo" : oops(r));
    });
  }
  function summary() {
    $("#mine").innerHTML = K.card({ booking: D.b, zone, loc, host, type: ty, head: "Your time", headId: "mine-t", mail: D.mail });
  }
  H.push((t) => {
    if (t.id === "cx") { $("#cxf").hidden = false; t.hidden = true; return $("#cxf textarea").focus(), 1; }
    if (t.id !== "cxgo") return;
    const err = $("#cxerr");
    if (err) { err.textContent = ""; err.hidden = true; }
    t.disabled = true;
    api(U.cancel, { reason: $("#cxf textarea").value.trim() || undefined }).then((r) => {
      if (!ok(r)) {
        const msg = oops(r);
        t.disabled = false;
        if (err) { err.textContent = msg; err.hidden = false; }
        return say(msg);
      }
      $("main").innerHTML = D.bye;
      $("h1").focus();
      say("Cancelled");
    });
    return 1;
  });
  if (location.hash === "#cancel") $("#cx").focus();
}

export function confirmedPart() {
  const left = D.b && D.b.undoUntil ? Date.parse(D.b.undoUntil) - Date.now() : 0;
  setTimeout(() => { const u = $(".undo"); if (u) u.remove(); }, Math.max(0, left));
  H.push((t, d) => {
    if (!("undo" in d)) return;
    t.disabled = true;
    api(U.undo, { manage: String(D.b.manageUrl || "").split("/").pop() }).then((r) => {
      if (ok(r)) { $("main").innerHTML = D.bye; $("h1").focus(); return say("Undone"); }
      $(".undo").outerHTML = '<p class="inv" role="status">' + (r.s === 409 ? "Too late to undo" : oops(r)) + "</p>";
    });
    return 1;
  });
}

export function codePart() {
  const i = $("#cd"), bx = doc.querySelectorAll(".bx span"), rq = $("#rq"), ce = $("#ce"), err = $("#cerr"), send = $("#send");
  const title = $("#ct").textContent, intro = $("#csub").textContent;
  let em = D.email || "";
  const validEmail = (s) => s.length <= 254 && /^[^\s@<>()[\]\\,;:"]{1,64}@[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)+$/.test(s);
  const fail = (msg, badEmail) => {
    err.textContent = msg;
    if (ce) {
      if (badEmail) { ce.setAttribute("aria-invalid", "true"); ce.focus(); }
      else ce.removeAttribute("aria-invalid");
    }
    say(msg);
  };
  function put() {
    i.value = i.value.replace(/\D/g, "").slice(0, 6);
    bx.forEach((b, n) => { b.textContent = i.value[n] || ""; b.classList.toggle("on", n === Math.min(i.value.length, 5)); });
    if (i.value.length < 6) return;
    i.disabled = true;
    err.textContent = "";
    api(U.verify, { email: em, code: i.value }).then((r) => {
      i.disabled = false;
      if (ok(r)) return location.replace(K.samePath(U.ret || "") ? U.ret : "/");
      i.value = "";
      put();
      i.setAttribute("aria-invalid", "true");
      i.focus();
      err.textContent = r.s === 400 ? "Wrong code" : oops(r);
    });
  }
  i.addEventListener("input", () => { i.removeAttribute("aria-invalid"); err.textContent = ""; put(); });
  put();
  if (ce) ce.addEventListener("input", () => { ce.removeAttribute("aria-invalid"); err.textContent = ""; });
  let ts = null, tsId = null, tok = null;
  const waiting = [], got = (v) => { tok = v; waiting.splice(0).forEach((f) => f(v)); };
  window.bkTs = () => {
    ts = window.turnstile;
    try { tsId = ts.render("#ts", { sitekey: D.ts, appearance: "interaction-only", callback: got, "expired-callback": () => { tok = null; }, "error-callback": () => got("") }); } catch (e) { got(""); }
  };
  if (D.ts) addEventListener("load", () => setTimeout(() => {
    const sc = doc.createElement("script");
    sc.src = "https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit&onload=bkTs";
    sc.async = true;
    sc.onerror = () => got("");
    doc.head.appendChild(sc);
  }, 0));
  const token = () => (!D.ts ? Promise.resolve("") : tok != null ? Promise.resolve(tok) : new Promise((res) => { waiting.push(res); setTimeout(() => res(""), 5000); }))
    .then((v) => { tok = null; try { if (ts && tsId != null) ts.reset(tsId); } catch (e) { } return v; });
  const postCode = (target, forceTs) => {
    const skip = !forceTs && D.known && target === D.email;
    return (skip ? Promise.resolve("") : token()).then((tk) => api(U.code, { email: target, turnstile: tk || undefined })).then((r) =>
      (r.s === 400 && r.j && r.j.field === "turnstile" && skip ? postCode(target, true) : r));
  };
  const codeErr = (r) => (r.s === 400 && r.j && r.j.field === "email" ? "Enter a valid email."
    : r.s === 400 && r.j && r.j.field === "turnstile" ? "That check didn't pass. Try again." : oops(r));
  if (rq) rq.addEventListener("submit", (e) => {
    e.preventDefault();
    if (send.disabled) return;
    const target = (ce ? ce.value : em).trim().toLowerCase();
    if (!validEmail(target)) return fail("Enter a valid email.", true);
    if (ce) ce.removeAttribute("aria-invalid");
    err.textContent = "";
    send.disabled = true;
    if (ce) ce.disabled = true;
    postCode(target, false).then((r) => {
      send.disabled = false;
      if (ce) ce.disabled = false;
      if (!ok(r)) {
        return fail(codeErr(r), r.s === 400 && r.j && r.j.field === "email");
      }
      em = target;
      $("#ct").textContent = "Check your email";
      doc.title = "Check your email";
      $("#csub").textContent = "Code sent to " + em;
      rq.hidden = true;
      $("#cstep").hidden = false;
      err.textContent = "";
      i.focus();
      say("Code sent to " + em);
    });
  });
  H.push((t) => {
    if (t.id === "fgb") {
      t.disabled = true;
      err.textContent = "";
      api(U.forget || "/b/forget", {}).then((r) => {
        if (!ok(r)) { t.disabled = false; return fail(oops(r)); }
        $("main").innerHTML = '<h1 tabindex="-1">Forgotten</h1>';
        $("h1").focus();
        say("Forgotten");
      });
      return 1;
    }
    if (t.id === "change-email" && ce) {
      if (i.disabled || $("#resend").disabled) return 1;
      i.value = "";
      put();
      i.removeAttribute("aria-invalid");
      $("#cstep").hidden = true;
      rq.hidden = false;
      doc.title = $("#ct").textContent = title;
      $("#csub").textContent = intro;
      err.textContent = "";
      ce.focus();
      return 1;
    }
    if (t.id !== "resend") return;
    if (i.disabled || t.disabled) return 1;
    t.disabled = true;
    i.removeAttribute("aria-invalid");
    err.textContent = "";
    postCode(em, false).then((r) => {
      t.disabled = false;
      if (ok(r)) {
        i.value = "";
        put();
        i.focus();
        return say("Code sent to " + em);
      }
      fail(codeErr(r));
    });
    return 1;
  });
}

export function forgetPart() {
  H.push((t) => {
    if (t.id !== "fg") return;
    const err = $("#fgerr");
    if (err) { err.textContent = ""; err.hidden = true; }
    t.disabled = true;
    api(U.forget, {}).then((r) => {
      if (!ok(r)) {
        const msg = oops(r);
        t.disabled = false;
        if (err) { err.textContent = msg; err.hidden = false; }
        return say(msg);
      }
      $("main").innerHTML = '<h1 tabindex="-1">Forgotten</h1>';
      $("h1").focus();
      say("Forgotten");
    });
    return 1;
  });
}
