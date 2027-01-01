import test from "node:test";
import assert from "node:assert/strict";
import { setup, device, pushToken, HOUR } from "./helpers.js";
import { fakeGmail } from "./fake-gmail.js";
import { buildMailAlertPayload, isAlertableNewMail } from "../src/mail-alerts.js";

const EMAIL = "noor@plan.example";

async function setupMailbox({ gmailDate } = {}) {
  const s = setup();
  s.deps.sleep = async (ms) => s.advance(ms);
  const gmail = fakeGmail({ email: EMAIL });
  if (gmailDate !== undefined) {
  }
  Object.assign(s.google, { mailRead: gmail.mailRead, mailMessage: gmail.mailMessage, mailMutation: gmail.mailMutation });
  s.google.person("noor", "sub-noor", EMAIL);

  const alertPhone = (await s.signIn("noor", device("device-alert-phone", {
    push: pushToken(1),
    bundle: "app.banana.Banana.beta",
    capabilities: ["mail", "mailAlerts"],
  }))).json;
  const silentMac = (await s.signIn("noor", device("device-silent-mac", {
    platform: "mac",
    push: pushToken(2),
    bundle: "app.banana.Banana.beta",
    capabilities: ["mail"],
  }))).json;
  const stablePad = (await s.signIn("noor", device("device-stable-pad", {
    platform: "ipad",
    push: pushToken(3),
    capabilities: [],
  }))).json;

  await s.db.run("INSERT INTO feature_access VALUES (?,?,1,NULL,?)", alertPhone.account.id, "email", s.now());
  s.google.person("mail-noor", "sub-noor", EMAIL, "mail-noor", { scopes: "https://www.googleapis.com/auth/gmail.modify" });
  assert.equal((await s.signIn("mail-noor", device("device-alert-phone", {
    push: pushToken(1),
    bundle: "app.banana.Banana.beta",
    capabilities: ["mail", "mailAlerts"],
  }), alertPhone.session)).status, 200);

  const feed = () => s.call("POST", "/v1/mail/feed", { session: alertPhone.session, body: { email: EMAIL, limit: 100 } });
  const settled = async () => {
    const st = await s.mailboxes.get("sub-noor").status();
    return st?.complete && st.counts.verify === 0 && st.counts.fetch === 0;
  };
  async function drain(done = settled, rounds = 200) {
    for (let i = 0; i < rounds; i++) {
      await s.mailboxes.due();
      if (await done()) return;
      const wakes = Object.values(s.mailboxes.wakes()).filter((w) => w !== null);
      if (!wakes.length) return;
      const next = Math.min(...wakes);
      if (next > s.now()) s.advance(next - s.now());
    }
    if (!(await done())) assert.fail("mailbox did not settle");
  }
  function addFresh(id, { labels = ["INBOX", "UNREAD"], thread = `t-${id}`, from = "Sam Lee <sam@example.com>", subject = `Hello ${id}` } = {}) {
    gmail.add(id, labels, thread);
    const m = gmail.messages.get(id);
    m.internalDate = s.now();
    m.from = from;
    m.subject = subject;
    return m;
  }

  return { s, gmail, alertPhone, silentMac, stablePad, feed, drain, addFresh };
}

test("isAlertableNewMail enforces INBOX+UNREAD, own-sender, label, freshness, and mute rules", () => {
  const now = 1_760_500_000_000;
  const base = {
    id: "m1",
    threadId: "t1",
    labelIds: ["INBOX", "UNREAD"],
    internalDate: String(now - 60_000),
    payload: { headers: [{ name: "From", value: "Sam Lee <sam@example.com>" }] },
  };
  assert.equal(isAlertableNewMail(base, { ownEmail: EMAIL, now, isNewMail: true, background: false }), true);
  assert.equal(isAlertableNewMail(base, { ownEmail: EMAIL, now, isNewMail: false, background: false }), false);
  assert.equal(isAlertableNewMail(base, { ownEmail: EMAIL, now, isNewMail: true, background: true }), false);
  assert.equal(isAlertableNewMail(base, { ownEmail: EMAIL, now, isNewMail: true, background: false, mutedThread: true }), false);

  for (const labelIds of [
    ["INBOX"],
    ["UNREAD"],
    ["INBOX", "UNREAD", "SENT"],
    ["INBOX", "UNREAD", "DRAFT"],
    ["INBOX", "UNREAD", "SPAM"],
    ["INBOX", "UNREAD", "TRASH"],
  ]) {
    assert.equal(isAlertableNewMail({ ...base, labelIds }, { ownEmail: EMAIL, now, isNewMail: true, background: false }), false);
  }

  assert.equal(isAlertableNewMail({
    ...base,
    payload: { headers: [{ name: "From", value: "Noor <NOOR@plan.example>" }] },
  }, { ownEmail: EMAIL, now, isNewMail: true, background: false }), false);

  assert.equal(isAlertableNewMail({
    ...base,
    internalDate: String(now - 25 * HOUR),
  }, { ownEmail: EMAIL, now, isNewMail: true, background: false }), false);

  assert.equal(isAlertableNewMail({
    ...base,
    internalDate: String(now - 48 * HOUR),
    payload: {
      headers: [
        { name: "From", value: "Sam Lee <sam@example.com>" },
        { name: "Received", value: `by mx.plan.example; ${new Date(now - 60_000).toUTCString()}` },
      ],
    },
  }, { ownEmail: EMAIL, now, isNewMail: true, background: false }), true);
});

