import { suppliedInterval, timeQuestion } from './mail-interval.ts';

const quoted = /"(?:\\.|[^"\\])*"|“[^”]*”/g;
export const mailOrdinal = /^(?:the |option |number |#)?(first|second|third|fourth|fifth|sixth|[1-6])(?: one| thread| message| email)?[.!]?$/i;

export function hideQuotedData(value: string): string {
  return value.replace(quoted, '[quoted text]');
}

export function groundedMailTerms(terms: string[], reference: string, rawQuery?: string): boolean {
  const tokens = (value: string) => {
    const out = new Set(value.toLowerCase().match(/[\p{L}\p{N}]+/gu) ?? []);
    for (const chunk of value.toLowerCase().match(/[\p{L}\p{N}]+(?:[()-][\p{L}\p{N}]+)+/gu) ?? []) {
      const collapsed = chunk.replace(/[^a-z0-9\p{L}\p{N}]+/gu, '');
      if (collapsed) out.add(collapsed);
    }
    return out;
  };
  const all = tokens(reference);
  const unquoted = tokens(hideQuotedData(reference));
  const hasExplicitOr = typeof rawQuery === 'string' && /\sOR\s/.test(rawQuery);
  const contentTerms = hasExplicitOr ? terms.filter((t) => t !== 'or') : terms;
  return (
    contentTerms.length > 0 &&
    contentTerms.every((term) => {
      if (all.has(term)) return true;
      if (!/^[a-z]{3,}$/.test(term)) return false;
      const suffix = /(?:s|x|z|ch|sh)$/.test(term) ? 'es' : 's';
      return unquoted.has(term + suffix);
    })
  );
}

export function userInstruction(value: string): string {
  return value
    .replace(
      /\n\n(?:Selected (?:meeting note id: [0-9a-f-]{36}\b|calendar event: ")|Currently open (?:email|WhatsApp chat) in Banana:|Attached files:\n)[\s\S]*$/i,
      '',
    )
    .trim();
}

const stopInstruction = /^(?:stop(?: now| here| that| this| working)?|never ?mind|nvm|forget (?:it|that)|(?:cancel|drop)(?: (?:it|that|this|(?:the|that|this|my) request))?|(?:let's )?leave (?:it|that|this) (?:there|alone)|(?:that is|that's) (?:all|enough)|(?:do not|don't) (?:continue|proceed|do anything(?: else| more)?|take (?:any )?(?:further |more )?actions?)|(?:leave|keep) (?:it|that|this) (?:cancelled|canceled|dismissed))$/;
const dismissedAction = /^i (?:already )?(?:dismissed|rejected|cancelled|canceled) (?:it|(?:the|that|this) (?:draft|proposal|suggestion|request|reminder|task))$/;
const closedRequest = /^(?:i(?: have|'ve)? (?:already )?(?:handled|did|resolved|taken care of|took care of) (?:it|that|this)(?: myself)?|that(?:'s| is) (?:enough|all)|no (?:further |more )?(?:actions?|steps?) (?:is |are )?(?:needed|required))$/;
const noWriteInstruction = /\b(?:don't|do not|never)\s+(?:create|make|save|prepare|draft|add|log|set|modify|change|write|propose)\b[^.!?\n]{0,30}\b(?:anything|any\s+(?:changes?|records?|drafts?|proposals?))\b/;
const noReadInstruction = /\b(?:don't|do not|never) (?:look (?:anything |it |that )?up|search(?: again)?|read (?:anything|it|that)(?: else| again)?|use (?:any )?(?:lookups?|searches?))(?=$|[, ])/;
const noMore = /^no (?:(?:more|further) )?((?:lookups?|searches|reads?|drafts?|actions?|steps?|changes?|tools?|proposals?)(?: (?:and|or) (?:lookups?|searches|reads?|drafts?|actions?|steps?|changes?|tools?|proposals?))*)$/;

const trailingWithdrawal = /\b(?:(?:wait|actually|on second thought|hang on)[\s,–—-]+no|(?:no[\s,–—-]+)?(?:don't|do not|never ?mind|nvm|forget it|cancel that|leave it alone)|(?:wait|actually|please|no)[, ]+stop)(?:[\s,]+(?:thanks|please|don't|do not))*[\s.!?]*$/;
const unresolvedCorrection = /\b(?:wait|hang on|hold on|i (?:mean|meant)|or rather|i(?:'m| am) (?:not sure|unsure|confused)|what (?:was|is) (?:it|that) (?:called|again))\b/;

export function turnRestrictions(value: string) {
  const clauses = hideQuotedData(value)
    .toLowerCase().replace(/’/g, "'")
    .split(/[.!?;\n]+|,\s*(?=(?:i |i've |just |please |(?:do not|don't) |no (?:more|further) ))/)
    .map(clause => clause.trim().replace(/\s+/g, ' ').replace(/^(?:(?:actually|please|okay|ok)[ ,]+)+|[ ,]+(?:please|thanks|thank you)$/g, ''))
    .filter(Boolean);
  let stop = false;
  let withdrawn = false;
  let otherRequest = false;
  let noReads = false;
  let noWrites = false;
  for (const clause of clauses) {
    if (/^(?:thank you|please|thanks|ok|okay)$/.test(clause)) continue;
    if (closedRequest.test(clause)) {
      stop = true;
      continue;
    }
    noWrites ||= noWriteInstruction.test(clause);
    noReads ||= noReadInstruction.test(clause);
    const limits = noMore.exec(clause.replace(/,\s*(?:(?:or|and) )?/g, ' or '))?.[1];
    if (limits) {
      const all = /\b(?:tools?|steps?|actions?)\b/.test(limits);
      noReads ||= all || /\b(?:lookups?|searches|reads?)\b/.test(limits);
      noWrites ||= all || /\b(?:drafts?|changes?|proposals?)\b/.test(limits);
      stop = true;
    } else if (stopInstruction.test(clause) || dismissedAction.test(clause)) {
      withdrawn = true;
      otherRequest = false;
      stop = true;
    } else {
      otherRequest = true;
    }
  }
  const tail = hideQuotedData(value).toLowerCase().replace(/’/g, "'");
  const tookOver = /\b(?:i'll|i will|let me|i can)\b[^?.!;]{0,48}\b(?:myself|on my own)\b[.!?\s]*$/.test(tail);
  const revoked = (trailingWithdrawal.test(tail) || tookOver) && readAction.test(tail);
  return { stopped: revoked || (stop && !otherRequest), withdrawn: withdrawn || revoked, noReads, noWrites };
}

const mailReference = /\b(?:e-?mail(?:s|ed)?|inbox|mail|mailbox|threads?|messages?|attachments?|sender|subject line)\b/;
const readAction = /\b(?:try|check(?:ing)?|recheck|read(?:ing)?|reread|open(?:ing)?|reopen|find|locate|pull(?:ing)? up|look (?:at|up|in|through)|lookups?|search(?:ing)?|scan|fetch|review|verify|show|list|see if|summari[sz]e)\b/;
const declineLookup = /\b(?:(?:don't|do not|never|can't|cannot|didn't|shouldn't|mustn't|no need to|stop|avoid|without|quit)\s+(?:you\s+)?(?:go(?:ing)? back|access(?:ing)?|use|using|check(?:ing)?|recheck|read(?:ing)?|search(?:ing)?|look(?:ing)?|open(?:ing)?|reopen(?:ing)?|pull(?:ing)?|fetch(?:ing)?|scan(?:ning)?)|(?:stay|keep) out of|leave (?:my |the )?(?:mail|inbox|email|message) alone|no (?:new |more |further )?(?:access|lookups?|searches|reads?))\b/;
const aboutAccess = /\b(?:how (?:do|can|would|should) (?:i|we|you)|(?:can|could|would|should|will|may) i|(?:did|have|had|were) you|(?:i|we)(?:'ll| will| can| should| could| might| want to| need to|'m going to| am going to)|(?:teach|tell|show) me how|what happens if|is it possible|without (?:me|my|permission|consent)|(?:have|need|require) (?:access|permission|consent)|able to|capable of)\b/;
const historyOnly = /\b(?:from memory|(?:already|just) (?:know|knew|read|saw|told|said|showed|found)|(?:you|we) (?:remember|recall)|from (?:our|this|the) (?:conversation|chat)|(?:using|use|based on) only|only (?:use|using))\b/;

const withheldAccess = /\b(?:(?:read|open|check|search|fetch|access|scan|look at) (?:nothing|no (?:other|more|further|additional)|none\b)|(?:leave|keep) [^.!?;]{0,50}\b(?:alone|closed|unopened|untouched|private|off limits)|(?:do not|don't|never|without) (?:go (?:in|into)|touch|consult|revisit|retrieve|return to|re-read|reread)|(?:changed my mind|forget it|never ?mind) (?:on|about|regarding))\b/;

export function declinesMailAccess(value: string, followsMail = false): boolean {
  const words = hideQuotedData(value).toLowerCase().replace(/’/g, "'").replace(/\s+/g, ' ');
  return words.split(/[.!?;]+|\bbut\b/).some(clause =>
    (mailReference.test(clause) || followsMail && !notMailRequest(clause)) && (declineLookup.test(clause) || withheldAccess.test(clause)));
}

const subjectList = /\b(?:subject lines?|subjects|sender names?)\b/;
const noContent = /^(?:(?:do not|don't) (?:open|read)|(?:leave|keep)) (?:any |the |my )?(?:messages|emails)(?: closed| unopened)?$/;

export function metadataRequest(value: string): string | undefined {
  const words = hideQuotedData(value).trim().toLowerCase().replace(/’/g, "'").replace(/\s+/g, ' ');
  if (!subjectList.test(words) || historyOnly.test(words) || words.includes('[quoted text]')) return;
  const clauses = words.split(/[.!?;]+/).map(part => part.trim()).filter(Boolean);
  const requests = clauses.filter(part => !noContent.test(part));
  if (requests.length !== 1 || requests.length === clauses.length) return;
  const request = requests[0];
  if (!subjectList.test(request) || !mailReference.test(request) || proposalMailAccess(request) !== 'read') return;
  return request;
}

export function mailQuestion(text: string): 'interval' | 'selection' | undefined {
  if (text.trim() === timeQuestion) return 'interval';
  if (/\bwhich (?:numbered )?(?:one|thread|subject|message|email)\b[^?\n]*\?/i.test(text)) return 'selection';
  return undefined;
}

const repeatSearch = /^(?:repeat|rerun|run) (?:that |the |my )?(?:same |previous |last )?(?:mail |email )?(?:search|lookup)(?: again)?(?: now| in (?:my |the )?(?:sent|inbox)(?: instead)?)?$/;

const repeatedObject = /\b(?:(?:re)?(?:open|read) (?:it|them)|(?:this|that|the) (?:message|thread|e-?mail)(?: again)?)(?=,|$| (?:again|for me|for the|please)\b)/;
const searchWords = new Set(('try a an the my our in on by to from for with about of whether they it is are was were does did i have has any'
  + ' check recheck read find locate search look up pull pulling through show list see get open summarize please can could you would mind will'
  + ' just now instead again recent most latest last newest new sent inbox mail mailbox email emailed emails message messages thread threads'
  + ' subject subjects line lines titled exact unread reply how many right what me back that this only').split(' '));
const numberWords = ['one', 'two', 'three', 'four', 'five', 'six', 'seven', 'eight', 'nine', 'ten'];

export type MailWorkflowGoal = 'draft_event_from_mail' | 'check_time_from_mail' | 'draft_if_free_from_mail' | 'note_date_from_mail';

export function threadReference(value: string): string {
  const masked = value.replace(/"(?:\\.|[^"\\])*"|“[^”]*”/g, (match) => ' '.repeat(match.length));
  const marker = masked.match(/\b(e-?mail|thread|message|conversation)\s+(?:say|says|said|mentions?|tell|include|contain|report|suggest)\b/i);
  return marker ? value.slice(0, (marker.index ?? 0) + marker[1].length) : value;
}

export function mailTopic(value: string): { query: string; sender?: string } | null {
  const words = hideQuotedData(value).trim().replace(/[?.!]+$/, '');
  const proposed = words.match(/\b(?:time|slot) (?:the|my|our) ([\p{L}\p{N} -]{2,60}) (?:proposed|suggested|offered) (?:in|via) (?:their|an|the) e-?mail\b/iu);
  if (proposed) return { query: proposed[1] };
  const about = words.match(/^(?:please )?summari[sz]e (?:my |the )?(?:conversation|thread) with ([\p{L} -]{2,48}) about (?:the |a )?([\p{L}\p{N} -]{2,80})$/iu);
  if (about) return { sender: about[1], query: about[2] };
  const named = words.match(/\b(?:in|from) (?:my |the )?(?:(?:latest|recent|newest) )?([\p{L}\p{N} -]{2,56}?) (?:e-?mail|thread)\b/iu);
  if (named) return { query: named[1] };
  return null;
}

function asksForMailDateNote(value: string): boolean {
  const words = hideQuotedData(value);
  return (
    /\b(?:write|create|draft|make|prepare) (?:me )?(?:a|an) (?:written )?note\b/i.test(words) &&
    /\b(?:latest|newest|updated) date\b/i.test(words) &&
    /\b(?:thread|e-?mail)\b/i.test(words) &&
    !/\b(?:never|don['’]t|do not|delete|replace|update the)\b/i.test(words)
  );
}

function asksToCheckProposedTime(value: string): boolean {
  const words = hideQuotedData(value);
  return (
    /\b(?:can i make|am i (?:free|available)|does .* conflict|check (?:whether|if|that) i(?:['’]m| am) (?:free|available))\b/i.test(words) &&
    /\b(?:proposed|suggested|offered)\b/i.test(words) &&
    /\b(?:thread|e-?mail)\b/i.test(words)
  );
}

function asksForEmailEventDraft(value: string): boolean {
  const words = hideQuotedData(value);
  return (
    /\b(?:prepare|draft|create|make) (?:me )?(?:a )?(?:calendar draft|calendar event draft|draft event)\b/i.test(words) &&
    /\b(?:thread|e-?mail)\b/i.test(words) &&
    !/\b(?:send|invite|cancel|update|change|delete|move|recurring|repeat|never|don['’]t|do not)\b/i.test(words)
  );
}

export function calendarDraftCondition(value: string): 'none' | 'free' | 'unsupported' {
  const words = hideQuotedData(value).toLowerCase().replace(/’/g, "'");
  const checksFree = /\bcheck (?:if|whether|that) i(?:'m| am) (?:free|available)\b/.test(words);
  const clauses = words.replace(/\bcheck (?:if|whether|that) i(?:'m| am) (?:free|available)\b/, 'check availability');
  const marker = /\b(?:if|unless|provided(?: that)?|assuming(?: that)?|only (?:when|after)|as long as|on condition that|depending on|subject to)\b/g;
  const conditions = [...clauses.matchAll(marker)];
  if (!conditions.length) return checksFree ? 'free' : 'none';
  if (conditions.length !== 1) return 'unsupported';
  const condition = conditions[0];
  if (['unless', 'depending on', 'subject to', 'only after'].includes(condition[0])) return 'unsupported';
  const index = condition.index ?? 0;
  let predicate = clauses.slice(index + condition[0].length).trim().replace(/[.!?]+$/, '');
  if (!clauses.slice(0, index).trim().replace(/^only$/, '')) {
    predicate = predicate.replace(/,\s*(?:please )?(?:use|draft|prepare|create|make|put|add|pencil)\b[\s\S]*$/, '');
  }
  if (/^(?:i(?:'m| am) (?:free|available)|(?:the (?:time|slot)|it) (?:is |'s )?(?:open|free|available)|(?:there (?:is|are)|there's) no (?:conflicts?|overlaps?)|(?:it|the time) (?:doesn't|does not) conflict(?: with (?:my calendar|anything))?)$/.test(predicate)) return 'free';
  if (checksFree && /^(?:i am|so)$/.test(predicate)) return 'free';
  return 'unsupported';
}

export function explicitMailGoal(value: string): MailWorkflowGoal | null {
  const words = hideQuotedData(value);
  if (!/\b(?:thread|e-?mail|message)\b/i.test(words)) return null;
  if (/\b(?:send|invite|cancel|update|change|delete|move|recurring|repeat|never|don['’]t|do not|not|no draft|no need|without (?:a |an? event )?draft|stop|instead of|refrain)\b/i.test(words)) return null;
  const draft = asksForEmailEventDraft(value) || (/\bdraft\b/i.test(words) && /\b(?:on|in|to) (?:the |my )?calendar\b/i.test(words));
  const check = asksToCheckProposedTime(value);
  if (draft) {
    const condition = calendarDraftCondition(value);
    if (condition === 'unsupported') return null;
    return condition === 'free' || check ? 'draft_if_free_from_mail' : 'draft_event_from_mail';
  }
  if (check) return 'check_time_from_mail';
  if (asksForMailDateNote(value)) return 'note_date_from_mail';
  return null;
}

export function inboxTriageRequest(value: string) {
  const words = hideQuotedData(value).toLowerCase().replace(/\s+/g, ' ').trim().replace(/[.!?]+$/, '')
    .replace(/^(?:(?:please|now|(?:can|could|would|will) you)[, ]+)+/, '');
  const command = /^triage (?:my |the )?(?:unread )?(?:inbox|e-?mails?|messages|mail)$/;
  const check = /^(?:check|scan|look through) (?:my |the )?(?:unread )?(?:inbox|e-?mails?|messages|mail) for (?:anything|messages|e-?mails) (?:that )?needs? (?:my )?attention$/;
  const question = /^(?:which|what) (?:of )?(?:my |the )?(?:unread )?(?:messages|e-?mails?|mail)(?: in (?:my |the )?inbox)? (?:actually )?needs? (?:my )?attention$/;
  if (command.test(words) || check.test(words) || question.test(words)) {
    return { mailbox: 'inbox', unread: /\bunread\b/.test(words) };
  }
}

export function mailSourcePhrase(value: string): string {
  return value.split(/\s+and\s+(?:(?:tell|show|give|let) me\b|(?:reply|respond) to (?:it|that|them)\b|summari[sz]e (?:it|that|them)\b)/i)[0];
}

export function mailReadTarget(value: string) {
  const text = value.toLowerCase().replace(/’/g, "'").replace(/\s+/g, ' ').trim();
  const plain = hideQuotedData(text);
  const clauses = plain.split(/[.!?;]+(?=\s|$)|,\s*(?:but|instead|then|just)\b|\bbut\b/).map(c => c.trim())
    .filter(c => readAction.test(c) || mailReference.test(c) || repeatSearch.test(c));
  const correctionLead = /^(?:actually|instead|correction)[, ]+/;
  const correction = clauses.findLastIndex(c => correctionLead.test(c) || /\binstead$/.test(c));
  const clause = clauses[correction >= 0 ? correction : 0] ?? plain;
  const active = correction >= 0 ? plain.slice(plain.lastIndexOf(clause)) : plain;
  const ambiguous = clauses.filter(c => readAction.test(c)).length > 1 && correction !== clauses.length - 1;
  const from = /\bfrom (?:the )?([^,]+?)(?= (?:about|with|regarding|in (?:my|the)|today|yesterday|instead|again)\b|$)/.exec(clause)?.[1];
  const sender = from && !/^(?:today|yesterday|my |last |this |the |memory)/.test(from) ? from : undefined;
  const mailbox = /\binbox\b/.test(active) ? 'inbox' : /\b(?:in (?:my |the )?sent|i sent|sent (?:mail|folder))\b/.test(active) ? 'sent' : undefined;
  const repeat = repeatedObject.test(clause) || repeatSearch.test(clause.replace(/^(?:(?:can|could|would|will) you |please )+/, ''));
  const literals = text.match(quoted) ?? [];
  const literal = clause.includes('[quoted text]') ? literals[0]?.slice(1, -1) : undefined;
  const count = /\b(\d+|one|two|three|four|five|six|seven|eight|nine|ten) (?=(?:(?:most recent|latest|newest|last|unread) )*(?:e-?mails?|threads?|messages?|subject lines?)\b)/.exec(active)?.[1];
  const limit = count ? numberWords.indexOf(count) + 1 || Number(count) : undefined;
  const period = /\byesterday\b/.test(active) ? 'yesterday' : /\btoday\b/.test(active) ? 'today' : undefined;
  const topic = mailSourcePhrase(clause.replace(correctionLead, '')).split(/\bin case\b/)[0]
    .replace(/^.*?\b(?:on|in|from) (?:my |the )?(?:last|latest|newest) /, '')
    .replace(/^.*?\b(?:in|from) (?:my |the )(?=[\p{L}\p{N}-]+ [\p{L}\p{N} -]*(?:email|thread|message)\b)/u, '')
    .replace(/^.*?\b(?:find|search|look (?:up|in|through)|check|(?:re)?(?:open|read)|pull(?:ing)? up)\b/, '')
    .replace(/\b(?:since|until|before|after)\b.*$/, '').replace(/\b(?:yesterday|today)(?:'s)?\b/g, '')
    .replace(/\b(?:for )?(?:replies|responses) (?:on|to)\b/, '').replace(/\bwith (?:an? )?attachments?\b/, '');
  const terms = (topic.match(/[\p{L}\p{N}]+/gu) ?? []).filter(word => word !== count && !searchWords.has(word));
  return {
    clause, mailbox, repeat, literal, terms, period, limit, sender,
    since: /\bsince\b/.test(active),
    unread: /\bunread\b/.test(active),
    attachment: /\bwith (?:an? )?attachments?\b/.test(active),
    metadata: subjectList.test(active) || /\b(?:how many|count)\b/.test(active),
    unsupported: ambiguous || literals.length > 1 || /\b(?:spam|trash|junk|archived|year|other account|last week|this week|before|until)\b/.test(active),
  };
}

export function notMailRequest(value: string): boolean {
  const plain = hideQuotedData(value);
  const separate = plain.split(/\b(?:myself|on my own)[.!;]+\s*/i).at(-1) ?? plain;
  const subjects = domainsOf(separate, []);
  const page = directPageCommand(separate);
  return !!(page && page !== 'mail') || (subjects.size > 0 && !subjects.has('mail') && !mailReference.test(separate.toLowerCase()));
}

export function subjectFollowUp(value: string): string[] | undefined {
  if (notMailRequest(value)) return;
  const request = /^(?:please )?(?:list|summari[sz]e|show me) (?:the|these|those|its|their) ([\w -]+)[.!?]?$/.exec(value.toLowerCase().trim());
  return request?.[1].match(/[\p{L}\p{N}]+/gu) ?? undefined;
}

export function lookupFollowUp(value: string, pending?: ReturnType<typeof mailQuestion>, subjects?: ReadonlySet<string>): 'read' | 'stop' | 'clarify' {
  if (pending === 'interval' && suppliedInterval(value)) return 'read';
  if (pending === 'selection' && mailOrdinal.test(value.trim())) return 'read';
  const access = proposalMailAccess(value);
  if (access !== 'clarify') return access;
  const words = hideQuotedData(value).toLowerCase().replace(/’/g, "'").replace(/\s+/g, ' ').trim();
  if (declineLookup.test(words) || withheldAccess.test(words) || historyOnly.test(words)) return 'stop';
  const terms = subjectFollowUp(words);
  if (terms && subjects && terms.every(term => subjects.has(term))) return 'read';
  return 'clarify';
}

export function proposalMailAccess(value: string): 'read' | 'stop' | 'clarify' {
  const words = hideQuotedData(value).toLowerCase().replace(/’/g, "'").replace(/\s+/g, ' ').trim();
  const { stopped, noReads } = turnRestrictions(value);
  if (stopped || noReads || withheldAccess.test(words)) return 'stop';
  if (inboxTriageRequest(value)) return 'read';
  const action = readAction.exec(words);
  if (action && unresolvedCorrection.test(words.slice(action.index + action[0].length))) return 'clarify';
  const corrected = words.split(/\b(?:actually|on second thought|i changed my mind)[, ]+(?:yes[, ]+)?(?:please )?(?:do|go ahead|you can)[.!; ]+/).at(-1) ?? words;
  const clauses = corrected.replace(/\b(?:skip|forget|ignore|dismiss) (?:that|the|this) (?:reminder|proposal|task|draft)\s+(?:and |just )?/g, '.').split(/[.!?;]+|,\s*(?:but|instead|then|actually|just)\b|\bbut\b/).map(c => c.trim()).filter(Boolean);
  const permissions = clauses.map(clause => {
    const lead = clause.split(readAction)[0];
    if (aboutAccess.test(lead) || /\b(?:permission|consent|without (?:me|my)|capable of)\b/.test(clause)) return 'none';
    if (historyOnly.test(lead) || /\b(?:from memory|from (?:our|this|the) (?:conversation|chat))\b/.test(clause)) return 'denied';
    if (declineLookup.test(clause) || /\b(?:did|have|had) (?:i|you|we) (?:just |already )?(?:delete|move|mark|archive|send|cancel|forward)\w*\b/.test(clause)) return 'denied';
    if (/\b(?:translate|rewrite|rephrase|explain|forget|ignore|cancel|delete|dismiss|skip|remember|recall)\b/.test(lead)) return 'none';
    if (/\b(?:if|unless|until|before|only once|only after|when you)\b/.test(lead)) return 'none';
    if (/\b(?:myself|ourselves|on my own)\b/.test(clause)) return 'denied';
    const explicit = /^(?:(?:actually|just|please|now|also|instead|okay|ok|yes|no|thanks|wait|i meant|you can|do|(?:can|will|would|could) you(?: mind)?|i(?:'d| would) like you to)[, ]+)*/;
    const ask = clause.replace(explicit, '');
    const original = /^(?:re)?(?:open|read) (?:it|that|them)(?: again)?(?: for me)?$/.test(ask);
    if (original || repeatSearch.test(ask)) return 'read';
    if (!mailReference.test(ask)) return 'none';
    if (/\b(?:something|some(?:thing|one) else|that thing|some stuff|which one|other one)\b/.test(ask.split(/\bin case\b/)[0])) return 'none';
    const directed = readAction.exec(ask)?.index === 0;
    const question = /^(?:how many|in (?:my |the )?(?:e-?mail|inbox|mail),? what|who sent|what (?:did|does)|any|(?:did|have|do|has|was|is|wasn't|isn't|are|were) (?:i|we|they|there|any|another|the|my)|(?:new|another|newer|latest)|(?:see|find out) (?:if|whether)|go back through)\b/.test(ask);
    if (directed || question) return 'read';
    return 'none';
  });
  const requested = permissions.includes('read');
  const denied = permissions.includes('denied');
  if (denied && requested) return 'clarify';
  if (denied) return 'stop';
  if (requested) return 'read';
  if (aboutAccess.test(words) || historyOnly.test(words) || /\b(?:translate|rewrite|rephrase|explain|permission|consent|myself|ourselves)\b/.test(words)) return 'stop';
  if ((readAction.test(words) || /\b(?:again|one more|other one|after all|retry|instead|go ahead|try it|do that|same (?:one|thing)|which one|try once more|(?:pull|bring) (?:that|it) (?:back )?up|finish what|(?:double[- ])?check|see if|look into|get the latest|another look|go back|any updates|yes please)\b/.test(words))
      && !/\b(?:remind|write|draft|calendar|agenda|notes?|web|online|weather|forget|stop|cancel)\b/.test(words)) return 'clarify';
  return 'stop';
}

const pageNames: Record<string, string> = {
  plan: 'plan', calendar: 'plan', agenda: 'plan',
  mail: 'mail', email: 'mail', inbox: 'mail',
  workouts: 'workouts', nutrition: 'nutrition', notes: 'notes',
  routines: 'routines', library: 'library',
  review: 'review', sleep: 'review', trends: 'review',
  assistant: 'assistant', settings: 'settings',
};
const prefix = new Set(['hi', 'hello', 'hey', 'please', 'help', 'with', 'this', 'quick', 'question', 'could', 'would', 'can', 'you']);
const suffix = new Set(['page', 'screen', 'thanks', 'thank', 'you', 'please']);

export function directPageCommand(value: string): string | null {
  if (value.match(quoted)) return null;
  const words = value.toLowerCase().match(/[a-z]+(?:['’][a-z]+)?|\d+/g) ?? [];
  const at = words.findIndex((w) => ['open', 'go', 'take', 'show'].includes(w));
  if (at < 0 || !words.slice(0, at).every((w) => prefix.has(w))) return null;
  const tail = words.slice(at + 1);
  if (words[at] === 'go') { if (tail.shift() !== 'to') return null; }
  if (words[at] === 'take') { if (tail.shift() !== 'me' || tail.shift() !== 'to') return null; }
  if (['the', 'my'].includes(tail[0] ?? '')) tail.shift();
  const key = tail.shift();
  const section = key ? pageNames[key] : undefined;
  if (!section || !tail.every((w) => suffix.has(w))) return null;
  if (words[at] === 'show' && !tail.some((w) => w === 'page' || w === 'screen')) return null;
  return section;
}

export function searchWithoutCourtesy(query: string, source: string): string {
  if (typeof query !== 'string') return query;
  if (source.match(quoted)?.some((q) => q.slice(1, -1).toLowerCase() === query.toLowerCase())) return query;
  const courtesy = source.match(/\b(thanks|thank you|please)[.!?\s]*$/i)?.[1];
  if (!courtesy) return query;
  const clean = query.replace(new RegExp('\\s+' + courtesy + '[.!?\\s]*$', 'i'), '').trim();
  return clean || query;
}

export function restrictedSources(value: string) {
  const clauses = hideQuotedData(userInstruction(value)).toLowerCase().replace(/’/g, "'").split(/[.!?;\n]+/);
  const denied = clauses.filter((clause) =>
    /\b(?:don't|do not|never|without|avoid|skip|exclude|excluding|except|omit|ignore|not|refrain from|no access to|stay (?:out of|away from))\b/.test(clause)
    || /\b(?:leave|keep)\b.*\b(?:alone|private|closed|out|untouched|off limits)\b/.test(clause)
    || /\b(?:off limits|private|out of bounds)\b/.test(clause));
  return {
    notes: denied.some((s) => /\b(?:notes?|notebooks?|transcripts?)\b/.test(s)),
    plan: denied.some((s) => /\b(?:calendars?|schedule|events?|appointments?|plan|agenda)\b/.test(s)),
    meals: denied.some((s) => /\b(?:meals?|food|nutrition|diet|dietary|intake)\b/.test(s)),
  };
}

export function namedCalendarLookup(value: string): string | null {
  if (restrictedSources(value).plan || /\b(?:notes?|notebooks?|transcripts?)\b/i.test(hideQuotedData(value))) return null;
  const title = value.trim().match(/^(?:find|search|look up|locate|when is|where is|which calendar is)\b[^"“\n]*\b(?:calendar|event|appointment)\b[^"“\n]*["“]([^"”\n]{1,120})["”](?:[ .?!,]*|[ ,]+(?:on(?: my calendar)?|please)[.?!]*)$/iu);
  if (title && !/\b(?:and|then|instead)\b/i.test(hideQuotedData(value))) return title[1];
  const match = value.trim().match(/^(?:when is|what(?:['’]?s| is)) +(?:(?:my|our) +)?([\p{L}][\p{L}\p{M}-]*(?: +[\p{L}][\p{L}\p{M}-]*){0,3})['’]?s +(birthday|anniversary)[?.!]?$/iu);
  if (!match || /\b(?:and|or|not)\b/i.test(match[1])) return null;
  const query = `${match[1]} ${match[2]}`;
  return query.length <= 120 ? query : null;
}

function exactWorkspaceQuery(instruction: string, query: string): boolean {
  const match = instruction.trim().toLowerCase().replace(/\s+/g, ' ')
    .match(/^(?:(?:can|could|would) you )?(?:please )?(?:find|search(?: for)?|look up|look for|locate) (.+?)[.!?]?$/);
  if (!match) return false;
  const target = match[1];
  if (/^(?:"[^"]+"|“[^”]+”)$/.test(target)) return target.slice(1, -1) === query;
  return target === query && !/[!?;"“”]|[.](?:\s|$)|\b(?:then|and|but|instead|except|without|exclude|only|private|avoid|stop|ignore)\b/u.test(target);
}

export function permitsWorkspaceSearch(instruction: string, args: Record<string, unknown>): boolean {
  const { stopped, withdrawn, noReads } = turnRestrictions(instruction);
  if (stopped || withdrawn || noReads || typeof args.query !== 'string') return false;
  const query = args.query.trim().toLowerCase().replace(/\s+/g, ' ');
  if (!query || query.length > 120) return false;
  const denied = restrictedSources(instruction);
  if (args.section !== undefined && args.section !== 'plan' && args.section !== 'notes') return false;
  if (args.section === 'notes' ? denied.notes : args.section === 'plan' ? denied.plan : denied.notes || denied.plan || denied.meals) return false;
  const calendar = namedCalendarLookup(instruction);
  if (calendar) return args.section === 'plan' && query === calendar.toLowerCase();
  const request = hideQuotedData(instruction).trim().toLowerCase().replace(/\s+/g, ' ');
  if (!/^(?:(?:can|could|would) you )?(?:please )?(?:search(?: for)?|find|look up|look for|show me|locate|where is)\b/.test(request)) return false;
  if (!denied.notes && /\b(?:notes?|(?:in|from) (?:my |the )?notebooks?)\b/.test(request) && args.section !== 'notes') return false;
  if (!denied.plan && /\b(?:calendars?|schedule|events?|plan|agenda|appointments?)\b/.test(request) && args.section !== 'plan') return false;
  if (!args.section && !/\b(?:banana|whole app|across (?:the )?app|everywhere|all sections)\b/.test(request)
    && !exactWorkspaceQuery(instruction, query)) return false;
  if (/\b(?:foods?|meals?|dietary|nutrition)\b/.test(request) && !denied.meals) return false;
  const literal = query.replace(/[.*+?^{}$()|[\]\\]/g, '\\$&');
  return new RegExp('(?:^|[^\\p{L}\\p{N}])' + literal + '(?=$|[^\\p{L}\\p{N}])', 'u').test(instruction.toLowerCase().replace(/\s+/g, ' '));
}

export function referencesMailbox(value: string): boolean {
  const words = hideQuotedData(value);
  return /\b(?:inbox|outbox|spam folder|email thread|unread messages|sent (?:mail|emails?|messages?)|(?:email|mail|gmail|my) drafts?|starred (?:mail|emails?|messages?|threads?)|important (?:mail|emails?|messages?|threads?)|(?:email|mail) attachments?|my (?:gmail|mail|emails|messages)|(?:in|from|read|open|find|forward|archive|delete|search) (?:the |an? |my |this |your |each |most recent )?(?:email|mailbox|mail thread)\b|to (?:the|an?|my|this|your|each|most recent) (?:email|mailbox|mail thread)\b)/i.test(
    words,
  );
}

const mailFindLeadIn =
  /^(?:(?:hi|hey|hello|great|ok|okay|sure|yes|yeah|yep|alright|well|actually|thanks|thank you|please|can you|could you|would you|will you|help me|i(?:'d|’d| would)? like(?: you)? to|i (?:want|need)(?: you)? to|go ahead and|let's|let’s)[,!.\s]+)+/i;

export function asksForMailAnalysis(value: string): boolean {
  const words = hideQuotedData(value).trim();
  return (
    /^(?:what|where|when|who|why|how|which)\b/i.test(words) ||
    /\b(?:help\s+(?:me\s+)?understand|understand\s+(?:where|what|which|who|when|why|how|whether|if)|figure\s+out|find\s+out|summari[sz]e|compar(?:e|ing)|explain|extract|tell\s+me\s+(?:the|my|our|its|his|her|their|about|what|where|when|who|why|how|which|whether|if)|(?:what|where|when|who|why|how|which)\s+(?:[\p{L}\p{N}_'-]+\s+){0,2}(?:does|do|did|is|are|was|were|can|could|might|would|should|have|has|had))\b/iu.test(
      words,
    )
  );
}

export function asksToFindMail(value: string): boolean {
  const words = hideQuotedData(value).trim();
  const stripped = words.replace(mailFindLeadIn, '');
  return (
    /^(?:find|search|check|scan|pull up|locate|look (?:for|up|through|in|into)|show|list|do i have|are there|see if)\b/i.test(stripped) &&
    !asksForMailAnalysis(words) &&
    !/\b(?:exact phrase|summari[sz]e|extract|forward|send|reply|delete|delete duplicates|spam|scheduled)\b|[<>$]/i.test(words)
  );
}

export function explicitOneOffCalendarDraft(value: string): boolean {
  if (!value.match(quoted)) return false;
  const words = hideQuotedData(value);
  return /^(?:draft|prepare|create|put|add|make|schedule|block|i(?:['’]d| would) like)\b/i.test(words.trim())
    && /\ball[- ]day\b|\b(?:[01]\d|2[0-3]):[0-5]\d\b/i.test(words)
    && !/\b(?:recurr\w*|repeat\w*|every|each|series|daily|(?:bi)?weekly|monthly|yearly|annually|fortnightly|alternat\w*|week(?:days|ends|nights)|(?:mon|tues|wednes|thurs|fri|satur|sun)days|invite|attendees?|flight|time\s?zone|existing|replace|move|change|email|message|log|record|calories)\b/i.test(words);
}

export function directConversationCommand(value: string): 'new' | null {
  if (value.match(quoted)) return null;
  const words = value.toLowerCase().match(/[a-z]+(?:['’][a-z]+)?|\d+/g) ?? [];
  const at = words.findIndex((w) => ['start', 'begin', 'create', 'open'].includes(w));
  if (at < 0 || !words.slice(0, at).every((w) => prefix.has(w))) return null;
  const tail = words.slice(at + 1);
  if (['a', 'the'].includes(tail[0] ?? '')) tail.shift();
  const kind = tail.shift();
  const target = tail.shift();
  if (!kind || !['new', 'fresh'].includes(kind) || !target || !['chat', 'conversation', 'thread'].includes(target)) return null;
  return tail.every((w) => suffix.has(w)) ? 'new' : null;
}

const subjectDomains: ReadonlyArray<readonly [string, RegExp]> = [
  ['plan', /\b(?:calendars?|schedul\w*|meet|meets|met|meetings?|events?|agenda|appointments?|invites?|availability)\b/i],
  ['mail', /\b(?:e-?mails?|e-?mailed|mail|mailbox|inbox|gmail|threads?|attachments?|messages?)\b/i],
  ['notes', /\bnotes?\b/i],
  ['nutrition', /\b(?:meals?|food|calories|protein|carbs|macros|nutrients?|ate|eaten)\b/i],
  ['workouts', /\b(?:workouts?|exercis\w*|training)\b/i],
  ['review', /\b(?:sleep|slept|hrv|recovery|heart rate)\b/i],
  ['routines', /\b(?:routines?|habits?|supplements?)\b/i],
  ['library', /\b(?:podcasts?|episodes?)\b/i],
  ['tasks', /\b(?:tasks?|to-?dos?|reminders?)\b/i],
  ['weather', /\b(?:weather|forecast)\b/i],
];

const toolDomains: ReadonlyArray<readonly [string, RegExp]> = [
  ['plan', /calendar|day_plan|free_time|_event|booking/],
  ['mail', /mail|thread|attachment/],
  ['notes', /note/],
  ['nutrition', /nutri|meal|food/],
  ['workouts', /workout/],
  ['review', /sleep|health/],
  ['routines', /routine/],
  ['library', /podcast/],
  ['tasks', /task/],
  ['weather', /weather/],
];

const pointsBack =
  /\b(?:it|its|it['’]s|that|this|these|those|they|them|their|he|him|his|she|her|hers|there|then|same|also|too|again|instead|else|another|other|others|both|either|neither|one|ones|former|latter|above|previous|earlier)\b/i;
const continues = /^(?:and|but|or|so|plus|what about|how about|ok(?:ay)?|yes|yeah|yep|no|nope|sure|thanks|thank you)\b/i;
const calendarFrame =
  /\b(?:this|next|last)\s+(?:week(?:end)?|month|year|morning|afternoon|evening|night|(?:mon|tues|wednes|thurs|fri|satur|sun)day)\b/gi;
const asksSomethingNew =
  /^(?:show|find|list|open|check|create|add|log|make|what|how|when|where|why|who|which|is|are|do|does|did|can|could|would|will|should|cancel|draft|send|tell|summari[sz]e|prepare|search|look|read|move|delete|book|schedule|remind)\b/i;
const commonWords = new Set([
  'the', 'and', 'for', 'with', 'from', 'about', 'any', 'all', 'some', 'are', 'was', 'were', 'been', 'have', 'has', 'had',
  'did', 'does', 'what', 'when', 'where', 'which', 'who', 'whom', 'why', 'how', 'many', 'much', 'times', 'time', 'can',
  'could', 'would', 'should', 'will', 'please', 'show', 'find', 'tell', 'list', 'give', 'get', 'check', 'open', 'search',
  'look', 'see', 'need', 'want', 'like', 'just', 'now', 'today', 'tomorrow', 'yesterday', 'day', 'days', 'week', 'weeks',
  'month', 'months', 'year', 'years', 'last', 'next', 'first', 'ago', 'since', 'until', 'before', 'after', 'not', 'yes',
  'than', 'more', 'most', 'less', 'every', 'each', 'into', 'over', 'under', 'still', 'very', 'really', 'your', 'you',
  'our', 'mine', 'there', 'here', 'nothing', 'something', 'anything', 'ever', 'often', 'number', 'count', 'total',
  'recent', 'latest', 'let', 'know', 'sure', 'okay', 'thanks', 'thank',
]);

function domainsOf(value: string, toolNames: ReadonlyArray<string>): Set<string> {
  const found = new Set<string>();
  for (const [domain, pattern] of subjectDomains) if (pattern.test(value)) found.add(domain);
  for (const name of toolNames) for (const [domain, pattern] of toolDomains) if (pattern.test(name)) found.add(domain);
  return found;
}

function contentWords(value: string): Set<string> {
  const words = value.toLowerCase().match(/[\p{L}][\p{L}\p{M}'’-]*/gu) ?? [];
  return new Set(
    words
      .map((word) => word.replace(/['’]s$/, ''))
      .filter((word) => word.length >= 3 && !commonWords.has(word) && !subjectDomains.some(([, pattern]) => pattern.test(word))),
  );
}

export interface EarlierExchange {
  userText: string;
  replyText: string;
  toolNames: ReadonlyArray<string>;
  history: string;
}

export function startsNewSubject(latest: string, earlier: EarlierExchange): boolean {
  const words = hideQuotedData(latest).trim();
  if (!words) return false;
  const framed = words.replace(calendarFrame, ' ');
  if (continues.test(framed) || pointsBack.test(framed)) return false;
  const reply = earlier.replyText.trim();
  const answersAQuestion = /\?\s*$/.test(reply) && !asksSomethingNew.test(words) && !words.includes('?') && words.split(/\s+/).length <= 12;
  if (answersAQuestion) return false;
  const asked = domainsOf(words, []);
  const before = domainsOf(earlier.userText + '\n' + reply, earlier.toolNames);
  if (!asked.size || !before.size || [...asked].some((domain) => before.has(domain))) return false;
  const mentioned = contentWords(earlier.history);
  return ![...contentWords(words)].some((word) => mentioned.has(word));
}

const meetingHistoryForms: ReadonlyArray<readonly ['count' | 'last', RegExp]> = [
  ['count', /^how (?:many times|often) (?:have|did|do) i (?:met|meet|seen|see|had (?:a )?(?:meeting|call)s?) (?:up )?(?:with )?(.+)$/i],
  ['count', /^how many (?:meetings|calls) (?:have|did|do) i (?:had|have) with (.+)$/i],
  ['last', /^when (?:did|have) i last (?:met|meet|see|saw|seen) (?:up )?(?:with )?(.+)$/i],
  ['last', /^when was (?:my|the) last (?:meeting|call) with (.+)$/i],
];
const historyQualifier =
  /\b(?:this|last|next|past|in|since|during|before|after|on|at|about|for|today|yesterday|week|month|year|and|or|not|20\d{2}|jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\b/i;

const countingKeywords: ReadonlyArray<string> = [
  'many', 'often', 'time', 'times', 'have', 'meet', 'seen', 'meeting', 'meetings', 'call', 'calls', 'with', 'when', 'last',
];

function withinOneEdit(typed: string, keyword: string): boolean {
  if (Math.abs(typed.length - keyword.length) > 1) return false;
  let same = 0;
  while (same < typed.length && same < keyword.length && typed[same] === keyword[same]) same++;
  const swapped = typed[same] === keyword[same + 1] && typed[same + 1] === keyword[same] && typed.slice(same + 2) === keyword.slice(same + 2);
  if (typed.length === keyword.length) return typed.slice(same + 1) === keyword.slice(same + 1) || swapped;
  return typed.length > keyword.length ? typed.slice(same + 1) === keyword.slice(same) : typed.slice(same) === keyword.slice(same + 1);
}

export function correctCountingTypos(value: string): string {
  return value.replace(/[\p{L}\p{M}]+/gu, (word, offset: number) => {
    const typed = word.toLowerCase();
    if (typed.length < 4 || countingKeywords.includes(typed)) return word;
    const named = /^\p{Lu}\p{Ll}/u.test(word) && /\p{L}/u.test(value.slice(0, offset));
    if (named) return word;
    const near = countingKeywords.filter((keyword) => keyword[0] === typed[0] && withinOneEdit(typed, keyword));
    return near.length === 1 ? near[0] : word;
  });
}

function meetingHistoryForm(words: string): { asks: 'count' | 'last'; named: string } | null {
  for (const [asks, form] of meetingHistoryForms) {
    const match = words.match(form);
    if (match) return { asks, named: match[1] };
  }
  return null;
}

export function meetingHistoryQuery(value: string): { query: string; asks: 'count' | 'last' } | null {
  const words = value.trim().replace(/[?.!\s]+$/, '');
  const asTyped = meetingHistoryForm(words);
  const found = asTyped ?? meetingHistoryForm(correctCountingTypos(words));
  if (!found) return null;
  const named = asTyped ? found.named : words.split(/\s+/).slice(-found.named.trim().split(/\s+/).length).join(' ');
  const query = named.replace(/["“”]/g, '').trim();
  if (!query || query.length > 120 || query.split(/\s+/).length > 4 || historyQualifier.test(query)) return null;
  return { query, asks: found.asks };
}

export function asksAboutPastMeetings(value: string): boolean {
  const words = hideQuotedData(value);
  return (/\b(?:met|have i (?:met|seen|had)|did i (?:meet|see|have)|last time|ever|previously|so far|in the past)\b/i.test(words)
    || /\bhow (?:many times|often)\b/i.test(correctCountingTypos(words)))
    && !/\b(?:upcoming|next|will|coming|future|tomorrow|later)\b/i.test(words);
}
