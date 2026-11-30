import { hideQuotedData } from './request-language.ts';

export const UNTRUSTED_READ_TOOLS = new Set([
  'read_mail_thread',
  'read_mail_inbox',
  'read_mail_attachments',
  'read_note',
]);

export const WRITE_DRAFT_TOOLS = new Set([
  'create_note',
  'prepare_event',
  'prepare_event_from_email',
  'prepare_meal',
  'prepare_meal_copy',
  'prepare_task',
]);

export const MAIL_FOLDER_TOOLS = new Set(['search_mail', 'read_mail_inbox', 'read_mail_thread']);

export const UNSUPPORTED_MAIL_FOLDERS = new Set(['spam', 'junk', 'trash', 'bin', 'deleted']);

export const UNSUPPORTED_MAIL_FOLDER_MESSAGE =
  'I can’t search or read Spam or Trash folders from chat. Supported mailboxes are inbox, sent, drafts, starred, important, and all.';

export interface WritePermissions {
  allowNote: boolean;
  allowEvent: boolean;
  allowMeal: boolean;
  allowTask: boolean;
}

/**
 * Derive explicit write-draft permissions from unquoted user instructions so
 * untrusted reads (emails, attachments, notes) cannot inject unwanted writes.
 */
export function writePermissions(latestUserText: string): WritePermissions {
  const unquoted = hideQuotedData(latestUserText);
  const prohibitsWrite =
    /\b(?:without (?:a |an? )?(?:draft|note|event|meal|task|reminder)|no (?:draft|note|event|task|reminder)|don['’]t (?:create|make|save|prepare|draft|add|log|set)|do not (?:create|make|save|prepare|draft|add|log|set)|never (?:create|make|save|prepare|draft|add|log|set))\b/i.test(
      unquoted,
    );
  const allowNote =
    !prohibitsWrite &&
    /\b(?:write|create|save|draft|make|prepare|add|put|jot|record|take)\b[^.!?\n]{0,40}\bnotes?\b|\bnote (?:it|that|this|down)\b/i.test(unquoted);
  const allowEvent =
    !prohibitsWrite &&
    (/\b(?:draft|prepare|create|make|schedule|book|add|put|pencil|block)\b[^.!?\n]{0,60}\b(?:event|calendar|meeting|appointment|slot|block|time)\b/i.test(
      unquoted,
    ) ||
      /\b(?:on|in|to) (?:the |my )?calendar\b/i.test(unquoted));
  const allowMeal =
    !prohibitsWrite &&
    /\b(?:log|prepare|create|add|record)\b[^.!?\n]{0,40}\b(?:meal|food|breakfast|lunch|dinner|snack)\b/i.test(unquoted);
  const allowTask =
    !prohibitsWrite &&
    (/\bremind me\b/i.test(unquoted) ||
      /\b(?:add|create|make|prepare|draft|put|set|turn|save|track)\b[^.!?\n]{0,45}\b(?:tasks?|reminders?|to-?dos?)\b/i.test(unquoted) ||
      /\b(?:to|in|on) (?:my )?(?:reminders?|to-?dos?)\b/i.test(unquoted));
  return { allowNote, allowEvent, allowMeal, allowTask };
}

/** Check whether a mail tool call targets unsupported Spam/Trash/Junk folders. */
export function isUnsupportedFolderRequest(call: { name: string; arguments?: Record<string, unknown> }): boolean {
  if (!MAIL_FOLDER_TOOLS.has(call.name)) return false;
  const mailbox = typeof call.arguments?.mailbox === 'string' ? call.arguments.mailbox.trim().toLowerCase() : '';
  const label = typeof call.arguments?.label === 'string' ? call.arguments.label.trim().toLowerCase() : '';
  return UNSUPPORTED_MAIL_FOLDERS.has(mailbox) || UNSUPPORTED_MAIL_FOLDERS.has(label);
}

/**
 * Determine whether a draft/write tool is permitted under the active turn's
 * untrusted-read state and explicit user write permissions.
 */
export function isWriteToolAllowed(toolName: string, perms: WritePermissions, hasUntrustedReadInTurn: boolean): boolean {
  if (!WRITE_DRAFT_TOOLS.has(toolName) || !hasUntrustedReadInTurn) return true;
  switch (toolName) {
    case 'create_note':
      return perms.allowNote;
    case 'prepare_event':
    case 'prepare_event_from_email':
      return perms.allowEvent;
    case 'prepare_meal':
    case 'prepare_meal_copy':
      return perms.allowMeal;
    case 'prepare_task':
      return perms.allowTask;
    default:
      return false;
  }
}

export type PolicyDecision = 'allow' | 'ask' | 'deny';

export interface PolicyCall {
  readonly name: string;
  readonly arguments: Record<string, unknown>;
}

export interface PolicyEvalContext {
  readonly latestUserText: string;
  readonly hasUntrustedReadInTurn: boolean;
}

export interface PolicyRule {
  readonly id: string;
  readonly tools?: ReadonlyArray<string> | RegExp;
  readonly decision: PolicyDecision;
  readonly reason?: string;
  readonly needsTurnContext?: boolean;
  readonly match?: (call: PolicyCall, ctx: PolicyEvalContext) => boolean;
}

export interface PolicyResult {
  readonly decision: PolicyDecision;
  readonly ruleId?: string;
  readonly reason?: string;
}

/** Return true when `rule.tools` applies to `toolName` (or is unconstrained). */
export function ruleMatchesToolName(rule: PolicyRule, toolName: string): boolean {
  if (!rule.tools) return true;
  if (Array.isArray(rule.tools)) return rule.tools.includes(toolName);
  if (rule.tools instanceof RegExp) return rule.tools.test(toolName);
  return true;
}

export const defaultBananaPolicyRules: ReadonlyArray<PolicyRule> = [
  {
    id: 'deny-unsupported-mail-folders',
    tools: [...MAIL_FOLDER_TOOLS],
    decision: 'deny',
    reason: UNSUPPORTED_MAIL_FOLDER_MESSAGE,
    match: (call) => isUnsupportedFolderRequest(call),
  },
  {
    id: 'deny-untrusted-write-drafts',
    tools: [...WRITE_DRAFT_TOOLS],
    decision: 'deny',
    needsTurnContext: true,
    reason: 'Write/draft actions require explicit user intent after reading untrusted content.',
    match: (call, ctx) =>
      WRITE_DRAFT_TOOLS.has(call.name) &&
      ctx.hasUntrustedReadInTurn &&
      !isWriteToolAllowed(call.name, writePermissions(ctx.latestUserText), true),
  },
];

/** Evaluate ordered declarative policy rules; first matching rule wins. */
export function evaluatePolicyRules(
  call: PolicyCall,
  ctx: PolicyEvalContext,
  rules: ReadonlyArray<PolicyRule> = defaultBananaPolicyRules,
): PolicyResult {
  for (const rule of rules) {
    if (!ruleMatchesToolName(rule, call.name)) continue;
    if (rule.match && !rule.match(call, ctx)) continue;
    return {
      decision: rule.decision,
      ruleId: rule.id,
      reason: rule.reason,
    };
  }
  return { decision: 'allow' };
}
