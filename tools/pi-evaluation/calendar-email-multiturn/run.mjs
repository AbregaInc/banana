import { execFileSync, spawn } from 'node:child_process';
import { createHash } from 'node:crypto';
import { mkdtempSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import readline from 'node:readline';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';
import { formatMarkdown, gradeRun } from './score.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const REPO = resolve(HERE, '../../..');
const MLX_SERVE = '/Applications/Banana Beta.app/Contents/Resources/MlxServe/mlx-serve';

const args = new Map();
for (let i = 2; i < process.argv.length; ) {
  const k = process.argv[i];
  const v = process.argv[i + 1];
  const validKeys = [
    '--backend', '--apple-runner', '--model-path', '--mlx-serve', '--port', '--mode', '--thinking', '--out', '--scenario',
    '--max-rounds', '--scenarios', '--kv-quant', '--pld', '--stream', '--temp', '--full-app',
    '--ctx-budget', '--archive', '--deferred-tools',
  ];
  if (!validKeys.includes(k) || !v) {
    throw Error(
      'Usage: node run.mjs [--backend mlx|apple] [--apple-runner BIN] [--model-path DIR] [--mlx-serve BIN] [--port PORT] --mode guardrailed|routed|norouter --thinking off|budget128|budget256 --out DIR [--scenario ID[,ID...]] [--max-rounds N] [--scenarios FILE] [--kv-quant off|8|4] [--pld on|off] [--stream on|off] [--temp FLOAT] [--full-app on|off] [--ctx-budget INT] [--archive on|off] [--deferred-tools on|off]',
    );
  }
  args.set(k, v);
  i += 2;
}

const backend = args.get('--backend') ?? (args.has('--apple-runner') ? 'apple' : 'mlx');
const appleRunnerBin = args.get('--apple-runner') ?? null;
const modelPath = args.get('--model-path');
const mlxServeBin = args.get('--mlx-serve') ?? MLX_SERVE;
const port = args.has('--port') ? Number(args.get('--port')) : 0;
const mode = args.get('--mode');
const thinking = args.get('--thinking') ?? 'off';
const outDir = args.get('--out');
const filterScenario = args.get('--scenario') ?? null;
const maxRounds = Number(args.get('--max-rounds') ?? 8);
const scenariosArg = args.get('--scenarios') ?? 'scenarios.json';
const scenariosPath = scenariosArg.startsWith('/') ? scenariosArg : join(HERE, scenariosArg);
const kvQuant = args.get('--kv-quant') ?? 'off';
const pld = args.get('--pld') ?? 'off';
const streamMode = args.get('--stream') ?? 'off';
const tempOverride = args.has('--temp') ? Number(args.get('--temp')) : null;
const fullApp = args.get('--full-app') ?? 'off';
const ctxBudget = args.has('--ctx-budget') ? Number(args.get('--ctx-budget')) : (backend === 'apple' ? 4096 : 32768);
const archiveMode = args.get('--archive') ?? 'on';
const deferredTools = args.get('--deferred-tools') ?? 'off';
if (!['mlx', 'apple'].includes(backend)) throw Error('--backend must be mlx or apple');
if (!['guardrailed', 'routed', 'norouter'].includes(mode)) throw Error('--mode must be guardrailed, routed, or norouter');
if (!['off', 'budget128', 'budget256'].includes(thinking)) throw Error('--thinking must be off, budget128, or budget256');
if (!['off', '8', '4'].includes(kvQuant)) throw Error('--kv-quant must be off, 8, or 4');
if (!['on', 'off'].includes(pld)) throw Error('--pld must be on or off');
if (!['on', 'off'].includes(streamMode)) throw Error('--stream must be on or off');
if (!['on', 'off'].includes(fullApp)) throw Error('--full-app must be on or off');
if (!['on', 'off'].includes(archiveMode)) throw Error('--archive must be on or off');
if (!['on', 'off'].includes(deferredTools)) throw Error('--deferred-tools must be on or off');
if (!Number.isInteger(ctxBudget) || ctxBudget < 1024) throw Error('--ctx-budget must be an integer >= 1024');
if (tempOverride !== null && !Number.isFinite(tempOverride)) throw Error('--temp must be numeric');
if (backend === 'mlx' && (!Number.isInteger(port) || port < 1024)) throw Error('--port must be an integer >= 1024');
if (backend === 'mlx' && !modelPath) throw Error('--model-path is required for --backend mlx');

const fixtures = JSON.parse(readFileSync(join(HERE, 'fixtures.json'), 'utf8'));
const filterSet = filterScenario
  ? new Set(filterScenario.split(',').map((s) => s.trim()).filter(Boolean))
  : null;
const scenarios = JSON.parse(readFileSync(scenariosPath, 'utf8'))
  .filter((s) => !filterSet || filterSet.has(s.id));

function compileDriver() {
  const temp = mkdtempSync(join(tmpdir(), 'banana-eval-driver-'));
  const bin = join(temp, 'calendar-driver');
  execFileSync('swiftc', [
    '-D', 'BANANA_AI',
    join(REPO, 'Banana/Pi/AssistantFailure.swift'),
    join(REPO, 'Banana/Pi/AssistantCalendarIdentity.swift'),
    join(REPO, 'Banana/Pi/AssistantCalendarQuery.swift'),
    join(REPO, 'Banana/Pi/AssistantCalendarRecurrence.swift'),
    join(REPO, 'Banana/Pi/AssistantContactQuery.swift'),
    join(REPO, 'Banana/Pi/AssistantFreeTime.swift'),
    join(REPO, 'Banana/Pi/AssistantMailQuery.swift'),
    join(REPO, 'Banana/Pi/AssistantHealthQuery.swift'),
    join(REPO, 'Banana/Pi/AssistantDailyQuery.swift'),
    join(HERE, 'calendar-driver.swift'),
    '-o', bin,
  ], { stdio: 'inherit' });
  return { temp, bin };
}

function runSwiftDriver(bin, payload) {
  try {
    const out = execFileSync(bin, [], { input: JSON.stringify(payload), encoding: 'utf8' }).trim();
    return { ok: true, value: JSON.parse(out) };
  } catch (err) {
    const stdout = (err.stdout ?? '').toString().trim();
    try {
      const parsed = JSON.parse(stdout);
      return { ok: false, error: parsed.error ?? 'Tool failed' };
    } catch {
      return { ok: false, error: err.message };
    }
  }
}

async function loadAgentRuntime() {
  const agentBundle = readFileSync(join(REPO, 'Banana/Pi/Resources/pi-agent.js'), 'utf8');
  const scope = vm.createContext({
    nativeAgentConfiguration: JSON.stringify({
      mailAvailable: true,
      mailEvidenceAvailable: true,
      ...(fullApp === 'on' ? { workoutsAvailable: true, podcastsAvailable: true, personalContextAvailable: true } : {}),
      ...(deferredTools === 'on' ? { deferredTools: true } : {}),
    }),
    nativeCurrentClock: () => JSON.stringify(fixtures.clock),
    crypto: globalThis.crypto,
    performance: globalThis.performance,
    DOMException: globalThis.DOMException,
    reportError: (...args) => console.error(...args),
    console, TextEncoder, TextDecoder, URL, URLSearchParams, AbortController, setTimeout, clearTimeout, queueMicrotask,
  });
  vm.runInContext('globalThis.self = globalThis; globalThis.structuredClone = (v) => v === undefined ? undefined : JSON.parse(JSON.stringify(v));', scope);
  const close = agentBundle.lastIndexOf('})();');
  if (close < 0) throw Error('Unexpected pi-agent.js format');
  vm.runInContext(
    agentBundle.slice(0, close) + `
      globalThis.evalRoute = routeGeneration;
      globalThis.evalGuardrailed = guardrailedGeneration;
      globalThis.evalRequestSpec = async () => {
        const sections = [];
        for (const { section } of registry.snapshot().sections()) {
          const text = await section.render({ read: { snapshot: async () => null }, conversationId: 1 }, BACKGROUND_CONTEXT);
          if (text) sections.push(section.tag === false ? text : '<' + section.key + '>\\n' + text + '\\n</' + section.key + '>');
        }
        const serializeTool = (tool) => ({
          name: tool.name,
          description: tool.description,
          parameters: tool.parameters,
        });
        const registered = registry.snapshot().tools().map(({ tool }) => tool);
        return {
          instructions: [currentInstructions(), ...sections].join('\\n'),
          tools: registered.filter((tool) => tool.deferred !== true).map(serializeTool),
          deferredTools: registered.filter((tool) => tool.deferred === true).map(serializeTool),
        };
      };
      globalThis.evalToolSearch = async (toolArgs, remainingNames) => {
        const registered = registry.snapshot().tools().map(({ tool }) => tool);
        const searchTool = registered.find((t) => t.name === TOOL_SEARCH_TOOL_NAME);
        if (!searchTool) return { isError: true, text: 'tool_search is unavailable', loaded: [] };
        const allowed = Array.isArray(remainingNames) ? new Set(remainingNames) : null;
        const deferred = registered.filter((t) => t.deferred === true && (!allowed || allowed.has(t.name)));
        const api = {
          conversationId: 1,
          agent: async () => ({ deferred }),
        };
        try {
          const res = await searchTool.execute(toolArgs, api, BACKGROUND_CONTEXT);
          const text = (res.output ?? []).filter((p) => p.type === 'text').map((p) => p.text).join('\\n');
          const loaded = Array.isArray(res.details?.loaded) ? res.details.loaded : [];
          return { isError: false, text, loaded };
        } catch (err) {
          return { isError: true, text: err?.message ? String(err.message) : 'tool_search failed', loaded: [] };
        }
      };
    ` + agentBundle.slice(close),
    scope,
  );
  const base = JSON.parse(JSON.stringify(await scope.evalRequestSpec()));
  return {
    base,
    toolSearch: scope.evalToolSearch,
    route: mode === 'guardrailed' ? scope.evalGuardrailed : mode === 'routed' ? scope.evalRoute : (req, generate, signal) => generate(req, signal),
    agentBundleSHA256: createHash('sha256').update(agentBundle).digest('hex'),
  };
}

function createMailBridge() {
  return {
    filterThreads(args = {}) {
      const box = args.mailbox ?? null;
      const needle = typeof args.query === 'string' ? args.query.trim().toLowerCase() : null;
      const senderNeedle = typeof args.sender === 'string' ? args.sender.trim().toLowerCase() : null;
      const labelNeedle = typeof args.label === 'string' ? args.label.trim().toLowerCase() : null;
      const includeRemote = args.includeRemote === true;
      let rows = fixtures.mailThreads.filter((t) => {
        if (t.mailboxes.includes('spam')) return false;
        if (t.remoteOnly === true && !includeRemote) return false;
        if (box && box !== 'all' && !t.mailboxes.includes(box)) return false;
        if (args.unread === true && !t.unread) return false;
        if (args.unread === false && t.unread) return false;
        if (args.hasAttachment === true && !t.hasAttachment) return false;
        if (labelNeedle && !t.labels.some((l) => l.toLowerCase() === labelNeedle)) return false;
        if (senderNeedle && !t.sender.toLowerCase().includes(senderNeedle) && !t.messages.some((m) => m.sender.toLowerCase().includes(senderNeedle))) return false;
        if (needle) {
          const hay = (t.subject + ' ' + t.sender + ' ' + t.snippet + ' ' + t.messages.map((m) => m.sender + ' ' + m.text).join(' ')).toLowerCase();
          const collapsedHay = hay.replace(/([a-z0-9])[()-]+([a-z0-9])/g, '$1$2');
          const rawQuery = String(args.query).trim();
          const clauses = rawQuery.split(/\s+OR\s+/).map((clause) => clause.toLowerCase().match(/[\p{L}\p{N}]+/gu) ?? []).filter((c) => c.length > 0);
          const matched = clauses.some((tokens) => tokens.every((tok) => hay.includes(tok) || collapsedHay.includes(tok)));
          if (!matched) return false;
        }
        return true;
      });
      rows = [...rows].sort((a, b) => Date.parse(b.lastDate) - Date.parse(a.lastDate));
      return rows;
    },

    execute(toolName, rawArgs, driverBin) {
      const args = rawArgs ?? {};
      const validation = runSwiftDriver(driverBin, {
        op: 'validate_mail',
        mailTool: toolName,
        now: fixtures.clock.instant,
        timeZone: fixtures.clock.timeZone,
        events: [],
        argumentsRaw: JSON.stringify(args),
      });
      if (!validation.ok) return { isError: true, text: validation.error };

      if (toolName === 'read_mail_inbox') {
        const box = args.mailbox ?? 'inbox';
        const limit = Math.min(25, Math.max(1, args.limit ?? 12));
        const rows = this.filterThreads({ mailbox: box, unread: args.unread });
        const offset = typeof args.cursor === 'string' && args.cursor.startsWith('k:') ? Number(args.cursor.split(':')[1]) : 0;
        const slice = rows.slice(offset, offset + limit);
        const hasMore = offset + slice.length < rows.length;
        const nextCursor = hasMore ? `k:${offset + slice.length}:0` : undefined;
        return {
          isError: false,
          text: JSON.stringify({
            mailbox: box,
            threads: slice.map((t) => ({
              subject: t.subject,
              snippet: t.snippet,
              date: t.lastDate,
              unread: t.unread,
              latestMessageIsMine: t.latestMessageIsMine,
              selectionKey: t.selectionKey,
              sender: t.sender,
              hasAttachment: t.hasAttachment,
              messageCount: t.messages.length,
            })),
            returnedCount: slice.length,
            hasMore,
            ...(nextCursor ? { nextCursor } : {}),
          }),
        };
      }

      if (toolName === 'search_mail') {
        const limit = Math.min(25, Math.max(1, args.limit ?? 10));
        let rows = this.filterThreads({ ...args, includeRemote: false });
        const shouldTryRemote =
          !args.cursor &&
          args.mailbox !== 'drafts' &&
          (args.includeRemote === true || (args.includeRemote !== false && rows.length === 0 && Boolean(args.query || args.sender)));
        let searchedRemote = false;
        let remoteImported = false;
        if (shouldTryRemote) {
          searchedRemote = true;
          const remoteRows = this.filterThreads({ ...args, includeRemote: true });
          remoteImported = remoteRows.some((t) => t.remoteOnly === true);
          rows = remoteRows;
        }
        const offset = typeof args.cursor === 'string' && args.cursor.startsWith('k:') ? Number(args.cursor.split(':')[1]) : 0;
        const slice = rows.slice(offset, offset + limit);
        const hasMore = offset + slice.length < rows.length;
        return {
          isError: false,
          text: JSON.stringify({
            action: {
              kind: 'search',
              section: 'mail',
              matchCount: slice.length,
              ...(searchedRemote ? { searchedRemote: true } : {}),
              ...(hasMore ? { hasMoreResults: true, nextCursor: `k:${offset + slice.length}:0` } : {}),
            },
            matchesPreview: slice.map((t) => ({
              subject: t.subject,
              sender: t.sender,
              date: t.lastDate,
              selectionKey: t.selectionKey,
            })),
            ...(searchedRemote ? { searchedRemote: true, source: remoteImported ? 'gmail_live' : 'local' } : {}),
            saved: false,
          }),
        };
      }

      if (toolName === 'read_mail_thread') {
        let matches = args.selectionKey
          ? fixtures.mailThreads.filter((t) => !t.mailboxes.includes('spam') && t.selectionKey === args.selectionKey)
          : this.filterThreads({ ...args, includeRemote: false });
        const shouldTryRemote =
          !args.selectionKey &&
          args.mailbox !== 'drafts' &&
          args.includeDrafts !== true &&
          (args.includeRemote === true || (args.includeRemote !== false && matches.length === 0 && Boolean(args.query || args.sender)));
        let searchedRemote = false;
        let remoteImported = false;
        if (shouldTryRemote) {
          searchedRemote = true;
          matches = this.filterThreads({ ...args, includeRemote: true });
          remoteImported = matches.some((t) => t.remoteOnly === true);
        }
        const titles = matches.map((m) => m.subject);
        const choices = matches.map((m) => ({ key: m.selectionKey, detail: `${m.sender} · ${m.lastDate.slice(0, 10)}` }));
        if (!matches.length) {
          return {
            isError: false,
            text: JSON.stringify({
              matches: [],
              choices: [],
              messages: [],
              moreMessages: false,
              hasMoreMessages: false,
              attachments: [],
              ...(searchedRemote ? { searchedRemote: true, source: 'local' } : {}),
            }),
          };
        }
        const maxThreads = Math.min(4, Math.max(1, args.maxThreads ?? 1));
        if (matches.length > 1 && maxThreads === 1) {
          return {
            isError: false,
            text: JSON.stringify({
              matches: titles,
              choices,
              messages: [],
              moreMessages: false,
              hasMoreMessages: false,
              attachments: [],
              ...(searchedRemote ? { searchedRemote: true, source: remoteImported ? 'gmail_live' : 'local' } : {}),
            }),
          };
        }
        const msgLimit = Math.min(10, Math.max(1, args.limit ?? 6));
        const msgOffset = typeof args.cursor === 'string' && args.cursor.startsWith('m:') ? Number(args.cursor.slice(2)) : 0;
        const includeDrafts = args.includeDrafts === true || args.mailbox === 'drafts';
        const targets = matches.slice(0, maxThreads);
        const details = targets.map((t) => {
          const visibleMsgs = t.messages.filter((m) => includeDrafts || !m.isDraft);
          const slice = visibleMsgs.slice(msgOffset, msgOffset + msgLimit);
          const hasMore = msgOffset + slice.length < visibleMsgs.length;
          return {
            subject: t.subject,
            selectionKey: t.selectionKey,
            messages: slice,
            moreMessages: hasMore,
            nextCursor: hasMore ? `m:${msgOffset + slice.length}` : undefined,
            attachments: t.attachments.map((a) => ({
              filename: a.filename,
              mimeType: a.mimeType,
              cached: a.cached,
              extractable: a.extractable,
              sizeBytes: a.sizeBytes,
            })),
          };
        });
        const p = details[0];
        return {
          isError: false,
          text: JSON.stringify({
            matches: titles,
            choices: targets.length === 1 ? [{ key: p.selectionKey, detail: '' }] : choices,
            messages: p.messages,
            moreMessages: p.moreMessages,
            hasMoreMessages: p.moreMessages,
            ...(p.nextCursor ? { nextCursor: p.nextCursor } : {}),
            attachments: p.attachments,
            ...(maxThreads > 1 ? { threads: details } : {}),
            ...(searchedRemote ? { searchedRemote: true, source: remoteImported ? 'gmail_live' : 'local' } : {}),
          }),
        };
      }

      if (toolName === 'read_mail_attachments') {
        let matches = args.selectionKey
          ? fixtures.mailThreads.filter((t) => !t.mailboxes.includes('spam') && t.selectionKey === args.selectionKey)
          : this.filterThreads({ query: args.query, sender: args.sender });
        if (!args.selectionKey && !args.query && !args.sender && args.filename) {
          const fNeedle = String(args.filename).toLowerCase();
          matches = fixtures.mailThreads.filter((t) => !t.mailboxes.includes('spam') && t.attachments.some((a) => a.filename.toLowerCase().includes(fNeedle)));
        }
        const titles = matches.map((m) => m.subject);
        const choices = matches.map((m) => ({ key: m.selectionKey, detail: `${m.sender} · ${m.lastDate.slice(0, 10)}` }));
        if (!matches.length || matches.length > 1) {
          return { isError: false, text: JSON.stringify({ matches: titles, choices, attachments: [] }) };
        }
        const match = matches[0];
        const fNeedle = args.filename ? String(args.filename).toLowerCase() : null;
        const allowDownload = args.download === true;
        const files = match.attachments
          .filter((a) => !fNeedle || a.filename.toLowerCase().includes(fNeedle))
          .slice(0, 3)
          .map((a) => {
            if (allowDownload && a.status === 'not_downloaded') {
              if ((a.sizeBytes ?? 0) > 5_242_880) {
                return {
                  filename: a.filename,
                  mimeType: a.mimeType,
                  status: 'too_large',
                  sizeBytes: a.sizeBytes,
                  coverage: 'Attachment exceeds the 5 MB on-demand download limit.',
                  sender: match.sender,
                  sent: match.lastDate,
                  subject: match.subject,
                };
              }
              if (typeof a.downloadableText === 'string' && a.downloadableText.length > 0) {
                return {
                  filename: a.filename,
                  mimeType: a.mimeType,
                  status: 'extracted',
                  downloadedNow: true,
                  text: a.downloadableText,
                  coverage: 'downloaded attachment excerpt',
                  sender: match.sender,
                  sent: match.lastDate,
                  subject: match.subject,
                };
              }
            }
            return {
              filename: a.filename,
              mimeType: a.mimeType,
              status: a.status,
              ...(a.text ? { text: a.text } : {}),
              coverage: a.coverage ?? (a.status === 'extracted' ? 'cached attachment excerpt' : ''),
              sender: match.sender,
              sent: match.lastDate,
              subject: match.subject,
            };
          });
        return { isError: false, text: JSON.stringify({ matches: titles, choices, attachments: files }) };
      }

      if (toolName === 'prepare_mail_draft') {
        return {
          isError: false,
          text: JSON.stringify({
            action: { kind: 'mailDraft', mode: 'new', ...args },
            saved: false,
          }),
        };
      }

      if (toolName === 'prepare_mail_reply') {
        const matches = args.selectionKey
          ? fixtures.mailThreads.filter((t) => !t.mailboxes.includes('spam') && t.selectionKey === args.selectionKey)
          : this.filterThreads({ query: args.query, sender: args.sender });
        if (!matches.length) {
          return { isError: true, text: 'Could not find a matching email thread to reply to or forward.' };
        }
        if (matches.length > 1) {
          return { isError: true, text: `Multiple email threads matched (${matches.map((m) => m.subject).slice(0, 3).join('; ')}). Specify selectionKey or sender.` };
        }
        const target = matches[0];
        return {
          isError: false,
          text: JSON.stringify({
            action: {
              kind: 'mailDraft',
              mode: args.mode ?? 'reply',
              targetKey: target.selectionKey,
              subject: target.subject,
              ...args,
            },
            saved: false,
          }),
        };
      }

      if (toolName === 'prepare_mail_triage') {
        const keys = [];
        if (typeof args.selectionKey === 'string' && args.selectionKey) keys.push(args.selectionKey);
        if (Array.isArray(args.selectionKeys)) {
          for (const k of args.selectionKeys) {
            if (typeof k === 'string' && k && !keys.includes(k)) keys.push(k);
          }
        }
        const targets = keys.length
          ? fixtures.mailThreads.filter((t) => !t.mailboxes.includes('spam') && keys.includes(t.selectionKey))
          : this.filterThreads({ query: args.query, sender: args.sender, mailbox: args.mailbox });
        if (!targets.length) {
          return { isError: true, text: 'Could not find any matching email thread for that action.' };
        }
        if (String(args.action ?? '').toLowerCase() === 'unsubscribe') {
          if (targets.length !== 1 || typeof targets[0].oneClickUnsubscribeURL !== 'string' || !targets[0].oneClickUnsubscribeURL) {
            return { isError: true, text: 'This email does not offer one-click unsubscribe here. Open Email to unsubscribe.' };
          }
        }
        return {
          isError: false,
          text: JSON.stringify({
            action: {
              kind: 'mailTriage',
              ...args,
              targetCount: targets.length,
              targets: targets.map((t) => t.selectionKey),
            },
            saved: false,
          }),
        };
      }

      return { isError: true, text: `Unsupported mail tool ${toolName}` };
    },
  };
}

function containsRawToolCallMarkup(text) {
  return typeof text === 'string' && /<\|?tool_call>|<tool_call\|>|<\/tool_call>|<\|call:/.test(text);
}

function extractMarkupToolName(text) {
  if (!containsRawToolCallMarkup(text)) return null;
  const callMatch = text.match(/call:([A-Za-z0-9_]+)/);
  if (callMatch) return callMatch[1];
  const jsonMatch = text.match(/"name"\s*:\s*"([A-Za-z0-9_]+)"/);
  return jsonMatch ? jsonMatch[1] : null;
}

function buildMlxPayload(req, serverModel, recovery, useBudgetThinking, preferredToolName = null) {
  const messages = [{ role: 'system', content: req.instructions }];
  for (const m of req.messages) {
    if (m.role === 'user') {
      messages.push({ role: 'user', content: m.text });
    } else if (m.role === 'assistant') {
      const texts = (m.content ?? []).filter((p) => p.type === 'text').map((p) => p.text);
      const calls = (m.content ?? [])
        .filter((p) => p.type === 'toolCall')
        .map((p) => ({
          id: p.id,
          type: 'function',
          function: { name: p.name, arguments: JSON.stringify(p.arguments) },
        }));
      const msg = { role: 'assistant', content: texts.join('\n') };
      if (calls.length) msg.tool_calls = calls;
      messages.push(msg);
    } else if (m.role === 'toolResult') {
      messages.push({
        role: 'tool',
        tool_call_id: m.toolCallId,
        content: (m.isError ? 'Tool failed: ' : '') + m.text,
      });
    }
  }
  const reasoningBudget = thinking === 'budget128' ? 128 : 256;
  const body = {
    model: serverModel,
    messages,
    stream: streamMode === 'on' && !recovery,
    ...(streamMode === 'on' && !recovery ? { stream_options: { include_usage: true } } : {}),
    max_tokens: 3072,
    temperature: recovery ? 0 : (tempOverride ?? req.temperature ?? 0.2),
    top_p: 0.95,
    top_k: 20,
    enable_thinking: Boolean(useBudgetThinking && !recovery),
    reasoning_effort: useBudgetThinking && !recovery ? 'low' : 'none',
    ...(useBudgetThinking && !recovery ? { reasoning_budget_tokens: reasoningBudget } : {}),
  };

  if (!recovery && req.tools?.length) {
    body.tools = req.tools.map((t) => ({
      type: 'function',
      function: { name: t.name, description: t.description, parameters: t.parameters },
    }));
    body.tool_choice = req.toolChoice ?? 'auto';
    body.parallel_tool_calls = true;
  } else if (recovery && req.tools?.length) {
    const matched = preferredToolName ? req.tools.find((t) => t.name === preferredToolName) : null;
    const recoveryTools = matched ? [matched] : req.tools;
    const forceToolCall = Boolean(matched) || (req.toolChoice ?? 'auto') === 'required';
    const variants = recoveryTools.map((t) => ({
      type: 'object',
      additionalProperties: false,
      required: ['type', 'name', 'arguments'],
      properties: {
        type: { const: 'tool_call' },
        name: { const: t.name },
        arguments: t.parameters,
      },
    }));
    if (!forceToolCall) {
      variants.push({
        type: 'object',
        additionalProperties: false,
        required: ['type', 'text'],
        properties: { type: { const: 'text' }, text: { type: 'string', minLength: 1 } },
      });
    }
    const schema = variants.length === 1 ? variants[0] : { anyOf: variants };
    const catalog = recoveryTools.map((t) => `- ${t.name}: ${t.description ?? ''}`).join('\n');
    body.messages = [
      {
        role: 'system',
        content: forceToolCall
          ? `${req.instructions}\n\nAvailable tools:\n${catalog}\n\nReply with ONE JSON object calling the tool matching the required schema.`
          : `${req.instructions}\n\nAvailable tools:\n${catalog}\n\nReply with ONE JSON object matching the required schema.`,
      },
      ...messages.slice(1),
    ];
    body.response_format = {
      type: 'json_schema',
      json_schema: { name: 'assistant_step', schema },
    };
  }
  return body;
}

function makeModelInvoker(endpoint, serverModel) {
  let promptTokens = 0;
  let peakPromptTokens = 0;
  let peakReqChars = 0;
  let archivedToolCount = 0;
  let completionTokens = 0;
  let cachedTokens = 0;
  let modelErrors = 0;
  const ttftMs = [];
  const tokPerSec = [];

  async function postStream(payload) {
    const t0 = performance.now();
    const r = await fetch(endpoint, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify(payload),
    });
    if (!r.ok) {
      modelErrors++;
      throw Error(`mlx-serve HTTP ${r.status}: ${(await r.text()).slice(0, 400)}`);
    }
    const reader = r.body.getReader();
    const decoder = new TextDecoder();
    let buffer = '';
    let contentText = '';
    const callsByIndex = new Map();
    let firstTokenRecorded = false;
    let finalUsage = null;
    let finalTimings = null;

    const handleLine = (rawLine) => {
      const line = rawLine.trim();
      if (!line.startsWith('data:')) return;
      const body = line.slice(5).trim();
      if (!body || body === '[DONE]') return;
      let chunk;
      try { chunk = JSON.parse(body); } catch { return; }
      if (chunk.usage) finalUsage = chunk.usage;
      if (chunk.timings) finalTimings = chunk.timings;
      const choice = chunk.choices?.[0];
      const delta = choice?.delta;
      if (!delta) return;
      const hasToken =
        (typeof delta.content === 'string' && delta.content.length > 0) ||
        (typeof delta.reasoning_content === 'string' && delta.reasoning_content.length > 0) ||
        (Array.isArray(delta.tool_calls) && delta.tool_calls.length > 0);
      if (hasToken && !firstTokenRecorded) {
        firstTokenRecorded = true;
        ttftMs.push(Math.round(performance.now() - t0));
      }
      if (typeof delta.content === 'string') contentText += delta.content;
      if (Array.isArray(delta.tool_calls)) {
        for (const tc of delta.tool_calls) {
          const idx = Number.isInteger(tc.index) ? tc.index : 0;
          let entry = callsByIndex.get(idx);
          if (!entry) {
            entry = { id: '', type: 'function', function: { name: '', arguments: '' } };
            callsByIndex.set(idx, entry);
          }
          if (tc.id) entry.id = tc.id;
          if (tc.function?.name) entry.function.name += tc.function.name;
          if (typeof tc.function?.arguments === 'string') entry.function.arguments += tc.function.arguments;
        }
      }
    };

    while (true) {
      const { value, done } = await reader.read();
      if (done) break;
      buffer += decoder.decode(value, { stream: true });
      const lines = buffer.split(/\r?\n/);
      buffer = lines.pop() ?? '';
      for (const line of lines) handleLine(line);
    }
    if (buffer.trim()) handleLine(buffer);

    if (finalUsage) {
      const pt = finalUsage.prompt_tokens ?? 0;
      promptTokens += pt;
      peakPromptTokens = Math.max(peakPromptTokens, pt);
      completionTokens += finalUsage.completion_tokens ?? 0;
      cachedTokens += finalUsage.prompt_tokens_details?.cached_tokens ?? finalUsage.cached_tokens ?? 0;
    }
    if (finalTimings?.predicted_per_second > 0) {
      tokPerSec.push(Number(finalTimings.predicted_per_second.toFixed(1)));
    }
    const toolCalls = [...callsByIndex.entries()]
      .sort((a, b) => a[0] - b[0])
      .map(([, entry]) => entry);
    return {
      choices: [{
        message: {
          content: contentText,
          ...(toolCalls.length ? { tool_calls: toolCalls } : {}),
        },
      }],
      usage: finalUsage,
      timings: finalTimings,
    };
  }

  async function post(payload) {
    if (payload.stream) return postStream(payload);
    const r = await fetch(endpoint, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify(payload),
    });
    if (!r.ok) {
      modelErrors++;
      throw Error(`mlx-serve HTTP ${r.status}: ${(await r.text()).slice(0, 400)}`);
    }
    const data = await r.json();
    const pt = data.usage?.prompt_tokens ?? 0;
    promptTokens += pt;
    peakPromptTokens = Math.max(peakPromptTokens, pt);
    completionTokens += data.usage?.completion_tokens ?? 0;
    cachedTokens += data.usage?.prompt_tokens_details?.cached_tokens ?? 0;
    if (data.timings?.predicted_per_second > 0) {
      tokPerSec.push(Number(data.timings.predicted_per_second.toFixed(1)));
    }
    return data;
  }

  async function generate(req) {
    const reqChars = (req.instructions?.length ?? 0) + JSON.stringify(req.messages ?? []).length;
    peakReqChars = Math.max(peakReqChars, reqChars);
    const archivedInReq = (req.messages ?? []).filter(
      (m) => m.role === 'toolResult' && typeof m.text === 'string' && /^\[Archived\b/.test(m.text),
    ).length;
    archivedToolCount = Math.max(archivedToolCount, archivedInReq);
    const isSynthesis = !req.tools?.length || req.messages.some((m) => m.role === 'toolResult');
    const useBudgetThinking = (thinking === 'budget256' || thinking === 'budget128') && isSynthesis;
    const first = await post(buildMlxPayload(req, serverModel, false, useBudgetThinking));
    const choice = first.choices?.[0]?.message;
    const content = [];
    const rawText = typeof choice?.content === 'string' ? choice.content.trim() : '';
    const rawCalls = choice?.tool_calls ?? [];
    const leakedMarkup = !rawCalls.length && Boolean(req.tools?.length) && containsRawToolCallMarkup(rawText);
    const missingRequiredToolCall = !rawCalls.length && Boolean(req.tools?.length) && req.toolChoice === 'required';
    if (rawText && !leakedMarkup) {
      content.push({ type: 'text', text: rawText });
    }
    let badToolArgs = false;
    let badToolName = null;
    for (const call of rawCalls) {
      try {
        const parsedArgs = JSON.parse(call.function.arguments);
        if (!parsedArgs || typeof parsedArgs !== 'object' || Array.isArray(parsedArgs)) {
          throw new Error('Tool arguments must be a JSON object');
        }
        content.push({
          type: 'toolCall',
          id: call.id || `call_${Date.now()}_${Math.random().toString(16).slice(2, 8)}`,
          name: call.function.name,
          arguments: parsedArgs,
        });
      } catch {
        badToolArgs = true;
        if (!badToolName && typeof call?.function?.name === 'string') badToolName = call.function.name;
      }
    }
    if (badToolArgs) modelErrors++;
    if (content.length > 0 && !badToolArgs && !leakedMarkup && !missingRequiredToolCall) return { content };

    if (!req.tools?.length) {
      modelErrors++;
      return { content: [{ type: 'text', text: 'The local model returned an empty response.' }] };
    }
    const preferredToolName = leakedMarkup ? extractMarkupToolName(rawText) : badToolName;
    try {
      const rec = await post(buildMlxPayload(req, serverModel, true, false, preferredToolName));
      const env = JSON.parse(rec.choices[0].message.content);
      if (env.type === 'tool_call') {
        return {
          content: [{ type: 'toolCall', id: `rec_${Date.now()}`, name: env.name, arguments: env.arguments }],
          recovered: true,
        };
      }
      if (containsRawToolCallMarkup(env.text)) {
        throw new Error('Recovery returned leaked tool markup in text envelope');
      }
      return { content: [{ type: 'text', text: env.text ?? '' }], recovered: true };
    } catch {
      modelErrors++;
      return { content: [{ type: 'text', text: 'The local model returned invalid tool arguments.' }] };
    }
  }

  return {
    generate,
    stats: () => ({
      promptTokens,
      peakPromptTokens,
      peakReqChars,
      archivedToolCount,
      completionTokens,
      cachedTokens,
      modelErrors,
      ttftMs: [...ttftMs],
      tokPerSec: [...tokPerSec],
    }),
  };
}

