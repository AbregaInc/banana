import { DEVICE_FEATURES, deviceHas } from "./device-features.js";

export async function pushTo(deps, account, { payload, collapseId, except = null, exceptIds = null, label = "push", pushType, priority, feature = null }) {
  const { db, now } = deps;
  if (feature !== null && !DEVICE_FEATURES.includes(feature)) throw new Error(`push about an unknown feature: ${feature}`);
  const rows = await db.all(
    "SELECT id, platform, push_token, push_env, bundle, capabilities FROM devices WHERE account_id = ? AND push_token IS NOT NULL AND id <> ?", account, except ?? "");
  const skip = exceptIds ? new Set(exceptIds) : null;
  const devices = rows.filter((d) => (feature === null || deviceHas(d, feature)) && (!skip || !skip.has(d.id)));
  const delivered = [];
  const outcomes = await Promise.all(devices.map(async (d) => {
    let status;
    try {
      const answer = await deps.apns.send({ token: d.push_token, env: d.push_env, topic: d.bundle, payload, collapseId,
        ...(pushType ? { pushType } : {}), ...(priority ? { priority } : {}) });
      status = `${answer.status}${answer.reason ? ` ${answer.reason}` : ""}`;
      if (answer.status >= 200 && answer.status < 300) delivered.push(d.id);
      const gone = answer.status === 410
        || (answer.status === 400 && (answer.reason === "BadDeviceToken" || answer.reason === "DeviceTokenNotForTopic"));
      if (gone) await db.run("UPDATE devices SET push_token = NULL WHERE id = ? AND push_token = ?", d.id, d.push_token);
    } catch (error) {
      status = `failed ${error.name}`;
    }
    await db.run("UPDATE devices SET pushed_at = ?, push_status = ? WHERE id = ?", now(), status, d.id);
    return `${d.platform ?? ""}${d.push_env === "development" ? "(dev)" : ""} ${status}`.trim();
  }));
  const skipped = rows.length - devices.length;
  console.log(`${label}: ${devices.length} device(s): ${outcomes.join(", ") || "none"}${skipped ? `; ${skipped} without ${feature}` : ""}`);
  return delivered;
}