test("buildMailAlertPayload sanitizes text, decodes snippet entities, and caps bounds", () => {
  const payload = buildMailAlertPayload({
    accountEmail: EMAIL,
    threadId: "t-42",
    messageId: "m-42",
    senderName: "Noor\nHaddad\t",
    senderAddress: "noor@plan.example",
    subject: "Schedule & Lunch",
    snippet: "It&#39;s at 12:30 &amp; ready!",
  });
  assert.equal(payload.aps.category, "MAIL_INCOMING");
  assert.equal(payload.aps["thread-id"], `mail:${EMAIL}:t-42`);
  assert.equal(payload.aps["mutable-content"], 1);
  assert.equal(payload.aps["content-available"], 1);
  assert.equal(payload.aps.alert.title, "Noor Haddad");
  assert.equal(payload.aps.alert.subtitle, "Schedule & Lunch");
  assert.equal(payload.aps.alert.body, "It's at 12:30 & ready!");
  assert.deepEqual(payload.b, { k: "mail-alert", a: EMAIL, t: "t-42", m: "m-42" });

  const fallback = buildMailAlertPayload({
    accountEmail: EMAIL,
    threadId: "t-1",
    messageId: "m-1",
    senderName: "",
    senderAddress: "sender@example.com",
    subject: "",
    snippet: "",
  });
  assert.equal(fallback.aps.alert.title, "sender@example.com");
  assert.equal(fallback.aps.alert.body, "New message");
  assert.equal(fallback.aps.alert.subtitle, undefined);
});

test("new email sends alert only to mailAlerts devices, stores zero plaintext, and clears on read", async () => {
  const t = await setupMailbox();
  assert.equal((await t.feed()).status, 200);
  await t.drain();

  const beforePush = t.s.apns.sends.length;
  t.addFresh("m-secret", {
    from: "Alex River <alex@example.com>",
    subject: "Confidential Quarter Three Targets",
  });
  t.s.advance(12_000);
  await t.s.call("POST", "/v1/mail/feed", { session: t.alertPhone.session, body: { email: EMAIL, fresh: true } });
  await t.drain();

  const sent = t.s.apns.sends.slice(beforePush);
  const alerts = sent.filter((p) => p.payload.b?.k === "mail-alert");
  assert.equal(alerts.length, 1);
  assert.equal(alerts[0].token, pushToken(1));
  assert.equal(alerts[0].pushType, "alert");
  assert.equal(alerts[0].payload.aps["content-available"], 1);
  assert.equal(alerts[0].payload.aps.alert.title, "Alex River");
  assert.equal(alerts[0].payload.aps.alert.subtitle, "Confidential Quarter Three Targets");

  const silent = sent.filter((p) => p.payload.b?.k === "mail");
  assert.deepEqual(
    silent.map((p) => p.token).sort(),
    [pushToken(2)],
    "alerted devices already received content-available on mail-alert; silent mail push goes only to non-alerted devices",
  );

  const metaRows = t.s.mailboxes.get("sub-noor") ? JSON.stringify(
    await t.s.db.all("SELECT * FROM mail_mailboxes"),
  ) : "";
  const mailboxInstance = t.s.mailboxes.get("sub-noor");
  assert.ok(mailboxInstance);
  assert.equal(metaRows.includes("Confidential Quarter Three Targets"), false);
  const statusJSON = JSON.stringify(await mailboxInstance.status());
  assert.equal(statusJSON.includes("Alex River"), false);
  assert.equal(statusJSON.includes("Confidential Quarter Three Targets"), false);

  const beforeClear = t.s.apns.sends.length;
  t.gmail.modify("m-secret", [], ["UNREAD"]);
  t.s.advance(12_000);
  await t.s.call("POST", "/v1/mail/feed", { session: t.alertPhone.session, body: { email: EMAIL, fresh: true } });
  await t.drain();

  const clears = t.s.apns.sends.slice(beforeClear).filter((p) => p.payload.b?.k === "mail-clear");
  assert.equal(clears.length, 1);
  assert.equal(clears[0].token, pushToken(1));
  assert.deepEqual(clears[0].payload.b, { k: "mail-clear", a: EMAIL, t: "t-m-secret", m: "m-secret" });
});