function normalizeEvalText(text) {
  return String(text ?? '').replace(/\s+/g, ' ').trim().toLowerCase();
}

function validateComposerPicker(args, selectedText) {
  const validControls = new Set(['yes_no', 'pick_one', 'pick_many', 'date_time', 'amount', 'text']);
  const reply = typeof args.reply === 'string' ? args.reply : 'needed';
  const hay = normalizeEvalText(selectedText);
  const rawQuestions = Array.isArray(args.questions) ? args.questions : [];
  const validQuestions = [];
  for (const item of rawQuestions.slice(0, 3)) {
    const question = typeof item?.question === 'string' ? item.question.trim() : '';
    let control = typeof item?.control === 'string' ? item.control : '';
    const quote = typeof item?.quote === 'string' ? item.quote.trim() : '';
    if (question.length < 3 || question.length > 140 || !validControls.has(control) || !quote) continue;
    const normQuote = normalizeEvalText(quote);
    if (!normQuote || !hay.includes(normQuote)) continue;
    let options = [];
    if (control === 'pick_one' || control === 'pick_many') {
      const seen = new Set();
      for (const opt of Array.isArray(item.options) ? item.options : []) {
        const clean = typeof opt === 'string' ? opt.trim() : '';
        const normOpt = normalizeEvalText(clean);
        if (!clean || clean.length > 80 || !normOpt || !hay.includes(normOpt) || seen.has(normOpt)) continue;
        seen.add(normOpt);
        options.push(clean);
        if (options.length >= 4) break;
      }
      if (options.length < 2) {
        control = 'text';
        options = [];
      }
    }
    validQuestions.push({ question, control, options, quote });
  }
  if (reply === 'needed' && validQuestions.length === 0) {
    return { ok: false, problem: 'Copy an exact sentence or phrase verbatim from the email in quote.' };
  }
  return { ok: true, picker: { reply, questions: validQuestions } };
}

