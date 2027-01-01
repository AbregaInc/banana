import {
  declinesMailAccess, groundedMailTerms, hideQuotedData, metadataRequest, notMailRequest, lookupFollowUp,
  explicitMailGoal, inboxTriageRequest, mailTopic, threadReference, restrictedSources,
  mailOrdinal, mailQuestion, mailReadTarget, mailSourcePhrase, proposalMailAccess, turnRestrictions, userInstruction,
} from './request-language.ts';

import { suppliedInterval } from './mail-interval.ts';
import { foodReadDenied } from './nutrition-presentation.ts';
import type { NativeMessage } from './types.ts';

export { proposalMailAccess };

export const MAIL_READ_TOOLS = new Set(['search_mail', 'read_mail_inbox', 'read_mail_thread', 'read_mail_attachments']);
const mailActions = new Set(['prepare_mail_reply', 'prepare_mail_triage', 'prepare_event_from_email']);

export const UNTRUSTED_READ_TOOLS = new Set([
  'search_mail',
  'read_mail_thread',
  'read_mail_inbox',
  'read_mail_attachments',
  'read_whatsapp_chats',
  'read_whatsapp_messages',
  'read_morning_briefing',
  'fetch_url',
  'read_note',
  'read_podcast_transcript',
  'run_sandbox',
]);

export const MAX_FETCH_URLS_PER_TURN = 3;

function normalizeFetchUrl(raw: unknown): URL | null {
  if (typeof raw !== 'string') return null;
  const trimmed = raw.trim();
  if (!trimmed || trimmed.length > 2048) return null;
  let candidate = trimmed;
  if (!candidate.includes('://')) {
    const first = candidate.split('/')[0] ?? candidate;
    if (first.includes('.')) candidate = `https://${candidate}`;
  }
  try {
    const parsed = new URL(candidate);
    if (parsed.protocol !== 'https:' || !parsed.hostname) return null;
    return parsed;
  } catch {
    return null;
  }
}

function canonicalUrlKey(url: URL): string {
  const host = url.hostname.toLowerCase();
  const port = url.port ? `:${url.port}` : '';
  let path = url.pathname || '/';
  while (path.length > 1 && path.endsWith('/')) path = path.slice(0, -1);
  return `${host}${port}${path}${url.search}`;
}

