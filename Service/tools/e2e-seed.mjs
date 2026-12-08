import { sqlite } from "../src/adapters/sqlite.js";
import { base64url, sha256Hex } from "../src/crypto.js";
import { existsSync } from "node:fs";

const path = process.env.DATABASE_PATH;
if (!path) { console.error("DATABASE_PATH is required"); process.exit(1); }
if (existsSync(path)) { console.error(`${path} exists: the check wants a fresh database`); process.exit(1); }
const port = Number(process.env.PORT || 8787);

const random = (n) => crypto.getRandomValues(new Uint8Array(n));
const db = sqlite(path);
const now = Date.now();
const account = base64url(random(16));
const suffix = base64url(random(6)).replace(/_/g, "-");
const platforms = { phone: "iphone", ipad: "ipad", mac: "mac" };
const sessions = {}, devices = {};
const statements = [{ sql: "INSERT INTO accounts (id, created_at) VALUES (?, ?)", params: [account, now] }];
let n = 1;
for (const [who, platform] of Object.entries(platforms)) {
  const id = `e2e-${who}-${suffix}`;
  const session = base64url(random(32));
  devices[who] = id;
  sessions[who] = session;
  statements.push(
    { sql: "INSERT INTO sessions (token_hash, account_id, created_at, last_used_at) VALUES (?, ?, ?, ?)",
      params: [await sha256Hex(session), account, now, now] },
    { sql: "INSERT INTO devices (id, account_id, platform, push_token, push_env, bundle, updated_at) VALUES (?, ?, ?, ?, 'development', 'app.banana.e2e', ?)",
      params: [id, account, platform, String(n++).repeat(64), now] },
  );
}
await db.batch(statements);
db.close();
console.log(JSON.stringify({ host: `http://127.0.0.1:${port}`, account, sessions, devices }));
