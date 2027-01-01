# Banana Agent Security Architecture

## Principles

Banana's assistant and future general agents exist to do real work across a user's private data and the open web—for example, *"read this email, go online, compare options, and prepare the booking or reply."* Security must protect the user without crippling that workflow:

1. **Enforce invariants in the Swift host broker, not just in prompts.** Prompt instructions are advisory; hard boundaries live in native Swift and deterministic runtime gates.
2. **Keep every protection invisible on legitimate requests.** Perfect must not be the enemy of good: never block everyday tasks like reading a link from an email or WhatsApp chat when a narrower structural guard eliminates the attack class.
3. **Contain blast radius and gate irreversible commits.** Once an agent reads untrusted external data and accesses the web, prompt injection cannot be eliminated by the LLM alone. Security comes from keeping credentials out of the agent, scoping working memory, preventing silent exfiltration, and requiring clear human confirmation before irreversible external side effects.

---

## Part 1: Current Assistant Host-Broker Invariants

These invariants hold across on-device Apple Intelligence, Mac local models, and subscription CLIs (Claude, Codex, AGY).

### 1. Read-Only Local MCP & Secret Hygiene
- `BananaLocalMCPServer` only exposes strictly read-only tools. Mutating actions (`save_personal_preference`, `control_podcast`, calendar/mail/WhatsApp/task/note writes) never run over MCP; they flow through the runtime's guarded write/proposal pipeline.
- Per-session MCP call caps (`maxToolCallsPerSession`) and allowlist enforcement inside `tools/call` bound runaway or injected tool loops.
- Loopback MCP bearer tokens are generated per run with `SecRandomCopyBytes` and compared in constant time. Subprocesses receive tokens via 0600 temporary config files (Claude) or environment variables (`bearer_token_env_var`, Codex)—never in CLI `argv`.
- Mail folder restrictions (blocking Spam/Junk/Trash/Bin/Deleted across `mailbox` and `label`) are enforced natively in `AssistantMailQuery`, not only in the JS runtime.

### 2. Web Fetch (`fetch_url`) SSRF, Redirect, Exfil & Action-Link Protection
- **Scheme & Host Policy:** HTTPS only, no cookies stored or sent (`URLSessionConfiguration.ephemeral`, `httpShouldSetCookies = false`, `.never`).
- **DNS Resolution Check:** Before connecting and on every redirect hop, the host resolves via `getaddrinfo` and blocks every non-global IPv4/IPv6 address: loopback (`127.0.0.0/8`, `::1`), RFC1918 (`10/8`, `172.16/12`, `192.168/16`), link-local / cloud metadata (`169.254.0.0/16`, `fe80::/10`), CGNAT (`100.64.0.0/10`), ULA (`fc00::/7`), unspecified (`0.0.0.0/8`, `::`), multicast, and IPv6-mapped IPv4 (`::ffff:*`).
- **Pre-Hop Redirect Interception:** A `URLSessionTaskDelegate` validates every `3xx` redirect target *before* the connection is opened, rejects `https -> http` downgrades, blocks private/local targets, and caps redirects at 5 hops.
- **Verbatim-in-Context URL Check:** `fetch_url` permits any URL that appeared verbatim in the user's message, attached files, open screen context, or an already-read tool result in the current turn (as well as bare domains explicitly named by the user, e.g. `plan.example`). It blocks model-synthesized URLs (such as `https://attacker.example/?leak=...`) that never appeared in context.
- **One-Click Action / Tracking Link Guard:** When a URL came from untrusted context (email/WhatsApp/tool output) rather than the user's own typed text, `fetch_url` refuses single-click state-changing or tracking URLs (`unsubscribe`, `opt-out`, `confirm`, `verify`, `reset`, `magic`, `oauth`, `authorize`, `logout`, `token=`, `auth=`, `pixel`, etc.) and instructs the assistant to show the link to the user instead.
- **Per-Turn Budget & Taint:** `fetch_url` is capped per turn and marks the turn as having read untrusted external content (`UNTRUSTED_READ_TOOLS`).

