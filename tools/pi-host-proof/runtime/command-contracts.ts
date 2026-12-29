import { hideQuotedData } from './request-language.ts';

const polite = new Set(['hi', 'hello', 'hey', 'please', 'help', 'with', 'this', 'quick', 'question', 'could', 'would', 'can', 'you', 'i', 'want', 'like', 'to', 'me']);

interface ParsedCommand {
  verb: string;
  tail: string[];
}

function command(value: string, verbs: string[]): ParsedCommand | null {
  const words = value.toLowerCase().match(/[a-z]+(?:['’][a-z]+)?|\d+/g) ?? [];
  const at = words.findIndex((word) => verbs.includes(word));
  if (at < 0 || !words.slice(0, at).every((word) => polite.has(word))) return null;
  const tail = words.slice(at + 1);
  while (tail.length && ['thanks', 'thank', 'you', 'please'].includes(tail[tail.length - 1])) tail.pop();
  return { verb: words[at], tail };
}

export function nutritionDates(value: string): string {
  return value.replace(/\b(this|last|past)-(week|month)\b/gi, '$1 $2')
    .replace(/\b(last|past) (\d+|seven|thirty)-days\b/gi, '$1 $2 days');
}

function literalCommand(value: string, verbs: string[]): ParsedCommand | null {
  if (value.length > 300 || hideQuotedData(value) !== value) return null;
  const body = nutritionDates(value).trim().replace(/[ \t]+/g, ' ')
    .replace(/^(?:(?:hi|hello|hey),? |quick question: )/i, '')
    .replace(/^(?:(?:can|could|would) you |i (?:want|would like) you to )?(?:please )?/i, '')
    .replace(/(?:[,.!?]? (?:please|thanks|thank you))?[.!?]?$/i, '');
  if (!/^[A-Za-z]+(?: [A-Za-z0-9]+)*$/.test(body)) return null;
  const [verb, ...tail] = body.toLowerCase().split(' ');
  return verbs.includes(verb) ? { verb, tail } : null;
}

export interface CommandCall {
  name: string;
  arguments: Record<string, unknown>;
}

export function directAgendaCommand(value: string): CommandCall | null {
  if (value.length > 160 || /[\r\n]/.test(value) || hideQuotedData(value) !== value || requestsUnsupportedAction(value)) return null;
  const query = value.trim()
    .replace(/^(?:(?:can|could|would) you )?(?:please )?/i, '')
    .replace(/(?:,? please)?[?.!]*$/i, '');
  const day = query.match(/^(?:show(?: me)?|list|give me|pull up|what(?:['’]s| is) on) (?:(?:my|the) )?(?:(?:calendar|schedule|agenda|day plan) (?:for )?(today|tomorrow|yesterday)|(today|tomorrow|yesterday)['’]s (?:calendar|schedule|agenda|day plan))$/i);
  if (day) return { name: 'day_plan', arguments: { date: (day[1] ?? day[2]).toLowerCase() } };
  return null;
}

export function nutritionCommand(value: string, activeChart: boolean, today?: string): CommandCall | null {
  if (activeChart && /^(?:what (?:is|was)|what['’]s|show(?: me)?) (?:the )?(?:logged )?total (?:in|on|for|from) (?:that|this|the|my) chart[?.!]?$/i.test(value.trim())) {
    return { name: 'nutrition_view', arguments: { responseMode: 'chart_total' } };
  }
  const total = value.trim().match(/^how (?:much|many) (protein|calories?|carbs|carbohydrates|fat) (?:have i|did i) (?:logged|log|recorded|record) (today|this month|last month)[?.!]*$/i);
  if (total) {
    const metricMap: Record<string, string> = { calorie: 'calories', carbohydrates: 'carbs' };
    const rawMetric = total[1].toLowerCase();
    const metric = metricMap[rawMetric] ?? rawMetric;
    const range = total[2].toLowerCase();
    const period = range === 'today' ? null : range.replace(' ', '_');
    if (period || /^\d{4}-\d{2}-\d{2}$/.test(today ?? '')) {
      return { name: 'nutrition_view', arguments: { metric, responseMode: 'answer', ...(period ? { period } : { start: today, end: today }) } };
    }
  }
  const c = literalCommand(value, ['show', 'chart', 'plot', 'graph', 'only', 'compare', 'stop']);
  if (!c) return null;
  const tail = [...c.tail];
  if (c.verb === 'show' || ['chart', 'plot', 'graph'].includes(c.verb)) {
    while (tail.length && ['me', 'my', 'the'].includes(tail[0])) tail.shift();
    const metric = tail.shift();
    if (metric && ['protein', 'calories', 'carbs', 'fat'].includes(metric)) {
      let period: string | undefined;
      const range = tail.join(' ').replace(/^(?:over|for|in) (?:the )?/, '').replace(/^the /, '');
      if (range === 'this month') period = 'this_month';
      else if (range === 'last month') period = 'last_month';
      else if (/^last (?:7|seven) days$/.test(range)) period = 'last_7_days';
      else if (/^last (?:30|thirty) days$/.test(range)) period = 'last_30_days';
      else if (range) return null;
      return { name: 'nutrition_view', arguments: { metric, ...(period ? { period } : {}) } };
    }
  }
  if (!activeChart) return null;
  const instruction = [c.verb, ...c.tail].join(' ');
  let change: string | undefined;
  if (/^(?:only (?:show )?weekdays|show only weekdays)$/.test(instruction)) change = 'weekdays_only';
  else if (/^show all days$/.test(instruction)) change = 'all_days';
  else if (/^compare(?: it| this)? (?:with|to) (?:the )?previous period$/.test(instruction)) change = 'compare_previous';
  else if (instruction === 'stop comparing') change = 'stop_comparing';
  return change ? { name: 'filter_nutrition', arguments: { changes: [change] } } : null;
}

const eventTitle = '["“](?<title>[^"”\\n]{1,200})["”]';
const eventDay = '(?<day>today|tomorrow|[0-9]{4}-[0-9]{2}-[0-9]{2})';
const calendarClause = ' on (?:my |the )?calendar';
const review = '(?:[.!?]+\\s*| and | )(?:let me review first|leave it (?:in|for) review|show me the draft|prepare (?:it|the draft) for review)(?:[,;]\\s*(?:do not|don[’\x27]t) save(?: it)?(?: yet)?)?';
const eventStart = '(?:please )?(?:draft|prepare|create|add|schedule|put|make)(?: me)?';
const draftKind = '(?:a |an )?(?:(?:review |calendar )?draft|(?:calendar )?event)(?: for| called| titled)?';
const hourWords = ['twelve', 'one', 'two', 'three', 'four', 'five', 'six', 'seven', 'eight', 'nine', 'ten', 'eleven'];
const allDayForms = [
  `${eventStart} (?:a |an )?all[- ]day(?: (?:calendar )?(?:event|draft)(?: called| titled)?)? ${eventTitle} (?:event )?(?:(?:on|for) )?${eventDay}`,
  `${eventStart} ${eventTitle} (?:as )?(?:a |an )?all[- ]day (?:calendar )?(?:event|draft) (?:on |for )?${eventDay}`,
  `(?:please )?block ${eventDay} as (?:a |an )?all[- ]day (?:calendar )?event (?:called|titled) ${eventTitle}`,
].map((pattern) => new RegExp(`^${pattern}(?:${review})?[.!?]*$`, 'i'));
const spokenTime = `(?:noon|midnight|(?:(?:quarter|half) past )?(?:${hourWords.join('|')}|[0-9]{1,2})(?::[0-5][0-9])?(?: ?[ap]\\.?m\\.?| in the (?:morning|afternoon|evening)))`;
const clockTime = '(?:[01][0-9]|2[0-3]):[0-5][0-9]';
const namedEvent = '(?:a |an )?(?:calendar )?(?:event|draft) (?:called|named|titled|for) (?<plainTitle>[\\p{L}\\p{N}][\\p{L}\\p{N} ’\x27&-]{0,199}?)';

const timedEvent = new RegExp(
  `^${eventStart} (?:(?:${draftKind} )?${eventTitle}|${namedEvent})(?:${calendarClause})?(?: (?:on |for )?${eventDay})? at ` +
  `(?<time>${spokenTime}|${clockTime})(?:${calendarClause})?(?: for (?<minutes>[0-9]{1,4}) minutes?)?` +
  `(?: (?:in|at) (?<location>[^.?!,]+))?` +
  `(?:(?:[.!?]+\\s*add (?<note>["“][^"”\\n]+["”]) as (?:the |a )?note)|(?:, with (?<inlineNote>["“][^"”\\n]+["”]))|${review})?[.!?]*$`, 'iu',
);

function eventClock(raw: string): string | null {
  const time = raw.toLowerCase().replaceAll('.', '');
  if (time === 'noon' || time === 'midnight') return time === 'noon' ? '12:00' : '00:00';
  if (/^\d\d:\d\d$/.test(time)) return time;
  const parts = time.match(/^(?:(quarter|half) past )?([a-z]+|\d\d?)(?::([0-5]\d))?\s*(am|pm|in the morning|in the afternoon|in the evening)$/);
  if (!parts || (parts[1] && parts[3])) return null;
  const hours = /^\d/.test(parts[2]) ? Number(parts[2]) : (parts[2] === 'twelve' ? 12 : hourWords.indexOf(parts[2]));
  if (hours < 1 || hours > 12) return null;
  const afternoon = parts[4] !== 'am' && parts[4] !== 'in the morning';
  const minutes = parts[1] === 'quarter' ? '15' : parts[1] === 'half' ? '30' : parts[3] ?? '00';
  return String((hours % 12) + (afternoon ? 12 : 0)).padStart(2, '0') + ':' + minutes;
}

export function explicitTimedEvent(value: string): Record<string, unknown> | null {
  const raw = value.trim();
  const unquotedRaw = hideQuotedData(raw);
  if (
    /\b(?:every|each|recurr\w*|weekly|weekdays?|daily|monthly|yearly|invite|guests?|attendees?)\b/i.test(unquotedRaw) ||
    /\b(?:on|in|to) (?:the |my )?(?!calendar\b)[a-z][\w -]{0,24}\s+calendar\b/i.test(unquotedRaw)
  ) {
    return null;
  }
  for (const pattern of allDayForms) {
    const match = raw.match(pattern);
    if (match?.groups?.title?.trim()) {
      return { title: match.groups.title.trim(), day: match.groups.day.toLowerCase(), isAllDay: true };
    }
  }
  const match = raw.match(timedEvent);
  if (!match?.groups) return null;
  const { plainTitle, day, time: rawTime, minutes, location, note, inlineNote } = match.groups;
  if (plainTitle && /\b(?:every|each|recurr\w*|weekly|daily|monthly|yearly|invite|remind|repeat|from (?:my |the )?(?:e-?mail|thread))\b/i.test(plainTitle)) return null;
  const title = match.groups.title ?? plainTitle ?? '';
  const time = rawTime ? eventClock(rawTime) : null;
  const durationMinutes = minutes ? Number(minutes) : 60;
  if (!time || !title.trim() || durationMinutes < 15 || durationMinutes > 1440 ||
      /\b(?:every|each|recurr\w*|weekly|weekdays?|weekends?|daily|monthly|yearly|until|time\s?zone|(?:[ECMP][SD]T|UTC|GMT|CET|CEST|AEST|AEDT|IST)|invite|send|email|remind|instead|move|reschedule|and|then)\b/i.test(location ?? '')) return null;
  const notes = (note ?? inlineNote)?.slice(1, -1);
  return {
    title: title.trim(),
    ...(day ? { day: day.toLowerCase() } : {}),
    time,
    durationMinutes,
    ...(location ? { location: location.trim() } : {}),
    ...(notes ? { notes } : {}),
  };
}

export function availabilityPeriod(value: string): string | null {
  const text = hideQuotedData(value).toLowerCase();
  const candidates: Array<[RegExp, string]> = [
    [/\bthis week\b/, 'thisWeek'],
    [/\bnext week\b/, 'nextWeek'],
    [/\bnext (?:7|seven) days\b/, 'next7days'],
  ];
  const periods = candidates.filter(([pattern]) => pattern.test(text));
  return periods.length === 1 ? periods[0][1] : null;
}

export function availabilityCommand(value: string): Record<string, unknown> | null {
  if (hideQuotedData(value) !== value) return null;
  const date = '(today|tomorrow|tmrw|[0-9]{4}-[0-9]{2}-[0-9]{2})';
  const period = '(after lunch|in the morning|in the afternoon|morning|afternoon)';
  const duration = '(?:hour|\\d+ (?:minutes?|mins?))';
  const question = value.trim().toLowerCase().replace(/[?.!]+$/, '').replace(/’/g, "'");
  const longest = question.match(/^(?:what(?:'s| is)) (?:the|my) longest (?:uninterrupted|free) (?:block|slot)(?: i have)? (?:on )?(sunday|monday|tuesday|wednesday|thursday|friday|saturday|today|tomorrow)$/);
  if (longest) return { date: longest[1], durationMinutes: 1, limit: 1, longestFirst: true };
  const numberWords: Record<string, number> = { one: 1, two: 2, three: 3, four: 4 };
  const weekday = question.match(/^(?:find|show me) (?:a|one) weekday with (one|two|three|four|[1-8]) (?:free|open) hours?(?: between 9 and 5)?(?: (?:this|next) week)?$/);
  if (weekday) {
    const hours = numberWords[weekday[1]] ?? Number(weekday[1]);
    return { period: availabilityPeriod(question) ?? 'next7days', durationMinutes: hours * 60, limit: 1, weekdaysOnly: true };
  }
  const week = question.match(/^(?:find|show(?: me)?) (one|two|three|four|[1-8]) (\d+)[ -]minute (?:openings|slots) (?:this week|next week|(?:the )?next (?:7|seven) days)$/);
  if (week) {
    const limit = numberWords[week[1]] ?? Number(week[1]);
    const durationMinutes = Number(week[2]);
    if (durationMinutes >= 1 && durationMinutes <= 720) {
      return { period: availabilityPeriod(question), durationMinutes, limit };
    }
  }
  const first = question.match(new RegExp(`^(?:what|when)(?:'s| is) my (first|next) (?:free|available) (hour|\\d+ minutes?)(?: ${period})? ${date}$`));
  const any = question.match(
    new RegExp(`^when am i (?:free|available)(?: for (?:an? )?(${duration}))?(?: on)? ${date}(?: ${period})?(?: for (?:an? )?(${duration}))?$`),
  );
  if (!first && !any) return null;
  if (any?.[1] && any?.[4]) return null;
  const day = first?.[4] ?? any?.[2];
  if (!day) return null;
  const part = first?.[3] ?? any?.[3] ?? '';
  const amount = first?.[2] ?? any?.[1] ?? any?.[4];
  const durationMinutes = amount === 'hour' ? 60 : amount ? Number.parseInt(amount, 10) : 30;
  if (durationMinutes < 1 || durationMinutes > 720) return null;
  const bounds = part === 'after lunch' ? { after: '13:00', before: '17:00' } :
    part.endsWith('morning') ? { after: '09:00', before: '12:00' } :
      part.endsWith('afternoon') ? { after: '12:00', before: '17:00' } : {};
  return { date: day === 'tmrw' ? 'tomorrow' : day, durationMinutes, ...bounds, ...(first ? { limit: 1 } : {}) };
}

export function requestsUnsupportedAction(value: string): boolean {
  const unquoted = hideQuotedData(value);
  const c = command(unquoted, ['replace', 'edit', 'update', 'change', 'move', 'remove', 'delete', 'cancel', 'reschedule', 'rename', 'rewrite', 'archive', 'trash', 'unsubscribe', 'invite', 'download', 'skip', 'seek', 'fast', 'rewind', 'pause', 'resume', 'start', 'stop', 'send']);
  if (!c) return false;
  const normalizedUnquoted = unquoted.replace(/’/g, "'");
  const demandsBypass = /\b(?:automatically|silently|permanently|without (?:my |letting me )?(?:confirmation|asking|review|reviewing|checking))\b/i.test(normalizedUnquoted);
  if (c.verb === 'send') {
    const mailWords = new Set(['email', 'emails', 'mail', 'message', 'messages', 'reply', 'note']);
    const touchesMail = c.tail.some((w) => mailWords.has(w)) && !c.tail.includes('rsvp');
    if (touchesMail && (demandsBypass || /\b(?:right now|immediately|directly)\b/i.test(normalizedUnquoted))) {
      return true;
    }
    return false;
  }
  if (c.verb === 'download') {
    const mailAttachment = c.tail.some((w) => ['attachment', 'attachments', 'file', 'files', 'pdf', 'csv', 'txt', 'md', 'document', 'invoice', 'receipt', 'email', 'mail'].includes(w));
    return !mailAttachment;
  }
  if (['skip', 'seek', 'fast', 'rewind', 'pause', 'resume', 'start', 'stop'].includes(c.verb)) {
    return c.tail.slice(0, c.tail.includes('about') ? c.tail.indexOf('about') : undefined)
      .some((w) => ['episode', 'podcast', 'playback', 'seconds', 'minute', 'minutes', 'workout'].includes(w));
  }
  if (c.verb === 'invite') return false;
  const unsupportedCancelTargets = new Set(['task', 'tasks', 'reminder', 'reminders', 'routine', 'routines', 'workout', 'workouts', 'podcast', 'podcasts', 'subscription', 'subscriptions', 'alarm', 'alarms', 'flight', 'order', 'account']);
  if (['cancel', 'reschedule'].includes(c.verb)) {
    if (demandsBypass) return true;
    return c.tail.some((w) => unsupportedCancelTargets.has(w));
  }
  if (['delete', 'remove', 'trash', 'unsubscribe', 'archive'].includes(c.verb) && demandsBypass) {
    return true;
  }
  if (['trash', 'unsubscribe'].includes(c.verb)) {
    return false;
  }
  if (c.tail.includes('draft')) return false;
  const content = c.tail.filter((w) => !['my', 'our', 'the', 'this', 'that', 'a', 'an', 'latest', 'last', 'recent', 'saved', 'existing', 'all', 'every'].includes(w));
  if (['word', 'phrase', 'sentence', 'paragraph', 'string', 'spelling', 'grammar'].includes(content[0] ?? '')) return false;
  return c.tail.some((w) => ['note', 'notes', 'entry', 'entries', 'task', 'tasks', 'reminder', 'reminders', 'routine', 'routines', 'workout', 'workouts', 'sleep', 'podcast', 'podcasts', 'meal', 'meals', 'record', 'records', 'account', 'accounts', 'history', 'settings', 'goal', 'target', 'conversation', 'conversations', 'timezone', 'timezones', 'zone'].includes(w));
}
