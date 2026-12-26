import { hideQuotedData, permitsWorkspaceSearch, restrictedSources, turnRestrictions } from './request-language.ts';
import { nutritionCommand, nutritionDates } from './command-contracts.ts';
import nutrients from '../../food-nutrients.json' with { type: 'json' };
import type { NativeMessage } from './types.ts';
import foodNames from './food-names.json' with { type: 'json' };

const foodRecords = new Set(['nutrition_view', 'filter_nutrition', 'prepare_meal_copy', 'read_nutrients']);

export function isFoodRecordTool(name: string): boolean {
  return foodRecords.has(name);
}

export const nutrientMetrics = new Map<string, string>([
  ['protein', 'protein'],
  ['calorie', 'calories'],
  ['calories', 'calories'],
  ['kcal', 'calories'],
  ['carb', 'carbs'],
  ['carbs', 'carbs'],
  ['carbohydrate', 'carbs'],
  ['carbohydrates', 'carbs'],
  ['fat', 'fat'],
  ['fats', 'fat'],
]);

export function localDay(date: Date): string {
  return [String(date.getFullYear()), String(date.getMonth() + 1).padStart(2, '0'), String(date.getDate()).padStart(2, '0')].join('-');
}

type FoodRange = { period?: string; start?: string; end?: string };

export function foodRange(words: string, now = new Date()): FoodRange | undefined {
  const terms = nutritionDates(words).toLowerCase().replace(/\s+/g, ' ').match(/\b(?:today|yesterday|(?:this|last|past) (?:\d+ |seven |thirty )?(?:days?|weeks?|months?)|\d{4}-\d{2}-\d{2})\b/g) ?? [];
  if (!terms.length) return {};
  if (terms.every(t => /^\d{4}-\d{2}-\d{2}$/.test(t))) {
    if (terms.length > 2 || (terms.length === 2 && !/\d{4}-\d{2}-\d{2} (?:to|through) \d{4}-\d{2}-\d{2}/i.test(words))) return;
    return { start: terms[0], end: terms.at(-1) };
  }
  if (terms.length !== 1) return;
  const term = terms[0];
  if (term === 'today' || term === 'yesterday') {
    const day = new Date(now);
    if (term === 'yesterday') day.setDate(day.getDate() - 1);
    return { start: localDay(day), end: localDay(day) };
  }
  if (['this week', 'last week', 'this month', 'last month'].includes(term)) return { period: term.replace(' ', '_') };
  if (term === 'past week') return { period: 'last_7_days' };
  const days = term.match(/^(?:last|past) (seven|thirty|\d+) days$/);
  if (!days) return;
  if (days[1] === 'seven' || days[1] === '7') return { period: 'last_7_days' };
  if (days[1] === 'thirty' || days[1] === '30') return { period: 'last_30_days' };
  const count = Number(days[1]);
  if (count < 1 || count > 93) return;
  const first = new Date(now);
  first.setDate(first.getDate() - count + 1);
  return { start: localDay(first), end: localDay(now) };
}

