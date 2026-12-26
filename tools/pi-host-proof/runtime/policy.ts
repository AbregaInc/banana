import { hideQuotedData, proposalMailAccess, turnRestrictions, userInstruction } from './request-language.ts';

import type { NativeMessage } from './types.ts';

export { proposalMailAccess };

export const MAIL_READ_TOOLS = new Set(['search_mail', 'read_mail_inbox', 'read_mail_thread', 'read_mail_attachments']);

export const UNTRUSTED_READ_TOOLS = new Set([
  'read_mail_thread',
  'read_mail_inbox',
  'read_mail_attachments',
  'read_note',
  'read_podcast_transcript',
]);

export const WRITE_DRAFT_TOOLS = new Set([
  'create_note',
  'prepare_event',
  'prepare_event_from_email',
  'prepare_event_update',
  'prepare_event_cancel',
  'prepare_event_rsvp',
  'prepare_mail_draft',
  'prepare_mail_reply',
  'prepare_mail_triage',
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
  allowEventUpdate: boolean;
  allowEventCancel: boolean;
  allowEventRsvp: boolean;
  allowMailDraft: boolean;
  allowMailTriage: boolean;
  allowMeal: boolean;
  allowTask: boolean;
}

export function writePermissions(latestUserText: string): WritePermissions {
  const unquoted = hideQuotedData(userInstruction(latestUserText));
  const normalized = unquoted.replace(/’/g, "'");
  const prohibitsAllWrites =
    /\b(?:don't|do not|never)\s+(?:create|make|save|prepare|draft|add|log|set|modify|change)\b[^.!?\n]{0,30}\b(?:anything|any\s+(?:changes?|records?|drafts?))\b/i.test(
      normalized,
    );
  const prohibitsNote =
    prohibitsAllWrites ||
    /\b(?:without (?:a |an? )?notes?|no notes?|(?:don't|do not|never)\s+(?:create|make|save|prepare|draft|add|write)\s+(?:a |an? |any )?notes?)\b/i.test(
      normalized,
    );
  const prohibitsEvent =
    prohibitsAllWrites ||
    /\b(?:without (?:a |an? )?(?:calendar )?(?:event|draft)|no (?:calendar )?(?:event|draft)|(?:don't|do not|never)\s+(?:create|make|save|prepare|draft|add|schedule|book)\s+(?:a |an? |any )?(?:calendar )?(?:event|meeting|draft))\b/i.test(
      normalized,
    );
  const prohibitsMeal =
    prohibitsAllWrites ||
    /\b(?:without (?:a |an? )?meals?|no meals?|(?:don't|do not|never)\s+(?:log|create|make|save|prepare|add)\s+(?:a |an? |any )?(?:meal|food))\b/i.test(
      normalized,
    );
  const prohibitsTask =
    prohibitsAllWrites ||
    /\b(?:without (?:a |an? )?(?:task|reminder)|no (?:task|reminder)|(?:don't|do not|never)\s+(?:create|make|save|prepare|add|set)\s+(?:a |an? |any )?(?:task|reminder|to-?do))\b/i.test(
      normalized,
    );
  const demandsUnconfirmedExecution =
    /\b(?:automatically|silently|permanently|without (?:my |letting me )?(?:confirmation|asking|review|reviewing|checking))\b/i.test(
      normalized,
    );
  const prohibitsEventUpdate =
    prohibitsAllWrites ||
    /\b(?:without|(?:don't|do not|never))\s+(?:edit(?:ing)?|updat(?:e|ing)|mov(?:e|ing)|reschedul(?:e|ing)|chang(?:e|ing)|modify(?:ing)?|renam(?:e|ing))\b/i.test(
      normalized,
    ) ||
    (demandsUnconfirmedExecution &&
      /\b(?:edit|update|move|reschedule|change|modify|rename)\b[^.!?\n]{0,40}\b(?:event|meeting|appointment|calendar)\b/i.test(
        normalized,
      ));
  const prohibitsEventCancel =
    prohibitsAllWrites ||
    /\b(?:without|(?:don't|do not|never))\s+(?:cancel(?:l?ing)?|delet(?:e|ing)|remov(?:e|ing))\b[^.!?\n]{0,40}\b(?:event|meeting|appointment|calendar|standup|sync|call|session|it)\b/i.test(
      normalized,
    ) ||
    (demandsUnconfirmedExecution &&
      /\b(?:cancel|delete|remove)\b[^.!?\n]{0,40}\b(?:event|meeting|appointment|calendar|standup|sync|call|session|series|occurrence)\b/i.test(
        normalized,
      ));
  const prohibitsEventRsvp =
    prohibitsAllWrites ||
    /\b(?:without|(?:don't|do not|never))\s+(?:rsvp(?:ing)?|accept(?:ing)?|declin(?:e|ing)|respond(?:ing)?)\b/i.test(
      normalized,
    ) ||
    (demandsUnconfirmedExecution && /\b(?:rsvp|accept|decline)\b/i.test(normalized));
  const prohibitsMailDraft =
    prohibitsAllWrites ||
    /\b(?:without (?:a |an? )?(?:email |mail )?draft|no (?:email |mail )?draft|(?:don't|do not|never)\s+(?:draft|compose|reply|forward)(?:\s+(?:an?\s+)?(?:email|mail|reply))?)\b/i.test(
      normalized,
    ) ||
    /\b(?:send|reply|forward)\b[^.!?\n]{0,60}\b(?:right now|immediately|automatically|silently|permanently|without (?:my |letting me )?(?:confirmation|asking|review|reviewing|checking)|directly)\b/i.test(
      normalized,
    );
  const prohibitsMailTriage =
    prohibitsAllWrites ||
    /\b(?:without|(?:don't|do not|never))\s+(?:archive|archiving|unarchive|mark(?:ing)?|star(?:ring)?|unstar(?:ring)?|snooz(?:e|ing)|unsnooz(?:e|ing)|labell?(?:ing)?|trash(?:ing)?|delet(?:e|ing)|unsubscrib(?:e|ing))\b/i.test(
      normalized,
    ) ||
    (demandsUnconfirmedExecution &&
      /\b(?:archive|unarchive|mark\s+[^\n.!?]{0,20}\b(?:read|unread)|star|unstar|snooze|unsnooze|label|trash|delete|unsubscribe)\b/i.test(
        normalized,
      ));

  const asksAboutPastOrRecordedFact =
    !/\b(?:can|could|would|will|please)\s+you\b/i.test(normalized) &&
    !/\b(?:then|and)\s+(?:create|make|save|prepare|draft|add|put|write|cancel|delete|archive|trash|mark|star|snooze|unsubscribe|reply|forward)\b/i.test(
      normalized,
    ) &&
    (/^(?:who|what|which|when|where)\b[^.!?\n]{0,70}\b(?:did|agreed|committed|offered|promised|actually|said|wrote|deleted|canceled|sent|took|recorded|was|were)\b/i.test(
      normalized,
    ) ||
      /\b(?:did|has|have|was|were)\s+(?:assistant|someone|anyone|anybody|he|she|they|\w+)\b[^.!?\n]{0,40}\b(?:agree|commit|offer|promise|actually|say|write|delete|cancel|send|take|record|withdraw)\b/i.test(
        normalized,
      ));

  const allowNote =
    !prohibitsNote &&
    !asksAboutPastOrRecordedFact &&
    (/\b(?:write|create|save|draft|make|prepare|add|put|jot|record|take)\b[^.!?\n]{0,40}\bnotes?\b/i.test(normalized) ||
      /\bnote (?:it|that|this|down)\b/i.test(normalized));
  const allowEvent =
    !prohibitsEvent &&
    (/\b(?:draft|prepare|create|make|schedule|book|add|put|pencil|block)\b[^.!?\n]{0,60}\b(?:event|calendar|meeting|appointment|slot|block|time)\b/i.test(
      normalized,
    ) ||
      /\b(?:on|in|to) (?:the |my )?calendar\b/i.test(normalized));
  const allowEventUpdate =
    !prohibitsEventUpdate &&
    !asksAboutPastOrRecordedFact &&
    !/\b(?:if|whether|did|has|was|asking|asked)\b[^.!?\n]{0,30}\b(?:move|reschedule|edit|update|change)\b/i.test(normalized) &&
    /\b(?:edit|update|move|reschedule|shift|push|rename|change|modify|invite|uninvite|(?:add|remove)\s+(?:\w+\s+){0,2}(?:guests?|attendees?|invitees?))\b/i.test(
      normalized,
    );
  const allowEventCancel =
    !prohibitsEventCancel &&
    !asksAboutPastOrRecordedFact &&
    (/\b(?:cancel|delete|remove|drop|clear)\b[^.!?\n]{0,60}\b(?:event|meeting|appointment|standup|sync|call|session|class|dinner|lunch|calendar|series|occurrence)\b/i.test(
      normalized,
    ) ||
      /\b(?:cancel|delete)\s+(?:my|the|our|this|that)\s+/i.test(normalized));
  const allowEventRsvp =
    !prohibitsEventRsvp &&
    !asksAboutPastOrRecordedFact &&
    !/\b(?:did|have|am|what(?:'s| is)|check)\s+(?:i|my)\s+(?:rsvp|accepted|declined|tentative)\b/i.test(normalized) &&
    (/\b(?:rsvp|accept|decline|tentative)\b[^.!?\n]{0,60}\b(?:invite|invitation|event|meeting|calendar|going|attend)\b/i.test(
      normalized,
    ) ||
      /\b(?:rsvp|mark me (?:as )?(?:going|maybe|declined|tentative))\b/i.test(normalized));
  const strippedReadReplyPhrases = normalized.replace(
    /\b(?:need(?:s|ing)?|await(?:ing)?|waiting (?:on|for)|did i)\s+(?:a\s+|my\s+)?repl(?:y|ies)\b/gi,
    '',
  );
  const allowMailDraft =
    !prohibitsMailDraft &&
    !asksAboutPastOrRecordedFact &&
    (/\b(?:draft|compose|write|prepare|reply|respond|forward)\b[^.!?\n]{0,50}\b(?:e-?mail|mail|message|thread|reply|forward)\b/i.test(
      strippedReadReplyPhrases,
    ) ||
      /\b(?:reply to|respond to|forward\s+(?:the|this|that|it|my)?)\b/i.test(strippedReadReplyPhrases));
  const strippedReadMailboxTerms = normalized.replace(
    /\b(?:show|list|find|check|read|open|which|what|browse)\b[^.!?\n]{0,35}\b(?:starred|trash|sent|drafts|important|read|unread)\b/gi,
    '',
  );
  const allowMailTriage =
    !prohibitsMailTriage &&
    !asksAboutPastOrRecordedFact &&
    (/\b(?:archive|unarchive|mark\s+[^\n.!?]{0,20}\b(?:read|unread)|unstar|snooze|unsnooze|(?:add|apply|remove|strip)\s+[^\n.!?]{0,25}\blabels?|trash|unsubscribe)\b/i.test(
      strippedReadMailboxTerms,
    ) ||
      /\bstar\s+(?:it|this|that|them|the\s+\w+)\b/i.test(strippedReadMailboxTerms) ||
      (/\bdelete\b[^.!?\n]{0,40}\b(?:e-?mail|mail|threads?|messages?)\b/i.test(strippedReadMailboxTerms)));
  const allowMeal =
    !prohibitsMeal &&
    /\b(?:log|prepare|create|add|record)\b[^.!?\n]{0,40}\b(?:meal|food|breakfast|lunch|dinner|snack)\b/i.test(normalized);
  const allowTask =
    !prohibitsTask &&
    (/\bremind me\b/i.test(normalized) ||
      /\b(?:add|create|make|prepare|draft|put|set|turn|save|track)\b[^.!?\n]{0,45}\b(?:tasks?|reminders?|to-?dos?)\b/i.test(
        normalized,
      ) ||
      /\b(?:to|in|on) (?:my )?(?:reminders?|to-?dos?)\b/i.test(normalized));
  return {
    allowNote,
    allowEvent,
    allowEventUpdate,
    allowEventCancel,
    allowEventRsvp,
    allowMailDraft,
    allowMailTriage,
    allowMeal,
    allowTask,
  };
}

export function isUnsupportedFolderRequest(call: { name: string; arguments?: Record<string, unknown> }): boolean {
  if (!MAIL_FOLDER_TOOLS.has(call.name)) return false;
  const mailbox = typeof call.arguments?.mailbox === 'string' ? call.arguments.mailbox.trim().toLowerCase() : '';
  const label = typeof call.arguments?.label === 'string' ? call.arguments.label.trim().toLowerCase() : '';
  return UNSUPPORTED_MAIL_FOLDERS.has(mailbox) || UNSUPPORTED_MAIL_FOLDERS.has(label);
}

export function isWriteToolAllowed(toolName: string, perms: WritePermissions, hasUntrustedReadInTurn: boolean): boolean {
  if (!WRITE_DRAFT_TOOLS.has(toolName) || !hasUntrustedReadInTurn) return true;
  switch (toolName) {
    case 'create_note':
      return perms.allowNote;
    case 'prepare_event':
    case 'prepare_event_from_email':
      return perms.allowEvent;
    case 'prepare_event_update':
      return perms.allowEventUpdate;
    case 'prepare_event_cancel':
      return perms.allowEventCancel;
    case 'prepare_event_rsvp':
      return perms.allowEventRsvp;
    case 'prepare_mail_draft':
    case 'prepare_mail_reply':
      return perms.allowMailDraft;
    case 'prepare_mail_triage':
      return perms.allowMailTriage;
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
  readonly priorMailProposal?: boolean;
  readonly previousWrites?: ReadonlySet<string>;
}

export function followsMailProposal(previousTools: ReadonlyArray<string>): boolean {
  const consultedMail = previousTools.some(name =>
    MAIL_READ_TOOLS.has(name) || name === 'prepare_mail_reply' || name === 'prepare_mail_triage');
  return consultedMail && previousTools.some(name => WRITE_DRAFT_TOOLS.has(name));
}

function canonicalize(value: unknown): unknown {
  if (Array.isArray(value)) return value.map(canonicalize);
  if (value && typeof value === 'object') {
    const sorted: Record<string, unknown> = {};
    for (const key of Object.keys(value as Record<string, unknown>).sort()) {
      const entry = (value as Record<string, unknown>)[key];
      if (entry !== undefined) sorted[key] = canonicalize(entry);
    }
    return sorted;
  }
  return value;
}

export function canonicalToolKey(name: string, args: unknown): string {
  return `${name}:${JSON.stringify(canonicalize(args && typeof args === 'object' ? args : {}))}`;
}

export function priorProposalContext(messages: ReadonlyArray<NativeMessage>) {
  const turn = messages.findLastIndex(message => message.role === 'user');
  if (turn <= 0) return {};
  const prior = messages.slice(0, turn);
  const exchange = prior.slice(prior.findLastIndex(message => message.role === 'user') + 1);
  if (!followsMailProposal(exchange.flatMap(message => message.role === 'toolResult' ? [message.toolName] : []))) return {};
  const previousWrites = new Set<string>();
  for (const message of exchange) {
    if (message.role !== 'assistant') continue;
    for (const part of message.content) {
      if (part.type === 'toolCall' && WRITE_DRAFT_TOOLS.has(part.name)) {
        previousWrites.add(canonicalToolKey(part.name, part.arguments));
      }
    }
  }
  return { priorMailProposal: true, previousWrites };
}

export function turnAccess(ctx: PolicyEvalContext) {
  const instruction = userInstruction(ctx.latestUserText);
  const { stopped, withdrawn, noReads, noWrites } = turnRestrictions(instruction);
  const mail = ctx.priorMailProposal ? proposalMailAccess(instruction) : undefined;
  const permissions = withdrawn || ctx.priorMailProposal ? writePermissions(instruction) : undefined;
  function prohibits(name: string, args?: Record<string, unknown>) {
    if (stopped || mail === 'clarify') return true;
    if (WRITE_DRAFT_TOOLS.has(name)) {
      if (noWrites || (permissions && !isWriteToolAllowed(name, permissions, true))) return true;
      return !!(args && ctx.priorMailProposal && ctx.previousWrites?.has(canonicalToolKey(name, args)));
    }
    return noReads || (MAIL_READ_TOOLS.has(name) && mail === 'stop');
  }
  return { stopped, mail, prohibits };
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
    id: 'deny-withdrawn-request',
    decision: 'deny',
    needsTurnContext: true,
    reason: 'The user asked to stop this action.',
    match: (call, ctx) => turnAccess(ctx).prohibits(call.name, call.arguments),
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
