
export function configFrom(env, workload = "node") {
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
    productionFeatures: env.DISTRIBUTION_CHANNEL === "production",
    sourceRevision: env.SOURCE_REVISION ?? "",
    sourceArchiveUrl: env.SOURCE_ARCHIVE_URL ?? "",
    publicUrl: String(env.PUBLIC_URL ?? "").replace(/\/+$/, ""),
    webUrl: String(env.WEB_URL ?? "").replace(/\/+$/, ""),
    tokenKey: readBinding("TOKEN_KEY"),
    googleClientId: env.GOOGLE_CLIENT_ID ?? "",
    googleClientSecret: readBinding("GOOGLE_CLIENT_SECRET"),
    googleRedirectUri: env.GOOGLE_REDIRECT_URI ?? "",
    googleAppClientIds: [...new Set([env.GOOGLE_APP_CLIENT_IDS, env.GOOGLE_DEV_APP_CLIENT_ID]
      .filter(Boolean).flatMap(value => String(value).split(",")).map(value => value.trim()).filter(Boolean))],
    apnsKey: readBinding("APNS_KEY"),
    apnsKeyId: env.APNS_KEY_ID ?? "",
    apnsTeamId: env.APNS_TEAM_ID ?? "",
    apnsTopics: String(env.APNS_TOPICS ?? "").split(",").map((v) => v.trim()).filter(Boolean),
    mailPushTopic: env.MAIL_PUSH_TOPIC ?? "",
    mailPushAudience: env.MAIL_PUSH_AUDIENCE ?? "",
    mailPushServiceAccount: String(env.MAIL_PUSH_SERVICE_ACCOUNT ?? "").toLowerCase(),
    mailFillDays: Number.isFinite(Number(env.MAIL_FILL_DAYS)) && Number(env.MAIL_FILL_DAYS) > 0 ? Number(env.MAIL_FILL_DAYS) : undefined,
    eventAlerts: env.EVENT_ALERTS === "on",
    analyticsKey: readBinding("ANALYTICS_KEY"),
    bookUrl: String(env.BOOK_URL ?? "").replace(/\/+$/, ""),
    serveAs: env.SERVE_AS ?? "",
    turnstileSiteKey: env.TURNSTILE_SITE_KEY ?? "",
    turnstileSecret: readBinding("TURNSTILE_SECRET"),
    turnstileRequired: env.TURNSTILE_SKIP !== "1",
    trustForwardedFor: env.TRUST_FORWARDED_FOR === "1",
    welcomeFounderName: env.WELCOME_FOUNDER_NAME?.trim() || null,
    welcomeReplyTo: env.WELCOME_REPLY_TO?.trim() || null,
    emailFrom: env.EMAIL_FROM ?? "Banana <book@ce.bananatheapp.com>",
  };
}