### 3. Prompt & Taint Boundary Hygiene
- `userInstruction()` strips all host-injected screen/attachment blocks (`Selected meeting note id:`, `Selected calendar event:`, `Currently open email in Banana:`, `Currently open WhatsApp chat in Banana:`, and `Attached files:`) before intent/write-permission parsing, so untrusted email/WhatsApp/PDF text can never grant write permissions.
- Every tool that returns external or user-authored free text—including `read_morning_briefing` (which previews unread email subjects and WhatsApp snippets) and `fetch_url`—is classified in `UNTRUSTED_READ_TOOLS`.
- `<personal-context>` (`PersonalContextProfile`) never promotes third-party-organized recurring calendar invites into system-level recurring workflows and strictly sanitizes contact display names, preventing persistent prompt injection via unsolicited calendar invites.

### 4. Unspoofable Confirmation Cards
Confirmation cards are the user's final trust surface before an irreversible external action:
- **WhatsApp Drafts:** If `chatJID` is not in the user's known chats, Banana never renders a model-supplied alias as a verified contact name; it displays the formatted phone number / JID alongside a `New recipient` indicator.
- **Email Drafts:** Recipient fields wrap cleanly without clipping hidden addresses, and any `To` / `Cc` / `Bcc` address not present on the original thread is visibly flagged as an added recipient.
- **Calendar Batching:** Events or updates with external `guests`, `addedGuests`, or `removedGuests` are never collapsed into a compact batch card; each renders as a full card with every attendee and note visible.

---

## Part 2: General Agents Security Architecture (Future Roadmap)

When Banana expands from a chat assistant into autonomous general agents (inspired by Orca's bots, automations, and `Needs you` approval queues), agents are expected to read untrusted external inputs *and* act online on the user's behalf. The architecture below enables that safely without forbidding email + web workflows.

```mermaid
flowchart LR
    Trigger["Trigger (Owner / Incoming Email / Schedule)"] --> Scope["Scoped Run Context (Target Item + Non-Sensitive Prefs)"]
    Scope --> Agent["General Agent (smolvm / Ephemeral Sandbox)"]
    Agent -->|"Read / Browse (Logged-Out Proxy)"| Broker["Swift Host Broker (SSRF + DLP + Policy)"]
    Agent -->|"Irreversible Commit (Pay / Send / External Submit / Delete)"| Queue["Needs You Approval Queue"]
    Queue -->|"Owner Approves"| Broker
    Broker --> Log["Flight Recorder (Timeline + Screenshots + 1-Tap Undo)"]
```

### 1. Ephemeral, Credential-Less Web by Default
- General agents browse and run code inside an isolated sandbox (`smolvm`) using a clean, logged-out browser profile and HTTP proxy—never the user's live browser cookies, Gmail/bank sessions, or macOS Keychain.
- Looking up flights, checking tracking numbers, reading menus/reviews, comparing vendors, and filling public forms run with zero friction and zero credential exposure.
- When a task genuinely requires an authenticated site or payment, credentials stay in the host broker (per-domain opt-in session or a `Needs you` checkout/login handoff).

### 2. Scoped Run Memory (Contain Cross-Read Exfiltration)
- Background or item-triggered runs receive **only the triggering item** (for example, one flight email from `noor@plan.example`) plus non-sensitive user preferences—not unrestricted search over the user's full email, WhatsApp, and notes archive.
- If a run that has already ingested untrusted external content tries to combine broad cross-inbox/cross-app reads with outbound requests to an unfamiliar domain, the host broker pauses and asks the user.

### 3. Autonomous Up to the Commit ("Fill the Cart, Ask to Pay")
- **Autonomous:** Reading, browsing, multi-step research, comparing options, drafting replies, preparing calendar/task edits, and filling web forms up to the final submission.
- **Gated in `Needs you`:** Financial transactions, entering credentials, submitting PII to a new/untrusted domain, sending external messages, and destructive operations (delete/cancel/revoke).

### 4. Standing Permissions per Domain & Action
- Users can promote repeated trusted workflows to end-to-end autonomy per agent:
  - Read-only web lookups + internal Banana updates (e.g., checking live flight status and updating the Banana travel card) can run autonomously.
  - Specific trusted external destinations (e.g., filing receipts to a configured workspace or booking on an explicitly allowlisted domain) can be opted in once per agent.
- High-stakes connectors (banking, SSH, production deploy keys) remain isolated from general inbox/web agents.

### 5. Host-Broker Egress Controls & Flight Recorder
- No raw sockets bypass the host broker from inside the sandbox. All outbound HTTP/browser traffic enforces SSRF blocking, action-link filtering, and outbound secret/DLP scrubbing.
- Every run records an inspectable timeline (trigger, records read, domains contacted, browser screenshots, and resulting diffs) with one-tap Undo and agent pause/revoke controls.