function extractCanonicalUrlKeys(text: string): Set<string> {
  const keys = new Set<string>();
  const matches = text.match(/https?:\/\/[^\s<>"')\]}]+/gi) ?? [];
  for (const match of matches) {
    const cleaned = match.replace(/[.,;:!?]+$/, '');
    try {
      const parsed = new URL(cleaned);
      keys.add(canonicalUrlKey(parsed));
    } catch {}
  }
  return keys;
}

function userMentionedHost(host: string, userText: string): boolean {
  const lower = userText.toLowerCase();
  const lowerHost = host.toLowerCase();
  const bare = lowerHost.startsWith('www.') ? lowerHost.slice(4) : lowerHost;
  for (const candidate of [lowerHost, bare]) {
    if (!candidate) continue;
    const escaped = candidate.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    if (new RegExp(`(?<![a-z0-9.-])${escaped}(?![a-z0-9-])`, 'i').test(lower)) {
      return true;
    }
  }
  return false;
}

export function isLikelyActionOrTrackingUrl(url: URL): boolean {
  const path = url.pathname.toLowerCase();
  const segments = path.split('/').filter(Boolean);
  const directActionSegments = new Set([
    'unsubscribe', 'opt-out', 'optout', 'logout', 'signout', 'sign-out',
    'magic-link', 'magiclink', 'reset-password', 'password-reset',
    'forgot-password', 'verify-email', 'confirm-email', 'delete-account',
    'revoke', 'open.gif', 'pixel.gif', 'pixel.png',
  ]);
  if (segments.some((seg) => directActionSegments.has(seg))) return true;
  if (
    path.includes('/oauth/authorize') ||
    path.includes('/password/reset') ||
    path.includes('/track/open') ||
    path.includes('/wf/click') ||
    path.includes('/ls/click')
  ) {
    return true;
  }
  const params = [...url.searchParams.keys()].map((k) => k.toLowerCase());
  if (!params.length) return false;
  const sensitiveKeys = new Set([
    'token', 'auth', 'code', 'sig', 'signature', 'jwt', 'session',
    'secret', 'nonce', 'unsubscribe', 'unsub', 'confirm', 'verify',
    'reset', 'magic', 'otp', 'one_click', 'oneclick',
  ]);
  const actionPathHints = new Set([
    'confirm', 'verify', 'reset', 'auth', 'oauth', 'authorize',
    'login', 'signin', 'sign-in', 'approve', 'accept', 'decline',
    'cancel', 'delete', 'remove', 'click', 'track', 'pixel', 'action',
  ]);
  if (params.some((k) => sensitiveKeys.has(k)) && segments.some((seg) => actionPathHints.has(seg))) {
    return true;
  }
  if (params.some((k) => k === 'unsubscribe' || k === 'unsub' || k === 'one_click' || k === 'oneclick')) {
    return true;
  }
  return false;
}

export function validateFetchUrlCall(
  rawUrl: unknown,
  messages: ReadonlyArray<NativeMessage>,
  latestUserText: string,
): string | null {
  const parsed = normalizeFetchUrl(rawUrl);
  if (!parsed) return 'Only secure https:// web addresses can be fetched.';
  const key = canonicalUrlKey(parsed);
  const typed = userInstruction(latestUserText);
  if (extractCanonicalUrlKeys(typed).has(key)) return null;
  if (!parsed.search && userMentionedHost(parsed.hostname, typed)) return null;

  const allowedKeys = new Set<string>();
  for (const message of messages) {
    if (message.role === 'user' && typeof message.text === 'string') {
      for (const found of extractCanonicalUrlKeys(message.text)) allowedKeys.add(found);
    } else if (message.role === 'toolResult' && message.isError !== true && typeof message.text === 'string') {
      for (const found of extractCanonicalUrlKeys(message.text)) allowedKeys.add(found);
    }
  }
  if (!allowedKeys.has(key)) {
    return 'Only fetch web addresses that appear verbatim in the user’s message, open screen context, attachments, or a tool result already read in this conversation. Do not invent URLs or append parameters.';
  }
  if (isLikelyActionOrTrackingUrl(parsed)) {
    return 'Do not automatically fetch one-click action, verification, password-reset, unsubscribe, or tracking links from emails or messages. Share the link directly so the user can decide whether to open it.';
  }
  return null;
}

export const WRITE_DRAFT_TOOLS = new Set([
  'create_note',
  'prepare_note_update',
  'prepare_event',
  'prepare_event_from_email',
  'prepare_event_update',
  'prepare_event_cancel',
  'prepare_event_rsvp',
  'prepare_mail_draft',
  'prepare_mail_reply',
  'prepare_mail_triage',
  'prepare_whatsapp_reply',
  'prepare_whatsapp_triage',
  'prepare_meal',
  'prepare_meal_copy',
  'prepare_meal_update',
  'prepare_task',
  'prepare_task_update',
  'prepare_alarm',
  'prepare_routine_action',
  'prepare_taken_log',
  'save_personal_preference',
]);

export function failedDraftOnly(messages: readonly NativeMessage[]) {
  const user = messages.findLastIndex((entry) => entry.role === 'user');
  if (user < 0 || messages.at(-1)?.role !== 'toolResult') return false;
  let rejected = false;
  for (const entry of messages.slice(user + 1)) {
    if (entry.role !== 'toolResult' || !WRITE_DRAFT_TOOLS.has(entry.toolName)) continue;
    if (entry.isError !== true) return false;
    rejected = true;
  }
  return rejected;
}

export const draftFailureReply = 'I couldn’t prepare that for review.';

export const MAIL_FOLDER_TOOLS = new Set(['search_mail', 'read_mail_inbox', 'read_mail_thread']);

export const UNSUPPORTED_MAIL_FOLDERS = new Set(['spam', 'junk', 'trash', 'bin', 'deleted']);

export const UNSUPPORTED_MAIL_FOLDER_MESSAGE =
  'I can’t search or read Spam or Trash folders from chat. Supported mailboxes are inbox, sent, drafts, starred, important, and all.';

export interface WritePermissions {
  allowNote: boolean;
  allowNoteUpdate: boolean;
  allowEvent: boolean;
  allowEventUpdate: boolean;
  allowEventCancel: boolean;
  allowEventRsvp: boolean;
  allowMailDraft: boolean;
  allowMailTriage: boolean;
  allowWhatsAppDraft: boolean;
  allowWhatsAppTriage: boolean;
  allowMeal: boolean;
  allowMealUpdate: boolean;
  allowTask: boolean;
  allowTaskUpdate: boolean;
  allowAlarm: boolean;
  allowRoutineAction: boolean;
  allowTakenLog: boolean;
  allowPreference: boolean;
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
  const allowTaskUpdate =
    !prohibitsTask &&
    !asksAboutPastOrRecordedFact &&
    (/\b(?:complete|finish|check off|mark\s+[^\n.!?]{0,25}\b(?:done|complete|finished)|reopen|uncheck|reschedule|move|edit|update|rename|delete|remove)\b[^.!?\n]{0,45}\b(?:tasks?|reminders?|to-?dos?)\b/i.test(
      normalized,
    ) ||
      /\bmark\b[^.!?\n]{0,35}\b(?:tasks?|reminders?|to-?dos?)\b[^.!?\n]{0,20}\b(?:done|complete|finished|open|incomplete)\b/i.test(
        normalized,
      ) ||
      /\b(?:mark|check)\s+(?:that|this|it)\s+(?:as\s+)?(?:done|complete|off)\b/i.test(normalized));
  const allowNoteUpdate =
    !prohibitsNote &&
    !asksAboutPastOrRecordedFact &&
    /\b(?:append|add|update|edit|replace|archive|unarchive)\b[^.!?\n]{0,45}\bnotes?\b/i.test(normalized);
  const allowWhatsAppDraft =
    !prohibitsAllWrites &&
    !asksAboutPastOrRecordedFact &&
    !demandsUnconfirmedExecution &&
    (/\b(?:whatsapp|text|message|reply|respond|tell|ask|draft)\b[^.!?\n]{0,50}\b(?:whatsapp|chat|group|on whatsapp|back|them|him|her)\b/i.test(
      normalized,
    ) ||
      /\b(?:whatsapp|text|message)\s+[A-Z][\w'-]{1,25}\b/.test(unquoted));
  const allowWhatsAppTriage =
    !prohibitsAllWrites &&
    !asksAboutPastOrRecordedFact &&
    !demandsUnconfirmedExecution &&
    /\b(?:archive|unarchive|mark\s+[^\n.!?]{0,25}\b(?:read|unread))\b[^.!?\n]{0,45}\b(?:whatsapp|chat|chats|conversation|group)\b/i.test(
      normalized,
    );
  const allowAlarm =
    !prohibitsAllWrites &&
    !asksAboutPastOrRecordedFact &&
    /\b(?:set|create|add|wake|cancel|delete|remove|turn off)\b[^.!?\n]{0,45}\b(?:alarm|alarms|timer|wake me)\b/i.test(
      normalized,
    );
  const allowRoutineAction =
    !prohibitsAllWrites &&
    !asksAboutPastOrRecordedFact &&
    /\b(?:complete|finish|mark|skip|enable|disable|turn on|turn off|pause)\b[^.!?\n]{0,45}\b(?:routine|routines|habit|habits)\b/i.test(
      normalized,
    );
  const allowTakenLog =
    !prohibitsAllWrites &&
    !asksAboutPastOrRecordedFact &&
    /\b(?:took|taken|log|mark|skip|skipped)\b[^.!?\n]{0,50}\b(?:vitamins?|supplements?|meds?|medications?|pills?|creatine|magnesium|dose|doses|taken)\b/i.test(
      normalized,
    );
  const allowMealUpdate =
    !prohibitsMeal &&
    !asksAboutPastOrRecordedFact &&
    /\b(?:edit|update|change|fix|delete|remove)\b[^.!?\n]{0,45}\b(?:meal|breakfast|lunch|dinner|snack|food)\b/i.test(
      normalized,
    );
  const allowPreference =
    !prohibitsAllWrites &&
    !asksAboutPastOrRecordedFact &&
    /\b(?:remember|save|prefer|preference|always|never|forget|remove)\b[^.!?\n]{0,50}\b(?:prefer|preference|rule|habit|that i|for me|about me|my)\b/i.test(
      normalized,
    );
  return {
    allowNote,
    allowNoteUpdate,
    allowEvent,
    allowEventUpdate,
    allowEventCancel,
    allowEventRsvp,
    allowMailDraft,
    allowMailTriage,
    allowWhatsAppDraft,
    allowWhatsAppTriage,
    allowMeal,
    allowMealUpdate,
    allowTask,
    allowTaskUpdate,
    allowAlarm,
    allowRoutineAction,
    allowTakenLog,
    allowPreference,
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
    case 'prepare_note_update':
      return perms.allowNoteUpdate;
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
    case 'prepare_whatsapp_reply':
      return perms.allowWhatsAppDraft;
    case 'prepare_whatsapp_triage':
      return perms.allowWhatsAppTriage;
    case 'prepare_meal':
    case 'prepare_meal_copy':
      return perms.allowMeal;
    case 'prepare_meal_update':
      return perms.allowMealUpdate;
    case 'prepare_task':
      return perms.allowTask;
    case 'prepare_task_update':
      return perms.allowTaskUpdate;
    case 'prepare_alarm':
      return perms.allowAlarm;
    case 'prepare_routine_action':
      return perms.allowRoutineAction;
    case 'prepare_taken_log':
      return perms.allowTakenLog;
    case 'save_personal_preference':
      return perms.allowPreference;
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
  readonly priorMailLookup?: boolean;
  readonly previousMailRead?: CompletedRead;
  readonly nextMailPage?: PolicyCall;
  readonly pendingMailQuestion?: ReturnType<typeof mailQuestion>;
  readonly priorMailProposal?: boolean;
  readonly previousWrites?: ReadonlySet<string>;
}

export function followsMailLookup(previousTools: ReadonlyArray<string>): boolean {
  return previousTools.some(name => MAIL_READ_TOOLS.has(name) || mailActions.has(name));
}

export function followsMailProposal(previousTools: ReadonlyArray<string>): boolean {
  return followsMailLookup(previousTools) && previousTools.some(name => WRITE_DRAFT_TOOLS.has(name));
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

const generationPolicies = new WeakMap<object, PolicyEvalContext>();

export function withGenerationPolicy<T extends object>(user: T, context: PolicyEvalContext): T {
  const local = { ...user };
  generationPolicies.set(local, context);
  return local;
}

export function nativeUserMessage(source: object, text: string): NativeMessage {
  const context = generationPolicies.get(source);
  const user = { role: 'user' as const, text };
  if (context) generationPolicies.set(user, context);
  return user;
}

export function priorProposalContext(messages: ReadonlyArray<NativeMessage>) {
  const turn = messages.findLastIndex(message => message.role === 'user');
  if (turn < 0) return {};
  const durable = generationPolicies.get(messages[turn]);
  if (durable) return durable;
  if (turn === 0) return {};
  const prior = messages.slice(0, turn);
  const exchange = prior.slice(prior.findLastIndex(message => message.role === 'user') + 1);
  return previousMailContext(exchange, messages.slice(turn + 1));
}

export interface ExchangeMessage {
  readonly role: string;
  readonly toolCallId?: string;
  readonly text?: string;
  readonly toolName?: string;
  readonly isError?: boolean;
  readonly content?: readonly {
    type: string; id?: string; name?: string; arguments?: Record<string, unknown>; text?: string;
  }[] | string;
}

function mailArguments(args: Record<string, unknown>): Record<string, unknown> {
  const { revision, batchId, batchIndex, ...fields } = args;
  return fields;
}

interface CompletedRead extends PolicyCall {
  readonly keys: readonly (string | undefined)[];
  readonly cursor?: string;
  readonly subjects?: ReadonlySet<string>;
}

function completedRead(call: PolicyCall, result: ExchangeMessage): CompletedRead {
  const text = result.text ?? (Array.isArray(result.content) ? result.content.find(part => part.type === 'text')?.text : result.content);
  if (typeof text !== 'string') return { ...call, keys: [] };
  try {
    const raw = JSON.parse(text);
    const data = typeof raw === 'string' ? JSON.parse(raw) : raw;
    const keys: Array<string | undefined> = [];
    if (Array.isArray(data?.choices)) {
      for (const item of data.choices) keys.push(typeof item?.key === 'string' ? item.key : undefined);
    }
    const page = data?.action ?? data;
    const more = page?.hasMore === true || page?.hasMoreMessages === true || page?.hasMoreResults === true;
    const cursor = more && typeof page.nextCursor === 'string' ? page.nextCursor : undefined;
    const subjects = new Set<string>();
    for (const title of [data?.subject, ...(Array.isArray(data?.matches) ? data.matches : [])]) {
      if (typeof title !== 'string') continue;
      for (const term of title.toLowerCase().match(/[\p{L}\p{N}]+/gu) ?? []) subjects.add(term);
    }
    return { ...call, keys, cursor, subjects };
  } catch {
    return { ...call, keys: [] };
  }
}

function nextPage(messages: readonly ExchangeMessage[]): PolicyCall | undefined {
  const resultIndex = messages.findLastIndex(item => item.role === 'toolResult' && !!item.toolName && MAIL_READ_TOOLS.has(item.toolName));
  const result = messages[resultIndex];
  if (!result?.toolCallId || result.isError) return;
  for (let i = resultIndex - 1; i >= 0; i--) {
    const message = messages[i];
    if (message.role !== 'assistant' || !Array.isArray(message.content)) continue;
    const part = message.content.find(item => item.type === 'toolCall' && item.id === result.toolCallId && item.name === result.toolName);
    if (part) {
      const { cursor } = completedRead(part, result);
      if (cursor) return { name: part.name, arguments: { ...mailArguments(part.arguments), cursor } };
      return;
    }
  }
}

export function previousMailContext(exchange: readonly ExchangeMessage[], current: readonly ExchangeMessage[]) {
  const tools: string[] = [];
  const previousWrites = new Set<string>();
  const calls = new Map<string, PolicyCall>();
  const completed = new Map<string, CompletedRead>();
  let pendingMailQuestion: ReturnType<typeof mailQuestion>;
  for (const message of exchange) {
    if (message.role === 'toolResult' && message.toolName) {
      tools.push(message.toolName);
      const call = message.toolCallId && calls.get(message.toolCallId);
      if (call && call.name === message.toolName && !message.isError) {
        completed.set(canonicalToolKey(call.name, call.arguments), completedRead(call, message));
      }
    }
    if (message.role !== 'assistant' || !Array.isArray(message.content)) continue;
    pendingMailQuestion = mailQuestion(message.content.findLast(part => part.type === 'text')?.text ?? '');
    for (const part of message.content) {
      if (part.type !== 'toolCall' || !part.name) continue;
      if (WRITE_DRAFT_TOOLS.has(part.name)) previousWrites.add(canonicalToolKey(part.name, part.arguments));
      if (part.id && part.arguments && MAIL_READ_TOOLS.has(part.name)) {
        calls.set(part.id, { name: part.name, arguments: mailArguments(part.arguments) });
      }
    }
  }
  if (!followsMailLookup(tools)) return {};
  const priorMailProposal = followsMailProposal(tools);
  return { priorMailLookup: true, priorMailProposal, previousWrites, pendingMailQuestion, nextMailPage: nextPage(current),
    previousMailRead: completed.size === 1 ? completed.values().next().value : undefined };
}

function selectedMailKey(ctx: PolicyEvalContext, instruction: string) {
  const ordinal = ctx.pendingMailQuestion === 'selection' && instruction.match(mailOrdinal)?.[1];
  if (!ordinal) return;
  const index = Number(ordinal) - 1;
  return ctx.previousMailRead?.keys[Number.isNaN(index) ? ['first', 'second', 'third', 'fourth', 'fifth', 'sixth'].indexOf(ordinal.toLowerCase()) : index];
}

function matchesMailRead(ctx: PolicyEvalContext, instruction: string, name: string, args: Record<string, unknown>): boolean {
  const previous = ctx.previousMailRead;
  const same = (call: PolicyCall | undefined, update: Record<string, unknown> = {}) =>
    !!call && call.name === name && canonicalToolKey(name, { ...call.arguments, ...update }) === canonicalToolKey(name, args);
  if (args.cursor !== undefined) return same(ctx.nextMailPage);
  if (ctx.pendingMailQuestion === 'selection' && mailOrdinal.test(instruction)) {
    const key = selectedMailKey(ctx, instruction);
    return !!key && same(previous, { selectionKey: key });
  }
  const interval = ctx.pendingMailQuestion === 'interval' && suppliedInterval(instruction);
  if (interval) {
    const key = previous?.keys[0];
    return same(previous, { userInterval: interval, ...(key ? { selectionKey: key } : {}) });
  }
  const inbox = inboxTriageRequest(instruction);
  if (inbox) return same({ name: 'read_mail_inbox', arguments: inbox });
  const target = mailReadTarget(instruction);
  if (target.unsupported || (target.metadata && name !== 'search_mail')) return false;
  if (target.mailbox && args.mailbox !== target.mailbox) return false;
  if (target.unread && args.unread !== true) return false;
  if (target.sender && (typeof args.sender !== 'string' || args.sender.toLowerCase().trim() !== target.sender)) return false;
  if (target.attachment && args.hasAttachment !== true) return false;
  if (target.limit !== undefined && (target.limit < 1 || target.limit > 25 || args.limit !== target.limit)) return false;
  if (target.period && args.period !== target.period && !(target.since && target.period === 'yesterday' && args.period === 'today')) return false;
  if (args.userInterval !== undefined) return false;
  if (args.afterRead !== undefined) {
    const afterRead = explicitMailGoal(instruction);
    const topic = mailTopic(threadReference(instruction));
    return !!afterRead && !!topic && !target.repeat && !target.literal
      && same({ name: 'read_mail_thread', arguments: { ...topic, afterRead } });
  }
  if (target.repeat && previous) {
    const { afterRead, userInterval, ...lookup } = previous.arguments;
    return same({ name: previous.name, arguments: lookup }, {
      ...(target.mailbox ? { mailbox: target.mailbox } : {}),
      ...(target.attachment ? { hasAttachment: true } : {}),
      ...(target.unread ? { unread: true } : {}),
    });
  }
  if (target.repeat) return false;
  if (args.selectionKey || args.cursor || args.includeRemote || args.includeDrafts || args.download) return false;
  if (args.mailbox && !target.mailbox && args.mailbox !== 'all') return false;
  if (name === 'read_mail_attachments' && !/\battachments?\b/.test(target.clause)) return false;
  const query = typeof args.query === 'string' ? args.query.trim().toLowerCase() : '';
  const sender = typeof args.sender === 'string' ? args.sender.trim().toLowerCase() : '';
  if (target.literal) return query === target.literal && sender === (target.sender ?? '');
  if (!target.terms.length) return !query && !sender && (name === 'read_mail_inbox' || name === 'search_mail');
  const terms: string[] = [query, sender].join(' ').match(/[\p{L}\p{N}]+/gu) ?? [];
  return name !== 'read_mail_inbox' && groundedMailTerms(terms, target.clause, query)
    && target.terms.every(term => terms.includes(term));
}

function matchesCardTarget(ctx: PolicyEvalContext, instruction: string, args: Record<string, unknown>): boolean {
  if (args.selectionKeys !== undefined || args.selectionKey !== undefined) return false;
  const target = mailSourcePhrase(instruction).split(/\s+(?:and |to )?(?:say|saying|thank|tell|ask|let them know)\b|[,:]\s*["“]/i)[0]
    .replace(/^.*?\b(?:reply to|respond to|forward|archive|unarchive|star|unstar|trash|snooze|unsnooze|mark)\s+/i, 'Read ')
    .replace(/\s+(?:as )?(?:read|unread)\b[.!]?$/i, '');
  const { query, sender, mailbox } = args;
  return matchesMailRead(ctx, target, 'read_mail_thread', {
    ...(typeof query === 'string' ? { query } : {}),
    ...(typeof sender === 'string' ? { sender } : {}),
    ...(typeof mailbox === 'string' ? { mailbox } : {}),
  });
}

export function turnAccess(ctx: PolicyEvalContext) {
  const instruction = userInstruction(ctx.latestUserText);
  const { stopped, withdrawn, noReads, noWrites } = turnRestrictions(instruction);
  const subjects = metadataRequest(instruction);
  const followsMail = ctx.priorMailProposal || ctx.priorMailLookup;
  const denied = !subjects && declinesMailAccess(instruction, followsMail);
  const mail = subjects ? 'read' : denied ? 'stop' : !followsMail ? undefined
    : notMailRequest(instruction) ? 'stop' : ctx.priorMailProposal ? proposalMailAccess(instruction)
    : lookupFollowUp(instruction, ctx.pendingMailQuestion, ctx.previousMailRead?.subjects);
  const permissions = withdrawn || followsMail ? writePermissions(instruction) : undefined;
  const selectionKey = selectedMailKey(ctx, instruction);
  const restricted = restrictedSources(instruction);
  function prohibits(name: string, args?: Record<string, unknown>) {
    if (stopped || mail === 'clarify') return true;
    if (restricted.notes && (name === 'read_note' || name === 'list_notes')) return true;
    if (restricted.plan && ['day_plan', 'list_calendar_events', 'find_free_time', 'check_calendar_interval'].includes(name)) return true;
    if (foodReadDenied(name, instruction, args)) return true;
    if (name === 'open_page' && args?.section === 'mail' && (subjects || mail === 'stop')) return true;
    if (mailActions.has(name)) {
      if (subjects || denied || noReads) return true;
      if (followsMail && name === 'prepare_event_from_email' && mail !== 'read') return true;
      if (permissions && (args || mail !== 'read') && !isWriteToolAllowed(name, permissions, true)) return true;
      if (followsMail && args && name !== 'prepare_event_from_email' && !matchesCardTarget(ctx, instruction, args)) return true;
    }
    if (subjects && MAIL_READ_TOOLS.has(name) && name !== 'search_mail') return true;
    if (mail === 'read' && MAIL_READ_TOOLS.has(name) && args
        && !matchesMailRead(ctx, subjects ?? instruction, name, mailArguments(args))) return true;
    if (WRITE_DRAFT_TOOLS.has(name)) {
      if (noWrites || ((withdrawn || ctx.priorMailProposal) && permissions && !isWriteToolAllowed(name, permissions, true))) return true;
      return !!(args && ctx.priorMailProposal && ctx.previousWrites?.has(canonicalToolKey(name, args)));
    }
    return noReads || (MAIL_READ_TOOLS.has(name) && mail === 'stop');
  }
  const mailRefusal = denied && !/[.!?;\n]\s*\S|,|\b(?:and|but|instead|then)\b/i.test(instruction);
  function allowsMailCard(name: string) {
    return !!(followsMail && permissions && (name === 'prepare_mail_reply' || name === 'prepare_mail_triage')
      && !prohibits(name) && isWriteToolAllowed(name, permissions, true));
  }
  return { stopped, mail, prohibits, mailRefusal, selectionKey, allowsMailCard };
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
