// Settings and secrets, from environment variables on every host (Worker vars/secrets, process.env).

/** @param {Record<string, string|undefined>} env */
export function configFrom(env, workload = "node") {
  // Only fixed, non-user fields enter this dedicated dataset. Cloudflare timestamps each point.
  const secretAccess = (credential, operation, outcome) => {
    env.SECRET_ACCESS?.writeDataPoint({ blobs: [workload, credential, operation, outcome] });
  };
  function readBinding(name) {
    const value = env[name] ?? "";
    if (value) secretAccess(name, "read_binding", "ok");
    return value;
  }
  return {
    secretAccess,
    /** Public archive for this exact deployed Git revision, never a moving branch. */
    sourceRevision: env.SOURCE_REVISION ?? "",
    sourceArchiveUrl: env.SOURCE_ARCHIVE_URL ?? "",
    /** Where Google sends change notices: `${publicUrl}/v1/google/notify`. Must be https. */
    publicUrl: String(env.PUBLIC_URL ?? "").replace(/\/+$/, ""),
    /** The browser app's own host; OAuth still returns through the API's registered callback. */
    webUrl: String(env.WEB_URL ?? "").replace(/\/+$/, ""),
    /** base64 of 32 bytes; encrypts Google refresh tokens. */
    tokenKey: readBinding("TOKEN_KEY"),
    /** The web OAuth client the app names as serverClientID. */
    googleClientId: env.GOOGLE_CLIENT_ID ?? "",
    googleClientSecret: readBinding("GOOGLE_CLIENT_SECRET"),
    /** Empty for codes from iOS Google Sign-In (to be confirmed at the first real sign-in). */
    googleRedirectUri: env.GOOGLE_REDIRECT_URI ?? "",
    /** The app's own OAuth clients (iOS, which the Mac shares), whose Google identity tokens sign
     * a device in without a sign-in sheet: full ids, comma-separated. Not secret. */
    googleAppClientIds: [...new Set([env.GOOGLE_APP_CLIENT_IDS, env.GOOGLE_DEV_APP_CLIENT_ID]
      .filter(Boolean).flatMap(value => String(value).split(",")).map(value => value.trim()).filter(Boolean))],
    /** The .p8 key's PEM text, its key id, and the team id. */
    apnsKey: readBinding("APNS_KEY"),
    apnsKeyId: env.APNS_KEY_ID ?? "",
    apnsTeamId: env.APNS_TEAM_ID ?? "",
    /** The bundle ids the APNs key may push to (comma-separated, not secret). Set: a device whose
     * self-reported bundle isn't one is refused, so it can't pick a topic the key doesn't sign for.
     * Unset (a build without push): any. */
    apnsTopics: String(env.APNS_TOPICS ?? "").split(",").map((v) => v.trim()).filter(Boolean),
    /** Gmail push (MAIL-CLOUD-SYNC §2a; Service/tools/gmail-push-setup.md): the Pub/Sub topic each
     * mailbox's users.watch names (projects/PROJECT/topics/TOPIC). Unset: no watch, polling only. */
    mailPushTopic: env.MAIL_PUSH_TOPIC ?? "",
    /** The push subscription's OIDC token: the audience it is minted for (unset: this service's own
     * `${PUBLIC_URL}/v1/mail/push`) and the service account it is signed as. Both must match. */
    mailPushAudience: env.MAIL_PUSH_AUDIENCE ?? "",
    mailPushServiceAccount: String(env.MAIL_PUSH_SERVICE_ACCOUNT ?? "").toLowerCase(),
    /** Optional cap, in days, on the mail the cloud mailbox fills with content. Unset: all mail. */
    mailFillDays: Number.isFinite(Number(env.MAIL_FILL_DAYS)) && Number(env.MAIL_FILL_DAYS) > 0 ? Number(env.MAIL_FILL_DAYS) : undefined,
    /** Event alerts from the service (docs/design/EVENT-ALERTS.md): "on" reads calendars and rings.
     * Off, the service reads no event and sends no alert; the devices' own alerts carry on. */
    eventAlerts: env.EVENT_ALERTS === "on",
    /** Keys the space ids in the change stream (DATA-PLATFORM.md §9). Unset: derived from TOKEN_KEY. */
    analyticsKey: readBinding("ANALYTICS_KEY"),
    /** The booking pages' address (docs/design/BOOKING.md §8): https://book.bananatheapp.com, or the
     * beta's. Unset: no booking routes. Its host is the only one the pages answer on (app.js). */
    bookUrl: String(env.BOOK_URL ?? "").replace(/\/+$/, ""),
    /** "book": every request is a booking one (a local run on one port). */
    serveAs: env.SERVE_AS ?? "",
    /** Turnstile's site key (public, on the page) and secret. No secret: unknown browsers are refused,
     * unless TURNSTILE_SKIP=1 says this is a local run (dev, tests). */
    turnstileSiteKey: env.TURNSTILE_SITE_KEY ?? "",
    turnstileSecret: readBinding("TURNSTILE_SECRET"),
    turnstileRequired: env.TURNSTILE_SKIP !== "1",
    /** Node behind a proxy that sets x-forwarded-for: TRUST_FORWARDED_FOR=1. Workers use Cloudflare's header. */
    trustForwardedFor: env.TRUST_FORWARDED_FOR === "1",
    /** Sender on the Cloudflare Email Sending domain (shared by booking and guest invitations). */
    welcomeFounderName: env.WELCOME_FOUNDER_NAME?.trim() || null,
    welcomeReplyTo: env.WELCOME_REPLY_TO?.trim() || null,
    emailFrom: env.EMAIL_FROM ?? "Banana <book@ce.bananatheapp.com>",
  };
}
