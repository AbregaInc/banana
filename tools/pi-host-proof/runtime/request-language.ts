const quoted = /"(?:\\.|[^"\\])*"|“[^”]*”/g;

export function hideQuotedData(value: string): string {
  return value.replace(quoted, '[quoted text]');
}

export function userInstruction(value: string): string {
  return value.replace(/\n\nSelected (?:meeting note id: [0-9a-f-]{36}\b|calendar event: ")[\s\S]*$/i, '').trim();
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
  const revoked = trailingWithdrawal.test(tail) && readAction.test(tail);
  return { stopped: revoked || (stop && !otherRequest), withdrawn: withdrawn || revoked, noReads, noWrites };
}

const mailReference = /\b(?:e-?mail(?:s|ed)?|inbox|mail|mailbox|threads?|messages?|attachments?|sender|subject line)\b/;
const readAction = /\b(?:check(?:ing)?|recheck|read(?:ing)?|reread|open(?:ing)?|reopen|find|locate|pull(?:ing)? up|look (?:at|up|in|through)|lookups?|search(?:ing)?|scan|fetch|review|verify|show|list|see if|summari[sz]e)\b/;
const declineLookup = /\b(?:(?:don't|do not|never|can't|cannot|didn't|shouldn't|mustn't|no need to|stop|avoid|without|quit)\s+(?:you\s+)?(?:go(?:ing)? back|access(?:ing)?|use|using|check(?:ing)?|recheck|read(?:ing)?|search(?:ing)?|look(?:ing)?|open(?:ing)?|reopen(?:ing)?|pull(?:ing)?|fetch(?:ing)?|scan(?:ning)?)|(?:stay|keep) out of|leave (?:my |the )?(?:mail|inbox|email|message) alone|no (?:new |more |further )?(?:access|lookups?|searches|reads?))\b/;
const aboutAccess = /\b(?:how (?:do|can|would|should) (?:i|we|you)|(?:can|could|would|should|will|may) i|(?:did|have|had|were) you|(?:i|we)(?:'ll| will| can| should| could| might| want to| need to|'m going to| am going to)|(?:teach|tell|show) me how|what happens if|is it possible|without (?:me|my|permission|consent)|(?:have|need|require) (?:access|permission|consent)|able to|capable of)\b/;
const historyOnly = /\b(?:from memory|(?:already|just) (?:know|knew|read|saw|told|said|showed|found)|(?:you|we) (?:remember|recall)|from (?:our|this|the) (?:conversation|chat)|(?:using|use|based on) only|only (?:use|using))\b/;

export function proposalMailAccess(value: string): 'read' | 'stop' | 'clarify' {
  const words = hideQuotedData(value).toLowerCase().replace(/’/g, "'").replace(/\s+/g, ' ').trim();
  const { stopped, noReads } = turnRestrictions(value);
  if (stopped || noReads) return 'stop';
  const action = readAction.exec(words);
  if (action && unresolvedCorrection.test(words.slice(action.index + action[0].length))) return 'clarify';
  const corrected = words.split(/\b(?:actually|on second thought|i changed my mind)[, ]+(?:yes[, ]+)?(?:please )?(?:do|go ahead|you can)[.!; ]+/).at(-1) ?? words;
  const clauses = corrected.replace(/\b(?:skip|forget|ignore|dismiss) (?:that|the|this) (?:reminder|proposal|task|draft)\s+(?:and |just )?/g, '.').split(/[.!?;]+|,\s*(?:but|instead|then|actually)\b|\bbut\b/).map(c => c.trim()).filter(Boolean);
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
    if (original) return 'read';
    if (!mailReference.test(ask)) return 'none';
    if (/\b(?:something|some(?:thing|one) else|that thing|some stuff|which one|other one)\b/.test(ask)) return 'none';
    const directed = readAction.exec(ask)?.index === 0;
    const question = /^(?:who sent|what (?:did|does)|any|(?:did|have|do|has|was|is|wasn't|isn't|are|were) (?:i|we|they|there|any|another|the|my)|(?:new|another|newer|latest)|(?:see|find out) (?:if|whether)|go back through)\b/.test(ask);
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

export function namedCalendarLookup(value: string): string | null {
  const title = value.trim().match(/^(?:find|search|look up|locate|when is|where is|which calendar is)\b[^"“\n]*\b(?:calendar|event|appointment)\b[^"“\n]*["“]([^"”\n]{1,120})["”](?:[ .?!,]*|[ ,]+(?:on(?: my calendar)?|please)[.?!]*)$/iu);
  if (title && !/\b(?:and|then|instead)\b/i.test(hideQuotedData(value))) return title[1];
  const match = value.trim().match(/^(?:when is|what(?:['’]?s| is)) +(?:(?:my|our) +)?([\p{L}][\p{L}\p{M}-]*(?: +[\p{L}][\p{L}\p{M}-]*){0,3})['’]?s +(birthday|anniversary)[?.!]?$/iu);
  if (!match || /\b(?:and|or|not)\b/i.test(match[1])) return null;
  const query = `${match[1]} ${match[2]}`;
  return query.length <= 120 ? query : null;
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