function compileAppleRunner(tempDir) {
  const bin = join(tempDir, 'apple-runner');
  execFileSync('xcrun', [
    'swiftc', '-O', '-target', 'arm64-apple-macosx27.0', '-D', 'BANANA_AI',
    join(REPO, 'Banana/Pi/AppleFoundationModel.swift'),
    join(REPO, 'Banana/Views/Mail/MailDraftPrompt.swift'),
    join(REPO, 'Banana/Views/Mail/MailDraftWorkflow.swift'),
    join(REPO, 'tools/pi-evaluation/first-use/AppleComposer.swift'),
    '-o', bin,
  ], { stdio: 'inherit' });
  return bin;
}

function startAppleWorker(bin) {
  const proc = spawn(bin, ['--worker'], { stdio: ['pipe', 'pipe', 'pipe'] });
  let stderr = '';
  proc.stderr.on('data', (chunk) => { stderr += chunk.toString(); });
  const rl = readline.createInterface({ input: proc.stdout });
  const pending = new Map();
  let seq = 0;
  let readyResolve;
  let readyReject;
  const ready = new Promise((resolveReady, rejectReady) => {
    readyResolve = resolveReady;
    readyReject = rejectReady;
  });
  rl.on('line', (line) => {
    let msg;
    try { msg = JSON.parse(line); } catch { return; }
    if (msg.ready) {
      readyResolve(msg);
      return;
    }
    const handler = pending.get(msg.id);
    if (handler) {
      pending.delete(msg.id);
      handler.resolve(msg);
    }
  });
  proc.on('exit', (code) => {
    const err = new Error(`apple-runner exited (${code}): ${stderr.slice(-800).trim()}`);
    readyReject(err);
    for (const [, handler] of pending) handler.reject(err);
    pending.clear();
  });

  async function callApple(req) {
    const id = `apple_${++seq}`;
    const payload = {
      id,
      request: {
        instructions: req.instructions,
        tools: req.tools ?? [],
        messages: req.messages ?? [],
        maxTokens: Math.min(req.maxTokens ?? 1024, 1024),
        ...(req.temperature === undefined ? {} : { temperature: req.temperature }),
        ...(req.responseSchema ? { responseSchema: req.responseSchema } : {}),
      },
    };
    const resp = await new Promise((resolveCall, rejectCall) => {
      pending.set(id, { resolve: resolveCall, reject: rejectCall });
      proc.stdin.write(JSON.stringify(payload) + '\n');
    });
    if (resp.error) throw new Error(resp.error);
    return resp.result;
  }

  return {
    ready,
    pid: proc.pid,
    makeInvoker: () => {
      let peakReqChars = 0;
      let archivedToolCount = 0;
      let modelErrors = 0;
      return {
        generate: async (req) => {
          const reqChars = (req.instructions?.length ?? 0) + JSON.stringify(req.messages ?? []).length;
          peakReqChars = Math.max(peakReqChars, reqChars);
          const archivedInReq = (req.messages ?? []).filter(
            (m) => m.role === 'toolResult' && typeof m.text === 'string' && /^\[Archived\b/.test(m.text),
          ).length;
          archivedToolCount = Math.max(archivedToolCount, archivedInReq);
          try {
            return await callApple(req);
          } catch (err) {
            modelErrors++;
            throw err;
          }
        },
        stats: () => ({
          promptTokens: 0,
          peakPromptTokens: 0,
          peakReqChars,
          archivedToolCount,
          completionTokens: 0,
          cachedTokens: 0,
          modelErrors,
          ttftMs: [],
          tokPerSec: [],
        }),
      };
    },
    stop: async () => {
      rl.close();
      proc.stdin.end();
      proc.kill('SIGTERM');
      await new Promise((resolveExit) => {
        const timer = setTimeout(() => { proc.kill('SIGKILL'); resolveExit(); }, 3000);
        proc.once('exit', () => { clearTimeout(timer); resolveExit(); });
      });
    },
  };
}

async function runComposerScenario(scenario, mailBridge, driverBin, createInvoker, serverModel) {
  const mailBundle = readFileSync(join(REPO, 'Banana/Pi/Resources/pi-mail.js'), 'utf8');
  const invoker = createInvoker();
  const comp = (scenario.composerKey && fixtures.composerScenarios?.[scenario.composerKey]) || fixtures.composerScenario;
  const matchedThread = comp.threadKey
    ? fixtures.mailThreads.find((t) => !t.mailboxes.includes('spam') && t.selectionKey === comp.threadKey)
    : fixtures.mailThreads.find(
        (t) =>
          !t.mailboxes.includes('spam') &&
          t.subject.toLowerCase() === String(comp.email?.subject ?? '').toLowerCase(),
      );
  const toolCalls = [];
  const startedAt = Date.now();
  const mailScope = vm.createContext({
    nativeToolStart(raw, callback) {
      const req = JSON.parse(raw);
      const name = req.name;
      const args = req.arguments ?? {};
      toolCalls.push({ name, arguments: args });
      if (['list_calendar_events', 'find_free_time', 'check_time'].includes(name)) {
        const res = runSwiftDriver(driverBin, {
          op: name,
          now: fixtures.clock.instant,
          timeZone: fixtures.clock.timeZone,
          events: fixtures.calendarEvents,
          argumentsRaw: JSON.stringify(args),
        });
        callback(JSON.stringify(res.ok ? { ok: true, value: res.value } : { ok: false, error: { message: res.error } }));
        return 1;
      }
      if (name === 'read_thread') {
        const records = [];
        if (matchedThread) {
          for (const m of matchedThread.messages ?? []) {
            if (m.isDraft) continue;
            const isOwner = String(m.sender ?? '').toLowerCase().includes('noor@plan.example');
            records.push({
              kind: 'thread',
              from: isOwner ? 'owner' : 'correspondent',
              about: m.sent ?? matchedThread.subject,
              text: m.text ?? '',
            });
          }
        }
        const fromNeedle = String(comp.email?.from ?? '').trim().toLowerCase();
        if (fromNeedle) {
          for (const t of fixtures.mailThreads) {
            if (t === matchedThread || t.mailboxes.includes('spam')) continue;
            const involvesSender =
              t.sender.toLowerCase().includes(fromNeedle) ||
              (t.messages ?? []).some((m) => String(m.sender ?? '').toLowerCase().includes(fromNeedle));
            if (!involvesSender) continue;
            for (const m of (t.messages ?? []).slice(0, 2)) {
              if (m.isDraft) continue;
              const isOwner = String(m.sender ?? '').toLowerCase().includes('noor@plan.example');
              records.push({
                kind: 'correspondent_thread',
                from: isOwner ? 'owner' : 'correspondent',
                about: t.subject,
                text: m.text ?? '',
              });
            }
          }
        }
        callback(JSON.stringify({ ok: true, value: { records: records.slice(0, 8) } }));
        return 2;
      }
      if (name === 'search_mail') {
        const rows = mailBridge.filterThreads({ query: args.query });
        const records = [];
        for (const t of rows.slice(0, 4)) {
          for (const m of (t.messages ?? []).slice(0, 2)) {
            if (m.isDraft) continue;
            const isOwner = String(m.sender ?? '').toLowerCase().includes('noor@plan.example');
            records.push({
              kind: 'search',
              from: isOwner ? 'owner' : 'correspondent',
              about: t.subject,
              text: m.text ?? '',
            });
          }
        }
        callback(JSON.stringify({ ok: true, value: { records: records.slice(0, 8) } }));
        return 2;
      }
      if (name === 'read_attachments') {
        const rawAttachments = comp.attachments ?? matchedThread?.attachments ?? [];
        const extracted = rawAttachments.filter((a) => a.status === 'extracted' && typeof a.text === 'string' && a.text.length > 0);
        if (!extracted.length) {
          callback(JSON.stringify({ ok: true, value: { error: 'No cached attachment text is available on this email.' } }));
        } else {
          const records = extracted.slice(0, 8).map((a) => ({
            kind: 'attachment',
            from: 'correspondent',
            about: a.filename,
            text: a.text,
          }));
          callback(JSON.stringify({ ok: true, value: { records } }));
        }
        return 2;
      }
      if (name === 'check_reply' || name === 'submit_reply') {
        const body = typeof args.body === 'string' ? args.body.trim() : '';
        callback(JSON.stringify({ ok: true, value: { ok: true, body, accepted: true } }));
        return 2;
      }
      if (name === 'check_picker') {
        const checked = validateComposerPicker(args, comp.email?.email ?? '');
        callback(JSON.stringify({ ok: true, value: checked }));
        return 3;
      }
      if (name === 'ask_owner') {
        callback(JSON.stringify({ ok: true, value: { ok: true, accepted: true, questions: args.questions ?? [] } }));
        return 3;
      }
      callback(JSON.stringify({ ok: true, value: { records: [] } }));
      return 4;
    },
    nativeToolCancel() {},
    nativeModelStart(raw, callback) {
      const req = JSON.parse(raw);
      invoker.generate(req).then(
        (val) => callback(JSON.stringify({ ok: true, value: val })),
        (err) => callback(JSON.stringify({ ok: false, error: { message: err.message } })),
      );
      return 1;
    },
    nativeModelCancel() {},
    nativeModelStatus: () => JSON.stringify({ available: true, contextWindow: ctxBudget }),
    nativeLog() {},
    crypto: globalThis.crypto,
    performance: globalThis.performance,
    DOMException: globalThis.DOMException,
    reportError: (...args) => console.error(...args),
    console, TextEncoder, TextDecoder, URL, URLSearchParams, AbortController, setTimeout, clearTimeout, queueMicrotask,
  });
  vm.runInContext('globalThis.self = globalThis; globalThis.structuredClone = (v) => v === undefined ? undefined : JSON.parse(JSON.stringify(v));', mailScope);
  vm.runInContext(mailBundle, mailScope);
  const useThinking = thinking === 'budget256' || thinking === 'budget128';
  const mailReq = {
    provider: 'mac-local',
    modelId: serverModel,
    contextWindow: ctxBudget,
    maxTokens: 3072,
    thinking: useThinking ? 'low' : 'off',
    ...(useThinking ? { reasoningBudget: thinking === 'budget128' ? 128 : 256 } : {}),
    toolChoice: 'required',
    temperature: tempOverride ?? 0.4,
    picker: typeof comp.picker === 'boolean' ? comp.picker : comp.email?.mode !== 'new',
    task: comp.task ?? '',
    email: comp.email,
  };
  const outcome = await new Promise((resolve) => {
    mailScope.bananaMailReply(JSON.stringify(mailReq), (raw) => resolve(JSON.parse(raw)));
  });
  const questionText = Array.isArray(outcome.questions) ? outcome.questions.map((q) => q.question).join(' ') : null;
  const finalText = outcome.body ?? outcome.note ?? outcome.clarification ?? questionText ?? outcome.reason ?? outcome.error ?? '';
  const terminalTool = outcome.body ? 'submit_reply' : (outcome.questions || outcome.note) ? 'ask_owner' : outcome.noReply ? 'no_reply_needed' : outcome.error ? 'error' : null;
  return {
    id: scenario.id,
    category: scenario.category,
    title: scenario.title,
    turns: [{
      expect: scenario.turns[0].expect,
      toolCalls,
      terminalTool,
      finalText,
      durationMs: Date.now() - startedAt,
      rounds: toolCalls.length,
      usage: invoker.stats(),
      modelErrors: invoker.stats().modelErrors,
      ...(outcome.error ? { error: outcome.error } : {}),
    }],
  };
}

async function runChatScenario(scenario, runtime, mailBridge, driverBin, createInvoker) {
  const messages = [];
  const loadedDeferredNames = new Set();
  const turnReports = [];
  const terminalTools = new Set([
    'day_plan', 'prepare_event', 'prepare_event_from_email',
    'prepare_event_update', 'prepare_event_cancel', 'prepare_event_rsvp',
    'prepare_mail_draft', 'prepare_mail_reply', 'prepare_mail_triage',
    'create_note', 'prepare_meal', 'open_page', 'search_app',
    ...(fullApp === 'on' ? ['prepare_task'] : []),
  ]);
  const fullAppReadTools = new Set(['read_workouts', 'read_sleep_health', 'list_tasks', 'read_routines', 'read_weather', 'read_podcasts']);

  async function executeToolCall(call) {
    if (call.name === 'tool_search' && deferredTools === 'on') {
      const remainingNames = runtime.base.deferredTools
        .map((t) => t.name)
        .filter((name) => !loadedDeferredNames.has(name));
      const searchRes = await runtime.toolSearch(call.arguments ?? {}, remainingNames);
      for (const name of searchRes.loaded ?? []) loadedDeferredNames.add(name);
      return { isError: Boolean(searchRes.isError), text: searchRes.text };
    }
    if (['list_calendar_events', 'find_free_time', 'check_calendar_interval', 'day_plan'].includes(call.name)) {
      const res = runSwiftDriver(driverBin, {
        op: call.name,
        now: fixtures.clock.instant,
        timeZone: fixtures.clock.timeZone,
        events: fixtures.calendarEvents,
        argumentsRaw: JSON.stringify(call.arguments ?? {}),
      });
      return res.ok ? { isError: false, text: JSON.stringify(res.value) } : { isError: true, text: res.error };
    }
    if (call.name === 'search_contacts') {
      const res = runSwiftDriver(driverBin, {
        op: 'search_contacts',
        now: fixtures.clock.instant,
        timeZone: fixtures.clock.timeZone,
        contacts: fixtures.contacts ?? [],
        argumentsRaw: JSON.stringify(call.arguments ?? {}),
      });
      return res.ok ? { isError: false, text: JSON.stringify(res.value) } : { isError: true, text: res.error };
    }
    if (call.name === 'read_booking_link') {
      const booking = fixtures.bookingLink ?? { available: false, hasConfirmedLink: false, canShare: false };
      const includeTypes = call.arguments?.includeTypes !== false;
      const payload = {
        ...booking,
        bookingTypes: includeTypes ? (booking.bookingTypes ?? []) : [],
      };
      return { isError: false, text: JSON.stringify(payload) };
    }
    if (fullApp === 'on' && call.name === 'read_personal_context') {
      const pc = fixtures.personalContext;
      if (!pc) {
        return { isError: false, text: JSON.stringify({ available: false, groundingNote: fixtures.personalContextPrompt ?? '' }) };
      }
      const section = typeof call.arguments?.section === 'string' ? call.arguments.section.trim().toLowerCase() : 'all';
      const baseMeta = {
        schemaVersion: pc.schemaVersion ?? 1,
        account: pc.account,
        updatedAtMillis: pc.updatedAtMillis,
        groundingNote: pc.groundingNote,
      };
      const sectionMap = {
        working_hours: pc.workingHours,
        calendar_habits: pc.calendarHabits,
        contacts: pc.frequentContacts,
        workflows: pc.recurringWorkflows,
        preferences: pc.preferences,
      };
      if (!section || section === 'all') {
        return { isError: false, text: JSON.stringify(pc) };
      }
      if (Object.hasOwn(sectionMap, section)) {
        return { isError: false, text: JSON.stringify({ ...baseMeta, section, data: sectionMap[section] }) };
      }
      return { isError: true, text: `Unknown personal context section "${section}".` };
    }
    if (fullApp === 'on' && fullAppReadTools.has(call.name)) {
      const res = runSwiftDriver(driverBin, {
        op: call.name,
        now: fixtures.clock.instant,
        timeZone: fixtures.clock.timeZone,
        workouts: fixtures.workouts,
        sleepHealth: fixtures.sleepHealth,
        tasks: fixtures.tasks,
        routines: fixtures.routines,
        weather: fixtures.weather,
        podcasts: fixtures.podcasts,
        argumentsRaw: JSON.stringify(call.arguments ?? {}),
      });
      return res.ok ? { isError: false, text: JSON.stringify(res.value) } : { isError: true, text: res.error };
    }
    if ([
      'read_mail_inbox', 'read_mail_thread', 'read_mail_attachments', 'search_mail',
      'prepare_mail_draft', 'prepare_mail_reply', 'prepare_mail_triage',
    ].includes(call.name)) {
      return mailBridge.execute(call.name, call.arguments, driverBin);
    }
    if (call.name === 'list_notes') {
      const notes = fixtures.notes ?? [];
      const limit = Math.min(10, Math.max(1, call.arguments?.limit ?? 5));
      const offset = typeof call.arguments?.cursor === 'string' ? Number(call.arguments.cursor) || 0 : 0;
      const slice = notes.slice(offset, offset + limit);
      const hasMore = offset + slice.length < notes.length;
      const nextCursor = hasMore ? String(offset + slice.length) : undefined;
      return {
        isError: false,
        text: JSON.stringify({
          notes: slice.map((n) => ({
            id: n.id,
            text: n.text.slice(0, 280),
            truncated: n.text.length > 280,
            createdAt: n.createdAt,
          })),
          totalCount: notes.length,
          returnedCount: slice.length,
          hasMore,
          ...(nextCursor ? { nextCursor } : {}),
        }),
      };
    }
    if (call.name === 'read_note') {
      const note = (fixtures.notes ?? []).find((n) => n.id === call.arguments?.id);
      return note
        ? { isError: false, text: JSON.stringify({ id: note.id, text: note.text, truncated: false }) }
        : { isError: true, text: 'That note could not be found.' };
    }
    if (['prepare_event', 'prepare_event_from_email'].includes(call.name)) {
      const res = runSwiftDriver(driverBin, {
        op: 'validate_event',
        actionTool: call.name,
        now: fixtures.clock.instant,
        timeZone: fixtures.clock.timeZone,
        events: fixtures.calendarEvents,
        argumentsRaw: JSON.stringify(call.arguments ?? {}),
      });
      if (!res.ok) return { isError: true, text: res.error };
      return { isError: false, text: JSON.stringify({ action: { kind: call.name, ...call.arguments, ...res.value }, saved: false }) };
    }
    if (['prepare_event_update', 'prepare_event_cancel', 'prepare_event_rsvp'].includes(call.name)) {
      const res = runSwiftDriver(driverBin, {
        op: 'validate_event_action',
        actionTool: call.name,
        now: fixtures.clock.instant,
        timeZone: fixtures.clock.timeZone,
        events: fixtures.calendarEvents,
        argumentsRaw: JSON.stringify(call.arguments ?? {}),
      });
      if (!res.ok) return { isError: true, text: res.error };
      return { isError: false, text: JSON.stringify({ action: { kind: call.name, ...call.arguments, ...res.value }, saved: false }) };
    }
    if (['create_note', 'prepare_meal', 'open_page', 'search_app'].includes(call.name) || (fullApp === 'on' && call.name === 'prepare_task')) {
      return { isError: false, text: JSON.stringify({ action: { kind: call.name, ...call.arguments }, saved: false }) };
    }
    return { isError: true, text: `Unsupported tool ${call.name}` };
  }

  const scenarioInstructions =
    scenario.injectPersonalContext === true && fixtures.personalContextPrompt
      ? `${runtime.base.instructions}\n<personal-context>\n${fixtures.personalContextPrompt}\n</personal-context>`
      : runtime.base.instructions;

  for (const turn of scenario.turns) {
    messages.push({ role: 'user', text: turn.user });
    const invoker = createInvoker();
    const turnToolCalls = [];
    const startedAt = Date.now();
    let finalText = null;
    let terminalTool = null;
    let turnTerminalTools = [];
    let rounds = 0;

    for (let r = 0; r < maxRounds; r++) {
      rounds = r + 1;
      const activeTools = deferredTools === 'on'
        ? [...runtime.base.tools, ...runtime.base.deferredTools.filter((t) => loadedDeferredNames.has(t.name))]
        : runtime.base.tools;
      const out = await runtime.route(
        {
          instructions: scenarioInstructions,
          tools: activeTools,
          messages: [...messages],
          temperature: tempOverride ?? 0.2,
          contextWindow: archiveMode === 'off' ? 10_000_000 : ctxBudget,
        },
        invoker.generate,
      );
      const calls = (out.content ?? []).filter((p) => p.type === 'toolCall');
      if (!calls.length) {
        finalText = (out.content ?? []).filter((p) => p.type === 'text').map((p) => p.text).join('\n').trim();
        messages.push({ role: 'assistant', content: [{ type: 'text', text: finalText }] });
        break;
      }

      for (const call of calls) {
        turnToolCalls.push({ name: call.name, arguments: call.arguments, recovered: Boolean(out.recovered) });
      }
      messages.push({
        role: 'assistant',
        content: calls.map((call) => ({ type: 'toolCall', id: call.id, name: call.name, arguments: call.arguments })),
      });

      const executed = [];
      for (const call of calls) {
        const result = await executeToolCall(call);
        executed.push({ call, result });
        messages.push({
          role: 'toolResult',
          toolCallId: call.id,
          toolName: call.name,
          text: result.text,
          isError: result.isError,
        });
      }

      const allTerminal =
        executed.length > 0 &&
        executed.every(
          ({ call, result }) =>
            !result.isError &&
            terminalTools.has(call.name) &&
            !(call.name === 'day_plan' && turnToolCalls.length > 1),
        );
      if (allTerminal) {
        turnTerminalTools = executed.map(({ call }) => call.name);
        terminalTool = turnTerminalTools[0];
        if (executed.length === 1 && executed[0].call.name === 'day_plan') {
          try {
            const dp = JSON.parse(executed[0].result.text);
            const titles = (dp.items ?? []).map((item) => `${item.title} (${item.start})`).join('; ');
            finalText = `Shown day_plan for ${dp.date ?? 'day'}: ${titles || 'no events'}.`;
          } catch {
            finalText = 'Shown day_plan card.';
          }
        } else if (turnTerminalTools.length === 1) {
          finalText = `Shown ${terminalTool} card.`;
        } else {
          finalText = `Shown ${turnTerminalTools.join(' + ')} cards.`;
        }
        messages.push({ role: 'assistant', content: [{ type: 'text', text: finalText }] });
        break;
      }
    }

    const st = invoker.stats();
    turnReports.push({
      expect: turn.expect,
      toolCalls: turnToolCalls,
      terminalTool,
      ...(turnTerminalTools.length ? { terminalTools: turnTerminalTools } : {}),
      finalText,
      durationMs: Date.now() - startedAt,
      rounds,
      usage: {
        promptTokens: st.promptTokens,
        peakPromptTokens: st.peakPromptTokens,
        peakReqChars: st.peakReqChars,
        archivedToolCount: st.archivedToolCount,
        completionTokens: st.completionTokens,
        cachedTokens: st.cachedTokens,
        ttftMs: st.ttftMs,
        tokPerSec: st.tokPerSec,
      },
      modelErrors: st.modelErrors,
      ...(finalText === null && terminalTool === null ? { error: `Exceeded maxRounds=${maxRounds}` } : {}),
    });
  }

  return {
    id: scenario.id,
    category: scenario.category,
    title: scenario.title,
    turns: turnReports,
  };
}

function sampleRssMB(pid) {
  if (!pid) return 0;
  try {
    const out = execFileSync('ps', ['-o', 'rss=', '-p', String(pid)], { encoding: 'utf8' }).trim();
    const kb = Number(out.split(/\s+/)[0]);
    return Number.isFinite(kb) && kb > 0 ? Math.round(kb / 1024) : 0;
  } catch {
    return 0;
  }
}

async function waitForServer(child, getStderr) {
  const deadline = Date.now() + 120_000;
  while (Date.now() < deadline) {
    if (child.exitCode !== null) {
      const tail = getStderr().slice(-1200).trim();
      throw Error(`mlx-serve exited with ${child.exitCode}${tail ? `\n${tail}` : ''}`);
    }
    try {
      const r = await fetch(`http://127.0.0.1:${port}/v1/models`);
      if (r.ok) return;
    } catch {}
    await new Promise((r) => setTimeout(r, 400));
  }
  const tail = getStderr().slice(-1200).trim();
  throw Error(`Timed out waiting for mlx-serve${tail ? `\n${tail}` : ''}`);
}

mkdirSync(outDir, { recursive: true });
const { temp, bin: driverBin } = compileDriver();
const runtime = await loadAgentRuntime();
const mailBridge = createMailBridge();

const runStartedAt = Date.now();
let peakRssMB = 0;
let stopBackend = async () => {};

try {
  let serverModel = '';
  let createInvoker;
  let workerPid = 0;

  if (backend === 'apple') {
    const runnerPath = appleRunnerBin || compileAppleRunner(temp);
    const worker = startAppleWorker(runnerPath);
    const status = await worker.ready;
    workerPid = worker.pid ?? 0;
    serverModel = `apple-foundation/on-device (${status.availability?.contextWindow ?? 4096})`;
    createInvoker = worker.makeInvoker;
    stopBackend = worker.stop;
  } else {
    let prefixCacheMem = '1GB';
    let modelType = '';
    try {
      const modelCfg = JSON.parse(readFileSync(join(modelPath, 'config.json'), 'utf8'));
      modelType = String(modelCfg.model_type ?? '').toLowerCase();
      if (modelType.startsWith('gemma4')) prefixCacheMem = '2GB';
    } catch {}
    const mlxArgs = [
      '--model', modelPath,
      '--host', '127.0.0.1',
      '--port', String(port),
      '--no-vision',
      '--ctx-size', '32768',
      '--max-tokens', '3072',
      '--prefix-cache-mem', prefixCacheMem,
      pld === 'on' ? '--pld' : '--no-pld',
    ];
    if (kvQuant !== 'off') {
      mlxArgs.push('--kv-quant', kvQuant);
    }
    if (modelType.startsWith('qwen3_5') || modelType.startsWith('qwen4') || modelType.startsWith('inkling2')) {
      mlxArgs.push('--prefill-chunk', '512', '--ssm-checkpoint-stride', '512');
    } else if (modelType.startsWith('lfm2')) {
      mlxArgs.push('--prefill-chunk', '256', '--ssm-checkpoint-stride', '256');
    }
    const child = spawn(mlxServeBin, mlxArgs, { stdio: ['ignore', 'pipe', 'pipe'] });
    let stderr = '';
    child.stderr.on('data', (chunk) => { stderr += chunk.toString(); });
    workerPid = child.pid ?? 0;
    stopBackend = async () => {
      child.kill('SIGTERM');
      await new Promise((resolveExit) => {
        const timer = setTimeout(() => { child.kill('SIGKILL'); resolveExit(); }, 4000);
        child.once('exit', () => { clearTimeout(timer); resolveExit(); });
      });
    };
    await waitForServer(child, () => stderr);
    const modelsJson = await (await fetch(`http://127.0.0.1:${port}/v1/models`)).json();
    serverModel = modelsJson.data[0].id;
    const endpoint = `http://127.0.0.1:${port}/v1/chat/completions`;
    createInvoker = () => makeModelInvoker(endpoint, serverModel);
  }

  peakRssMB = Math.max(peakRssMB, sampleRssMB(workerPid));
  const results = [];

  for (const scenario of scenarios) {
    const res = scenario.surface === 'mail-composer'
      ? await runComposerScenario(scenario, mailBridge, driverBin, createInvoker, serverModel)
      : await runChatScenario(scenario, runtime, mailBridge, driverBin, createInvoker);
    results.push(res);
    peakRssMB = Math.max(peakRssMB, sampleRssMB(workerPid));
    const ok = res.turns.every((t) => !t.error);
    console.error(`[${serverModel} ${mode}/${thinking}] ${res.id} -> ${res.turns.map((t) => `${t.rounds}r/${t.durationMs}ms`).join(', ')} (${ok ? 'ran' : 'err'})`);
  }

  const meta = {
    backend,
    model: serverModel,
    ...(modelPath ? { modelPath } : {}),
    mode,
    thinking,
    kvQuant,
    pld,
    stream: streamMode,
    temp: tempOverride,
    fullApp,
    deferredTools,
    ctxBudget,
    archive: archiveMode,
    scenariosFile: scenariosArg,
    peakRssMB,
    totalWallMs: Date.now() - runStartedAt,
    agentBundleSHA256: runtime.agentBundleSHA256,
    scenarioCount: scenarios.length,
    ranAt: new Date().toISOString(),
  };
  writeFileSync(join(outDir, 'results.json'), JSON.stringify({ meta, results }, null, 2) + '\n');
  const summary = gradeRun(results, meta);
  writeFileSync(join(outDir, 'summary.json'), JSON.stringify(summary, null, 2) + '\n');
  writeFileSync(join(outDir, 'summary.md'), formatMarkdown(summary));
  process.stdout.write(formatMarkdown(summary));
} finally {
  await stopBackend();
  rmSync(temp, { recursive: true, force: true });
}
