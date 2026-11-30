import type { AssistantMessage, Message, ToolCall, ToolResultMessage } from '@earendil-works/pi-ai';
import { CompactionTask, defineExtension, hook } from '@earendil-works/pi-durable';
import { summarizeToolPayload } from './context-archive.ts';

export type BananaContextSection = (messages: ReadonlyArray<Message>) => string | undefined;

export interface BananaContextSummaryOptions {
  maxChars?: number;
  instructions?: string;
  extraSections?: ReadonlyArray<BananaContextSection>;
}

export interface BananaContextExtensionOptions {
  /** 'summary' (default): deterministic zero-LLM checkpoint; 'decline': skip compaction; false: leave default summarizer. */
  mode?: 'summary' | 'decline' | false;
  maxChars?: number;
  extraSections?: ReadonlyArray<BananaContextSection>;
}

const MAIL_TOOLS = new Set([
  'search_mail',
  'read_mail_thread',
  'read_mail_inbox',
  'read_mail_attachments',
  'categorize_inbox',
]);

function extractMessageText(content: Message['content']): string {
  if (typeof content === 'string') return content.trim();
  return content
    .flatMap((part) => (part.type === 'text' && typeof part.text === 'string' ? [part.text.trim()] : []))
    .filter(Boolean)
    .join('\n')
    .trim();
}

function sanitizeLine(text: string, limit: number): string {
  const oneLine = text.replace(/\s+/g, ' ').trim();
  return oneLine.length <= limit ? oneLine : oneLine.slice(0, Math.max(0, limit - 1)).trimEnd() + '…';
}

function summarizeMailToolMetadata(toolName: string, args: Record<string, unknown>, rawText: string, isError: boolean): string {
  const scopeParts: string[] = [];
  if (typeof args.mailbox === 'string' && args.mailbox) scopeParts.push(`mailbox=${args.mailbox}`);
  if (typeof args.query === 'string' && args.query) scopeParts.push(`query="${sanitizeLine(args.query, 40)}"`);
  if (typeof args.sender === 'string' && args.sender) scopeParts.push(`sender="${sanitizeLine(args.sender, 30)}"`);
  const scope = scopeParts.length ? ` (${scopeParts.join(', ')})` : '';
  if (isError) return `${toolName}${scope}: failed`;
  let countNote = 'checked';
  try {
    const parsed = JSON.parse(rawText) as Record<string, unknown>;
    if (typeof parsed.totalCount === 'number') countNote = `${parsed.totalCount} match(es)`;
    else if (Array.isArray(parsed.matches)) countNote = `${parsed.matches.length} thread(s)`;
    else if (Array.isArray(parsed.threads)) countNote = `${parsed.threads.length} thread(s)`;
    else if (Array.isArray(parsed.records)) countNote = `${parsed.records.length} record(s)`;
    else if (Array.isArray(parsed.items)) countNote = `${parsed.items.length} item(s)`;
    else if (Array.isArray(parsed.files)) countNote = `${parsed.files.length} file(s)`;
  } catch {
    /* keep generic metadata only — never copy raw email text */
  }
  return `${toolName}${scope}: ${countNote}`;
}

/**
 * Deterministic, zero-LLM checkpoint builder (inspired by pi-compact) tailored for
 * personal-assistant conversations (Calendar, Email, Tasks, Notes, Health). Never copies
 * raw cached mail excerpts across compaction boundaries.
 */
export function buildDeterministicCompactionSummary(
  messages: ReadonlyArray<Message>,
  options: BananaContextSummaryOptions = {},
): string {
  const maxChars = Math.max(400, options.maxChars ?? 1800);
  const callArgsById = new Map<string, Record<string, unknown>>();
  const userRequests: string[] = [];
  const dataChecked: string[] = [];
  const seenData = new Set<string>();
  const decisions: string[] = [];

  for (const message of messages) {
    if (message.role === 'user') {
      const raw = extractMessageText(message.content);
      if (!raw) continue;
      if (raw.includes('<summary>')) {
        if (!userRequests.includes('Earlier conversation checkpoint preserved')) {
          userRequests.push('Earlier conversation checkpoint preserved');
        }
        continue;
      }
      userRequests.push(sanitizeLine(raw, 120));
    } else if (message.role === 'assistant') {
      const assistant = message as AssistantMessage;
      for (const part of assistant.content) {
        if (part.type === 'toolCall') {
          const tc = part as ToolCall;
          callArgsById.set(tc.id, (tc.arguments ?? {}) as Record<string, unknown>);
        } else if (part.type === 'text' && part.text.trim()) {
          decisions.push(sanitizeLine(part.text, 160));
        }
      }
    } else if (message.role === 'toolResult') {
      const tr = message as ToolResultMessage;
      const rawText = extractMessageText(tr.content);
      const args = callArgsById.get(tr.toolCallId) ?? {};
      const entry = MAIL_TOOLS.has(tr.toolName)
        ? summarizeMailToolMetadata(tr.toolName, args, rawText, Boolean(tr.isError))
        : sanitizeLine(summarizeToolPayload(tr.toolName, rawText, Boolean(tr.isError)), 140);
      if (!seenData.has(entry)) {
        seenData.add(entry);
        dataChecked.push(entry);
      }
    }
  }

  const sections: string[] = [];
  if (options.instructions?.trim()) {
    sections.push(`## Session Context\n- Focus: ${sanitizeLine(options.instructions, 160)}`);
  }
  const recentRequests = userRequests.slice(-6);
  if (recentRequests.length) {
    sections.push(`## User Requests\n${recentRequests.map((line) => `- ${line}`).join('\n')}`);
  }
  const recentData = dataChecked.slice(-10);
  if (recentData.length) {
    sections.push(`## Data Checked\n${recentData.map((line) => `- ${line}`).join('\n')}`);
  }
  const recentDecisions = decisions.slice(-3);
  if (recentDecisions.length) {
    sections.push(`## Recent Decisions & Answers\n${recentDecisions.map((line) => `- ${line}`).join('\n')}`);
  }
  for (const render of options.extraSections ?? []) {
    const custom = render(messages)?.trim();
    if (custom) sections.push(custom);
  }

  const joined = sections.join('\n\n') || '## Session Context\n- Earlier messages compacted.';
  return joined.length <= maxChars ? joined : joined.slice(0, maxChars - 1).trimEnd() + '…';
}

/**
 * Pluggable Pi Durable context extension. Intercepts CompactionTask.beforeCompact to
 * return a deterministic personal-assistant checkpoint with zero extra LLM calls.
 */
export function createBananaContextExtension(options: BananaContextExtensionOptions = {}) {
  const mode = options.mode ?? 'summary';
  return defineExtension({
    name: 'banana-context',
    hooks: [
      hook(CompactionTask, {
        beforeCompact: async (compaction) => {
          if (mode === false) return undefined;
          if (mode === 'decline') return { kind: 'decline' as const };
          const summary = buildDeterministicCompactionSummary(compaction.messages, {
            maxChars: options.maxChars,
            instructions: compaction.instructions,
            extraSections: options.extraSections,
          });
          return { kind: 'summary' as const, summary };
        },
      }),
    ],
  });
}