function recordRequest(words: string): string {
  return nutritionDates(words).replace(/^(?:(?:could|can|would) you )?(?:please )?/, '').replace(/[.!?]$/, '')
    .replace(/[.?!] (?:tell me about|include|explain|report) (?:missing |the )?coverage$/, '')
    .replace(/,? please$/, '').replace(/^what's /, 'what is ')
    .replace(/(?: so far)?(?: (?:for|during|over|in|on|from))? (?:the )?(?:today|yesterday|(?:this|last|past) (?:\d+ |seven |thirty )?(?:days?|weeks?|months?)|\d{4}-\d{2}-\d{2}(?: (?:to|through) \d{4}-\d{2}-\d{2})?)$/, '');
}

function recordQuestion(question: string, term: string): boolean {
  if (!term || term.length > 80 || !/^[\p{L}\p{N}][\p{L}\p{N} -]*$/u.test(term)) return false;
  const metric = '(?:logged |daily |total |average |recorded )*' + term + '(?: intake| totals?| logs?| levels?| chart| consumption| records?| trend| logged)?';
  const source = " (?:in|from|based on|using|according to) (?:(?:the |my |recent |today's |yesterday's )*(?:logged |recorded )?(?:foods?|meals?)(?: logs?| i (?:logged|recorded))?)";
  const personal = new RegExp(source + '(?: enough)?$').test(question) && /\b(?:my|recorded|logs?|logged|today's|yesterday's)\b/.test(question);
  const request = personal ? question.replace(new RegExp(source + '(?= enough$|$)'), '') : question;
  if (personal && (new RegExp('^how (?:much|many) ' + term + ' (?:is|was|are|were)(?: recorded)?$').test(request)
    || new RegExp('^(?:was|is) (?:the )?' + term + ' enough$').test(request))) return true;
  const visualization = '(?:(?:show|give|display|pull up)(?: me)? (?:a |the )?(?:chart|graph|plot) of |(?:graph|plot|chart) )';
  return new RegExp('^' + visualization + '(?:(?:my |the )?' + metric + '|how (?:many|much) ' + term + ' i (?:ate|consumed|had|logged|recorded))$').test(request)
    || new RegExp('^(?:(?:show|pull up|check|display|list|estimate|calculate|compare|review|tell me)(?: me)? (?:my |the )?|what (?:is|was|are|were) my )' + metric + '$').test(request)
    || new RegExp('^how (?:much|many) ' + term + ' (?:did i (?:eat|log|record|consume|have|get)|have i (?:eaten|logged|recorded|consumed|had|gotten))$').test(request)
    || new RegExp('^(?:have i (?:had|eaten|consumed)|did i (?:eat|have|consume|get)) (?:enough )?' + term + '$').test(request);
}

export function requestsFoodAnswer(instruction: string): boolean {
  const request = recordRequest(instruction.trim().toLowerCase().replace(/’/g, "'").replace(/\s+/g, ' '));
  if (/\b(?:chart|graph|plot)\b/.test(request)) return false;
  return /\b(?:average|compare)\b/.test(request) || /^(?:how|what|have i|did i|was|is|estimate|calculate|tell me)\b/.test(request);
}

export function nutritionAggregate(surface: Record<string, unknown>, summary: Record<string, unknown>, instruction: string) {
  const { metric, start, end, weekdaysOnly } = surface;
  const { loggedTotal, loggedDays, visibleDays, unit, missingDaysAreNotZero, fictionalSampleMealsInResults, aggregation } = summary;
  const comparison = surface.compare === true || /\bcompare\b/i.test(instruction);
  const average = /\baverage\b/i.test(instruction);
  const validTotal = typeof loggedTotal === 'number' && Number.isFinite(loggedTotal);
  const divisor = typeof loggedDays === 'number' && Number.isSafeInteger(loggedDays) && loggedDays > 0 ? loggedDays : 0;
  return {
    metric, start, end, weekdaysOnly, loggedTotal, loggedDays, visibleDays, unit, missingDaysAreNotZero, fictionalSampleMealsInResults, aggregation,
    ...(average ? { averagePerLoggedDay: validTotal && divisor ? loggedTotal / divisor : null } : {}),
    ...(comparison ? {
      priorLoggedDays: summary.priorLoggedDays, priorLoggedTotal: summary.priorLoggedTotal,
      comparisonStatus: summary.comparisonStatus, fictionalSampleMealsInPriorResults: summary.fictionalSampleMealsInPriorResults,
    } : {}),
  };
}

const foodTerms = new Set(foodNames);
function catalogTerm(label: string): boolean {
  return foodTerms.has(label) || foodTerms.has(label + 's') ||
    (label.endsWith('y') && foodTerms.has(label.slice(0, -1) + 'ies')) ||
    (label.endsWith('s') && foodTerms.has(label.slice(0, -1)));
}

function foodLabel(food: string, custom: boolean): boolean {
  if (!food || nutrientMetrics.has(food)) return false;
  if (catalogTerm(food)) return true;
  if (!custom || food.length > 80 || !/^(?:[\p{L}\p{N}-]+ ){1,3}[\p{L}\p{N}-]+$/u.test(food)) return false;
  const words = food.split(' ');
  if (words.some((word) => nutrientMetrics.has(word) || /^(?:and|or|then|but|with|also|not|no|without|except|before|after|since|from|until|for|in|on|by|to|this|last|past|send|show|read|write|list|log|save|delete|copy|ignore|today|yesterday|tomorrow)$/.test(word))) return false;
  const suffix = words.findIndex((_, i) => i > 0 && catalogTerm(words.slice(i).join(' ')));
  return suffix > 0 && !words.slice(0, suffix).includes('plus');
}

function ingredientRequest(question: string) {
  const log = /^(?:search|check|look in) my (?:food|meal) log for (.+)$/.exec(question);
  if (log && foodLabel(log[1], true)) return { food: log[1], personal: true };
  const match = /^(?:show|list|find)(?: me)? (my )?((?:logged|recorded) )?(?:foods?|meals?) (?:containing|with|including|that (?:contain|include|have)) (.+)$/.exec(question);
  if (!match || !foodLabel(match[3], !!match[2])) return;
  return { food: match[3], personal: !!(match[1] || match[2]) };
}

function requestedIngredient(instruction: string) {
  if (!instruction || instruction.length > 300 || declinesFoodRead(instruction) || hideQuotedData(instruction) !== instruction) return null;
  return ingredientRequest(recordRequest(instruction.toLowerCase().trim().replace(/\s+/g, ' ')));
}

export function needsMealScope(instruction: string): boolean {
  return requestedIngredient(instruction)?.personal === false;
}

export function loggedMealLookup(instruction: string, active: boolean) {
  const query = requestedIngredient(instruction);
  if (!query || (!query.personal && !active) || /\bwith\b/i.test(instruction) || !foodRange(instruction)) return null;
  return { name: 'nutrition_view', arguments: { foodName: query.food, responseMode: 'answer' } };
}

export function permitsFoodRead(name: string, args: Record<string, unknown>, instruction: string, active = false): boolean {
  if (!instruction || instruction.length > 300 || declinesFoodRead(instruction) || hideQuotedData(instruction) !== instruction) return false;
  const words = instruction.trim().toLowerCase().replace(/’/g, "'").replace(/\s+/g, ' ');
  const command = nutritionCommand(words, true);
  const question = recordRequest(words);
  if (name === 'filter_nutrition') {
    const changes = command?.name === name ? command.arguments.changes : question === 'include weekends' ? ['all_days'] : undefined;
    return !!changes && JSON.stringify(changes) === JSON.stringify(args.changes);
  }
  if (name === 'read_nutrients') {
    const nutrient = typeof args.nutrient === 'string' ? args.nutrient.trim().toLowerCase() : '';
    const known = nutrients.nutrients.some((item) => item.name.toLowerCase() === nutrient || item.aliases.includes(nutrient));
    return known && !nutrientMetrics.has(nutrient) && recordQuestion(question, nutrient);
  }
  if (name !== 'nutrition_view') return false;
  if (args.responseMode === 'chart_total') return !args.foodName && !args.metric && command?.arguments.responseMode === 'chart_total';
  if (args.foodName) {
    const match = ingredientRequest(question);
    return !!match && (match.personal || active) && !args.metric && typeof args.foodName === 'string' && match.food === args.foodName.trim().toLowerCase();
  }
  if (command?.name === name && command.arguments.metric) return command.arguments.metric === args.metric;
  for (const [term, metric] of nutrientMetrics) if (metric === args.metric && recordQuestion(question, term)) return true;
  return false;
}

export function declinesFoodRead(instruction: string): boolean {
  const { stopped, withdrawn, noReads } = turnRestrictions(instruction);
  if (stopped || withdrawn || noReads || restrictedSources(instruction).meals) return true;
  const words = hideQuotedData(instruction).toLowerCase().replace(/’/g, "'").replace(/\s+/g, ' ').trim();
  if (/^(?:please )?stop comparing[.!]?$/.test(words)) return false;
  return /\b(?:stop|cancel|wait|never ?mind|forget it|hold on|leave (?:it|that) alone)\b/.test(words)
    || /\b(?:don't|do not|never|mustn't|shouldn't|cannot|can't|without|refrain from|avoid|no|not)\b[^.!?;]*\b(?:access\w*|read\w*|open\w*|pull\w*|look\w*|refer\w*|consult\w*|us(?:e|ing)|check\w*|touch\w*|show\w*|view\w*|search\w*|nutrition|food|meals?|diet\w*|logs?|protein|calories|macros?|carbs?|fat|intake|records?|data)\b/.test(words);
}

export function foodReadDenied(name: string, instruction: string, args?: Record<string, unknown>): boolean {
  if (name === 'search_app' && args) return !permitsWorkspaceSearch(instruction, args) ||
    (args.section !== 'plan' && args.section !== 'notes' && declinesFoodRead(instruction));
  return foodRecords.has(name) && declinesFoodRead(instruction);
}

export function mayReturnMealRecords(name: string): boolean {
  return name === 'search_app' || foodRecords.has(name);
}

export function omitPriorFoodRecords(messages: NativeMessage[]): NativeMessage[] {
  const user = messages.findLastIndex((message) => message.role === 'user');
  const boundary = user < 0 ? messages.length : user;
  const result: NativeMessage[] = [];
  for (const message of messages.slice(0, boundary)) {
    if (message.role === 'toolResult' && mayReturnMealRecords(message.toolName)) continue;
    if (message.role === 'assistant' && message.content.some((part) => part.type === 'toolCall' && mayReturnMealRecords(part.name))) {
      const content = message.content.filter((part) => part.type === 'text' || (part.type === 'toolCall' && !mayReturnMealRecords(part.name)));
      if (content.length) result.push({ role: 'assistant', content });
      continue;
    }
    result.push(message);
  }
  return result.concat(messages.slice(boundary));
}

export interface NutritionHistoryEntry {
  id: unknown;
  model?: Array<{ role: string; [key: string]: unknown }>;
}

export type MealPreview = { id: string; name: string; date: string };

export function nutritionHistory(entries: ReadonlyArray<{ kind: string }>, compaction: string): NutritionHistoryEntry[] {
  return entries.filter((entry) => entry.kind !== compaction) as unknown as NutritionHistoryEntry[];
}

export function preservesSelection(meals: MealPreview[], result: unknown): boolean {
  const live = selectedMealPreviews(result);
  if (!meals.length || live.length !== meals.length) return false;
  const sources = new Map(live.map((row) => [row.id, row]));
  return sources.size === meals.length && meals.every(({ id, name, date }) => {
    const source = sources.get(id);
    return source?.name === name && source.date === date;
  });
}

export function activeNutritionTurn(entries: NutritionHistoryEntry[], owner: string | null): boolean {
  const users = entries.filter((entry) => entry.model?.some((message) => message.role === 'user'));
  return !!owner && users.length > 1 && String(users[0].id) !== owner && String(users[1].id) === owner;
}

function mealDestination(entries: NutritionHistoryEntry[], visibleName: string): string | false {
  const message = entries.find((entry) => entry.model?.length)?.model?.at(-1);
  if (message?.role !== 'user') return false;
  const content = message.content;
  const raw = Array.isArray(content) && content.length === 1 && content[0]?.type === 'text' ? content[0].text : content;
  if (typeof raw !== 'string' || raw.length > 180 || /[\r\n]/.test(raw) || hideQuotedData(raw) !== raw) return false;
  const words = raw.trim().toLowerCase().replace(/’/g, "'").replace(/ +/g, ' ')
    .replace(/[.!,]? (?:(?:do not|don't) save|without saving)(?: (?:it|this))?(?: yet)?[.!]?$/, '').replace(/[.!?]$/, '').replace(/,? please$/, '');
  if (declinesFoodRead(words)) return false;
  const request = /^(?:(?:can|could|would) you )?(?:please )?(?:prepare a copy of|copy|repeat) (?:the |my |this |that )?(.+?)(?: on the selected day)?(?: (?:(?:for|on) )?(today|tomorrow|\d{4}-\d{2}-\d{2}))?$/.exec(words);
  if (!request) return false;
  const meal = request[1].replace(/^selected /, '');
  const destination = request[2] ?? 'today';
  if (destination.includes('-')) {
    const date = new Date(destination + 'T00:00:00Z');
    if (!Number.isFinite(date.getTime()) || date.toISOString().slice(0, 10) !== destination) return false;
  }
  if (/^(?:selected |last |same )?meal$/.test(meal)) return destination;
  const label = visibleName.trim().toLowerCase().replace(/’/g, "'").replace(/ +/g, ' ');
  if (/^(?:breakfast|lunch|dinner|snack)$/.test(meal) && (!label || label.endsWith(' ' + meal))) return destination;
  return !!label && meal === label && destination;
}

export function requestsVisibleMealCopy(entries: NutritionHistoryEntry[], visibleName = ''): boolean {
  return !!mealDestination(entries, visibleName);
}

export function visibleMealCopy(current: NutritionHistoryEntry, day: unknown, meals: MealPreview[]) {
  function match(rows: MealPreview[]) {
    const matches = rows.filter((meal) => meal.date === day && requestsVisibleMealCopy([current], meal.name));
    return matches.length === 1 ? matches[0] : undefined;
  }
  const meal = match(meals);
  if (!meal) return;
  const destination = mealDestination([current], meal.name);
  if (!destination) return;
  return {
    meal,
    destination,
    stillMatches(result: unknown) {
      const live = match(selectedMealPreviews(result));
      return live?.id === meal.id && live.name === meal.name;
    },
  };
}

export function selectedMealPreviews(result: unknown): MealPreview[] {
  const response = result as { surface?: { selectedDay?: unknown }; summary?: { meals?: unknown; hasMoreMeals?: unknown } } | null;
  const day = response?.surface?.selectedDay;
  const rows = response?.summary?.meals;
  if (typeof day !== 'string' || !day || !Array.isArray(rows) || response?.summary?.hasMoreMeals !== false) return [];
  return rows.filter((row) => row?.date === day && typeof row.id === 'string' && typeof row.name === 'string')
    .map(({ id, name, date }) => ({ id, name, date }));
}

export interface NutritionSurfaceDocLike {
  inputId?: string | null;
  surface?: unknown;
}

export const retainedMealMessage = 'Close the meal review before changing the chart.';

export function savedReviewMatches(doc: { revision: number; surface: unknown }, ack: unknown): boolean {
  if (!ack || typeof ack !== 'object' || !('revision' in ack) || ack.revision !== doc.revision || !('id' in ack)) return false;
  const review = doc.surface as { draftID?: unknown } | null;
  return typeof ack.id === 'string' && !!ack.id && typeof review?.draftID === 'string'
    && review.draftID.toLowerCase() === ack.id.toLowerCase();
}

export function hasMealReview(surface: unknown): boolean {
  return !!surface && typeof surface === 'object' &&
    (('draftID' in surface && !!surface.draftID) || ('draftMealID' in surface && !!surface.draftMealID));
}

export function retainedMealOperation(result: { role: string; toolName?: unknown; details?: unknown; isError?: unknown }): string | undefined {
  if (result.role !== 'toolResult' || result.isError || typeof result.toolName !== 'string' || !isFoodRecordTool(result.toolName)) return;
  const details = result.details as { retainedNutritionDraft?: unknown } | undefined;
  if (typeof details?.retainedNutritionDraft === 'string') return details.retainedNutritionDraft;
}

export function nutritionInputId(entries: NutritionHistoryEntry[]): string | null {
  const entry = entries.find((item) => item.model?.some((message) => message.role === 'user'));
  return entry ? String(entry.id) : null;
}

export function nutritionForInput(doc: NutritionSurfaceDocLike | null | undefined, inputId: string | null): unknown {
  return doc?.inputId === inputId ? doc?.surface ?? null : null;
}

type DisplayedNutrition = NutritionSurfaceDocLike & { revision: number; operation: string | null };

export function nutritionDisplayState(conversation: string, doc: DisplayedNutrition | null | undefined, entries: NutritionHistoryEntry[]) {
  const surface = nutritionForDisplay(doc, entries);
  const current = nutritionInputId(entries);
  const owner = doc?.inputId ?? null;
  const touchID = JSON.stringify([conversation, doc?.revision ?? 0, doc?.operation ?? null, owner, current]);
  return { owner, current, surface: surface && typeof surface === 'object' ? { ...surface, touchID } : null };
}

export function nutritionTouchOwner(
  conversation: string, doc: DisplayedNutrition | null | undefined, entries: NutritionHistoryEntry[],
  presented: { conversation?: unknown; touchID?: unknown },
): string | null {
  const { owner, current, surface } = nutritionDisplayState(conversation, doc, entries);
  const initial = !surface && !current && !doc?.surface && !doc?.revision && !doc?.operation && presented.touchID === undefined;
  if (presented.conversation !== conversation || (!initial && (!surface || presented.touchID !== surface.touchID))) {
    throw new Error('This chart is no longer active. Open it again to make changes.');
  }
  return owner;
}

export function nutritionForDisplay(
  doc: (NutritionSurfaceDocLike & { revision: number; operation: string | null }) | null | undefined,
  entries: NutritionHistoryEntry[],
): unknown {
  const input = nutritionInputId(entries);
  const surface = nutritionForInput(doc, input);
  const last = entries.find((entry) => entry.model?.length)?.model?.at(-1);
  if (input && !surface && hasMealReview(doc?.surface)) return doc?.surface;
  if (!input || !doc?.operation || !surface || typeof surface !== 'object') return surface;
  if (last?.role !== 'toolResult' || last.isError) return surface;
  const details = last.details as { nutritionOperation?: string } | undefined;
  if (details?.nutritionOperation !== doc.operation || !('revision' in surface) || surface.revision !== doc.revision) return surface;
  if (last.toolName === 'prepare_meal_copy') {
    if (!('draftID' in surface) || typeof surface.draftID !== 'string' || surface.draftID.toLowerCase() !== doc.operation.toLowerCase()) return surface;
  } else if ((last.toolName !== 'nutrition_view' && last.toolName !== 'filter_nutrition') || ('draftID' in surface && surface.draftID != null)) {
    return surface;
  }
  return { ...surface, spokenRevision: doc.revision };
}

export function mealScopeMatches(expected: Record<string, unknown>, actual: Record<string, unknown>, now = new Date()): boolean {
  if (actual.search !== expected.search || actual.metric !== expected.metric || actual.weekdaysOnly !== expected.weekdaysOnly ||
      actual.compare !== expected.compare || actual.revision !== expected.revision || !actual.start || !actual.end) return false;
  const today = localDay(now);
  function relative(offset: number): string {
    const date = new Date(now);
    date.setDate(date.getDate() + offset);
    return localDay(date);
  }
  switch (expected.period) {
    case undefined: return expected.start === actual.start && expected.end === actual.end;
    case 'this_month': return actual.start === today.slice(0, 8) + '01' && actual.end === today;
    case 'last_month': {
      const end = new Date(now);
      end.setDate(0);
      return actual.start === localDay(end).slice(0, 8) + '01' && actual.end === localDay(end);
    }
    case 'last_7_days': return actual.start === relative(-6) && actual.end === today;
    case 'last_30_days': return actual.start === relative(-29) && actual.end === today;
    case 'this_week':
    case 'last_week':
      for (let offset = 0; offset < 7; offset++) {
        if (expected.period === 'this_week' ? actual.start === relative(-offset) && actual.end === today
          : actual.start === relative(-offset - 7) && actual.end === relative(-offset - 1)) return true;
      }
      return false;
    default: return false;
  }
}

export function mealLookupAnswer(
  args: Record<string, unknown>, data: unknown,
): { text: string; spokenText?: string; unverified?: boolean } {
  const food = typeof args.foodName === 'string' ? args.foodName : '';
  const unverified = { text: 'I couldn’t verify the matching meals. Please try again.', unverified: true };
  if (typeof args.revision !== 'number' || !Number.isSafeInteger(args.revision) || args.revision < 0 || !foodLabel(food, true)) return unverified;
  const reply = data as { surface?: Record<string, unknown>; summary?: Record<string, unknown> } | null;
  const view = reply?.surface;
  const summary = reply?.summary;
  if (!view || !summary) return unverified;
  const meals = summary.meals;
  function day(value: unknown): value is string {
    if (typeof value !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(value)) return false;
    const date = new Date(value + 'T12:00:00Z');
    return Number.isFinite(date.getTime()) && date.toISOString().slice(0, 10) === value;
  }
  if (view.search !== food || view.revision !== args.revision + 1 || view.selectedDay || view.draftMealID || view.draftDate || view.draftID ||
      !day(view.start) || !day(view.end) || view.end < view.start || typeof view.weekdaysOnly !== 'boolean' ||
      !Array.isArray(meals) || meals.length > 12 || typeof summary.hasMoreMeals !== 'boolean' ||
      (summary.hasMoreMeals && meals.length !== 12)) return unverified;
  const examples = summary.fictionalSampleMealsInResults;
  if (typeof examples !== 'number' || !Number.isSafeInteger(examples) || examples < 0 || (!summary.hasMoreMeals && examples > meals.length)) return unverified;
  if (typeof summary.loggedDays !== 'number' || !Number.isSafeInteger(summary.loggedDays) || summary.loggedDays < 0 ||
      typeof summary.loggedTotal !== 'number' || !Number.isFinite(summary.loggedTotal) || (!meals.length && summary.loggedTotal !== 0)) return unverified;
  const dates = new Set(meals.map((meal) => meal?.date));
  if (summary.hasMoreMeals ? summary.loggedDays < dates.size : summary.loggedDays !== dates.size) return unverified;
  const format = new Intl.DateTimeFormat('en-US', { timeZone: 'UTC', month: 'short', day: 'numeric', year: 'numeric' });
  const dateLabel = (iso: string) => format.format(new Date(iso + 'T12:00:00Z'));
  const period = view.start === view.end ? dateLabel(view.start) : dateLabel(view.start) + ' to ' + dateLabel(view.end);
  const scope = period + (view.weekdaysOnly ? ' (weekdays only)' : '');
  if (!meals.length) return { text: 'No logged meals matched “' + food + '” for ' + scope + '.' };
  const lines: string[] = [];
  const spoken: string[] = [];
  const seen = new Set<string>();
  for (const meal of meals) {
    if (!day(meal?.date) || meal.date < view.start || meal.date > view.end ||
        (view.weekdaysOnly && [0, 6].includes(new Date(meal.date + 'T12:00:00Z').getUTCDay())) ||
        typeof meal.id !== 'string' || !meal.id || seen.has(meal.id) || typeof meal.name !== 'string') return unverified;
    seen.add(meal.id);
    const label = meal.name.replace(/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]+/gu, ' ').trim().replace(/([\\*_[\]()<>~`|])/g, '\\$1');
    if (!label || label.length > 320) return unverified;
    lines.push('- ' + dateLabel(meal.date) + ' — ' + label);
    spoken.push(dateLabel(meal.date) + ', ' + meal.name.replace(/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]+/gu, ' ').trim());
  }
  const header = summary.hasMoreMeals ? 'First 12 logged meals' : 'Logged meals';
  const note = examples ? ' Includes sample meals.' : '';
  const heading = header + ' matching “' + food + '” for ' + scope + '.' + note;
  const result = { text: heading + '\n\n' + lines.join('\n') };
  if (lines.length <= 2 && spoken.join(' ').length <= 180) return { ...result, spokenText: heading + ' ' + spoken.join('. ') + '.' };
  const count = summary.hasMoreMeals ? 'More than ' + lines.length : String(lines.length);
  const spokenText = count + ' logged meals matched “' + food + '” for ' + scope + '.' + note + ' The list is in the conversation.';
  return { ...result, spokenText };
}