test("blocked sender and muted thread suppress alert push; burst >3 coalesces", async () => {
  const t = await setupMailbox();
  const mutedID = t.gmail.label("Banana/Muted");
  t.addFresh("m-old-muted", { labels: ["INBOX", mutedID], thread: "t-muted" });
  assert.equal((await t.feed()).status, 200);
  await t.drain();

  const { sha256Hex } = await import("../src/crypto.js");
  const blockedKey = await sha256Hex("bad@example.com");
  await t.s.call("POST", "/v1/mail/sender-policy", {
    session: t.alertPhone.session,
    body: {
      email: EMAIL,
      sender: "bad@example.com",
      key: blockedKey,
      blocked: true,
      revision: 0,
      operation: "11111111-1111-4111-8111-111111111111",
    },
  });

  const beforeSuppressed = t.s.apns.sends.length;
  t.addFresh("m-blocked", { from: "Spammerson <bad@example.com>", subject: "Buy now" });
  t.addFresh("m-muted-reply", { thread: "t-muted", from: "Bob <bob@example.com>", subject: "Muted follow-up" });
  t.s.advance(12_000);
  await t.s.call("POST", "/v1/mail/feed", { session: t.alertPhone.session, body: { email: EMAIL, fresh: true } });
  await t.drain();
  const suppressedAlerts = t.s.apns.sends.slice(beforeSuppressed).filter((p) => p.payload.b?.k === "mail-alert");
  assert.equal(suppressedAlerts.length, 0);

  const beforeBurst = t.s.apns.sends.length;
  for (let i = 1; i <= 5; i++) {
    t.addFresh(`m-burst-${i}`, { from: `Sender ${i} <s${i}@example.com>`, subject: `Topic ${i}` });
  }
  t.s.advance(12_000);
  await t.s.call("POST", "/v1/mail/feed", { session: t.alertPhone.session, body: { email: EMAIL, fresh: true } });
  await t.drain();

  const burstAlerts = t.s.apns.sends.slice(beforeBurst).filter((p) => p.payload.b?.k === "mail-alert");
  assert.equal(burstAlerts.length, 5);
  assert.equal(burstAlerts[0].payload.aps["content-available"], 1);
  assert.equal(burstAlerts[0].payload.aps.alert.title, "Sender 1");
  assert.equal(burstAlerts[2].payload.aps.alert.title, "Sender 3");
  assert.equal(burstAlerts[2].payload.aps.category, "MAIL_INCOMING");
  assert.equal(burstAlerts[3].payload.aps.category, "MAIL_SUMMARY");
  assert.deepEqual(burstAlerts[3].payload.b, { k: "mail-alert", a: EMAIL });
  assert.equal(burstAlerts[3].payload.aps["content-available"], 1);
  assert.equal(burstAlerts[3].payload.aps.alert.title, "New mail");
  assert.equal(burstAlerts[3].payload.aps.alert.body, "4 new messages");
  assert.equal(burstAlerts[4].payload.aps.alert.body, "5 new messages");
  assert.equal(burstAlerts[4].collapseId, `mail-alert-burst:${EMAIL}`);
});

test("POST /v1/mail/alerts/clear notifies other mailAlerts devices", async () => {
  const t = await setupMailbox();
  const secondAlertDevice = (await t.s.signIn("mail-noor", device("device-alert-mac", {
    platform: "mac",
    push: pushToken(4),
    bundle: "app.banana.Banana.beta",
    capabilities: ["mail", "mailAlerts"],
  }), t.alertPhone.session)).json;
  assert.ok(secondAlertDevice);

  const before = t.s.apns.sends.length;
  const answer = await t.s.call("POST", "/v1/mail/alerts/clear", {
    session: t.alertPhone.session,
    body: { account: EMAIL, thread: "t-9", message: "m-9", device: "device-alert-phone" },
  });
  assert.equal(answer.status, 200);
  const clears = t.s.apns.sends.slice(before);
  assert.deepEqual(clears.map((p) => p.token), [pushToken(4)]);
  assert.deepEqual(clears[0].payload.b, { k: "mail-clear", a: EMAIL, t: "t-9", m: "m-9" });
});
