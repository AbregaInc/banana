import assert from 'node:assert/strict';
import test from 'node:test';
import { activeNutritionTurn, nutritionForDisplay, nutritionForInput, nutritionInputId, omitPriorFoodRecords, requestsVisibleMealCopy, selectedMealPreviews, visibleMealCopy, type NutritionHistoryEntry } from './nutrition-presentation.ts';
import type { NativeMessage } from './types.ts';
import { nutritionDisplayState, nutritionTouchOwner } from './nutrition-presentation.ts';
import { loggedMealLookup, mealLookupAnswer, mealScopeMatches, nutritionAggregate } from './nutrition-presentation.ts';
import { turnAccess } from './policy.ts';
import { brief } from './workspace-brief.ts';
import { permitsFoodRead, foodRange, requestsFoodAnswer, savedReviewMatches, nutritionHistory, preservesSelection } from './nutrition-presentation.ts';

test('summary rows cannot claim chart ownership or hide the latest result', () => {
  const summary = { id: 19, kind: 'pi.compaction', model: [{ role: 'user' }, { role: 'assistant' }] };
  const tool = { id: 18, kind: 'pi.toolResult', model: [{ role: 'toolResult', toolName: 'filter_nutrition', details: { nutritionOperation: 'filter' } }] };
  const second = { id: 17, kind: 'pi.user', model: [{ role: 'user' }] };
  const first = { id: 13, kind: 'pi.user', model: [{ role: 'user' }] };
  const filtered = nutritionHistory([summary, tool, second, first], 'pi.compaction');
  assert.equal(nutritionInputId(filtered), '17');
  assert.equal(activeNutritionTurn(filtered, '13'), true);
  const chart = { inputId: '17', revision: 2, operation: 'filter', surface: { revision: 2 } };
  assert.deepEqual(nutritionForDisplay(chart, filtered), { revision: 2, spokenRevision: 2 });
  const third = { ...second, id: 21 };
  const continued = nutritionHistory([third, summary, tool, second, first], 'pi.compaction');
  assert.equal(activeNutritionTurn(continued, '17'), true);
  assert.equal(activeNutritionTurn(continued, '19'), false);
  assert.equal(activeNutritionTurn(continued, '13'), false);
});

test('a comparison preserves only the same complete visible selection', () => {
  const a = { id: 'one', date: '2026-01-03', name: 'Pear' };
  const b = { ...a, id: 'two', name: 'Toast' };
  const view = (meals: typeof a[], hasMoreMeals = false) => ({ surface: { selectedDay: a.date }, summary: { meals, hasMoreMeals } });
  assert.equal(preservesSelection([a, b], view([b, a])), true);
  for (const result of [view([b]), view([a, b], true), view([b, b]), view([a, { ...b, name: 'Soup' }]), view([{ ...a, date: '2026-02-01' }, b])]) {
    assert.equal(preservesSelection([a, b], result), false);
  }
});

test('averages use logged days and comparisons expose only aggregates for the requested periods', () => {
  const summary = { loggedTotal: 3500, loggedDays: 2, visibleDays: 7, meals: [{ name: 'Private food' }], priorLoggedTotal: 2000, priorLoggedDays: 1 };
  const input = 'Show my average daily calories this month.';
  assert.ok(requestsFoodAnswer(input));
  const result = nutritionAggregate({}, summary, input);
  assert.equal(result.averagePerLoggedDay, 1750);
  assert.equal(nutritionAggregate({}, { ...summary, loggedDays: 0 }, input).averagePerLoggedDay, null);
  assert.equal(nutritionAggregate({}, { ...summary, loggedTotal: 0 }, input).averagePerLoggedDay, 0);
  assert.equal(result.priorLoggedTotal, undefined);
  assert.ok(requestsFoodAnswer('Compare my calories this month.'));
  assert.equal(nutritionAggregate({}, summary, 'Compare my calories this month.').priorLoggedTotal, 2000);
  assert.equal(nutritionAggregate({ compare: true }, summary, 'What was that total?').priorLoggedDays, 1);
  assert.doesNotMatch(JSON.stringify(result), /Private food/);
});

test('a personal search uses the exact ingredient spelling rather than a catalog inflection', () => {
  for (const foodName of ['almond', 'raspberry', 'oat', 'chicken salad', 'banana bread']) {
    const prompt = 'Search my food log for ' + foodName;
    assert.deepEqual(loggedMealLookup(prompt, false)?.arguments, { foodName, responseMode: 'answer' }, prompt);
    assert.ok(permitsFoodRead('nutrition_view', { foodName }, prompt));
  }
});

test('factual questions continue to an answer but views and meal searches do not', () => {
  for (const request of ['How many carbs did I record today?', 'What’s my protein intake?', 'Please calculate my fat intake.', 'Have I had enough calories?']) {
    assert.equal(requestsFoodAnswer(request), true, request);
  }
  for (const request of ['Show my protein last week.', 'Pull up a chart of fat logged this month.', 'Find my logged meals containing yogurt.']) {
    assert.equal(requestsFoodAnswer(request), false, request);
  }
});

test('the request owns the time span, independent of any displayed selection or proposed arguments', () => {
  const now = new Date(2028, 2, 1, 14);
  assert.deepEqual(foodRange("What's my protein intake today?", now), { start: '2028-03-01', end: '2028-03-01' });
  assert.deepEqual(foodRange("What was yesterday's iron intake?", now), { start: '2028-02-29', end: '2028-02-29' });
  assert.deepEqual(foodRange('Show my carbs over the last seven days', now), { period: 'last_7_days' });
  assert.deepEqual(foodRange('How much did I log this week?', now), { period: 'this_week' });
  assert.deepEqual(foodRange('Show protein for last   month.', now), { period: 'last_month' });
  assert.deepEqual(foodRange('Chart my carbohydrate intake over the last week.', now), { period: 'last_week' });
  assert.deepEqual(foodRange('Show fat over the past week', now), { period: 'last_7_days' });
  assert.deepEqual(foodRange('Show protein on 2026-10-03', now), { start: '2026-10-03', end: '2026-10-03' });
  assert.deepEqual(foodRange('Show protein from 2026-09-01 through 2026-09-08', now), { start: '2026-09-01', end: '2026-09-08' });
  assert.equal(foodRange('Compare today and yesterday', now), undefined);
  assert.deepEqual(foodRange('Show my protein', now), {});
});

test('explicit logged meal and intake requests allow an estimate for the named nutrient only', () => {
  for (const [nutrient, words] of [
    ['choline', 'How much choline did I get from logged food this week?'],
    ['fiber', 'Estimate fiber based on the meals I logged yesterday.'],
    ['iron', "How much iron is recorded in today's meals?"],
    ['vitamin C', 'Can you estimate my vitamin C intake from my food logs?'],
    ['potassium', 'Was the potassium from my recent logged meals enough? Tell me about missing coverage.'],
    ['magnesium', 'How much magnesium is in my logged meals this month?'],
  ]) {
    assert.ok(permitsFoodRead('read_nutrients', { nutrient }, words), words);
    assert.ok(!permitsFoodRead('read_nutrients', { nutrient: 'sodium' }, words), words);
  }
  assert.ok(permitsFoodRead('nutrition_view', { metric: 'fat' }, 'Pull up a chart of fat logged this month.'));
  assert.ok(!permitsFoodRead('read_nutrients', { nutrient: 'choline' }, 'How much choline is in a boiled egg?'));
  assert.ok(!permitsFoodRead('read_nutrients', { nutrient: 'iron' }, 'What is iron? Keep my meals private.'));
  assert.ok(!permitsFoodRead('nutrition_view', { metric: 'fat' }, 'Pull up a chart of fat in wild salmon.'));
});

test('copy accepts selection modifiers and withholding permission to save, never permission to send', () => {
  const ask = (content: string) => requestsVisibleMealCopy([{ id: 1, model: [{ role: 'user', content }] }], 'Greek yogurt breakfast');
  assert.ok(ask('Prepare a copy of the selected Greek yogurt breakfast for tomorrow. Do not save it yet.'));
  assert.ok(ask('Prepare a copy of the selected Greek yogurt breakfast for tomorrow, without saving.'));
  assert.ok(ask('Prepare a copy of the selected Greek yogurt breakfast for tomorrow without saving.'));
  assert.ok(!ask('Copy the selected Greek yogurt breakfast for tomorrow without reading my logs.'));
  assert.ok(!ask('Copy the selected Greek yogurt breakfast for tomorrow and email it.'));
  assert.ok(!ask('Copy the selected Greek yogurt breakfast for tomorrow, without accessing my data.'));
  assert.ok(!ask('Copy the selected oatmeal breakfast for tomorrow.'));
});

test('a completed review must identify the current draft and revision before it can close', () => {
  const draft = { revision: 5, surface: { draftID: 'review', draftMealID: 'meal' } };
  assert.ok(savedReviewMatches(draft, { id: 'REVIEW', revision: 5 }));
  for (const invalid of [null, {}, { id: 'meal', revision: 5 }, { id: 'review', revision: 6 }]) {
    assert.ok(!savedReviewMatches(draft, invalid));
  }
});

test('a personal meal lookup must be grounded in the entire request or its active view', () => {
  assert.equal(loggedMealLookup('Find meals containing oats', false), null);
  assert.deepEqual(loggedMealLookup('Find meals containing oats', true)?.arguments, { foodName: 'oats', responseMode: 'answer' });
  assert.equal(loggedMealLookup('Find my logged meals containing house maple yogurt', false)?.arguments.foodName, 'house maple yogurt');
  assert.equal(loggedMealLookup('List my logged meals containing oats and yogurt', false), null);
  for (const responseMode of [undefined, 'answer', 'view', 'chart_total']) {
    const args = { foodName: 'oats', responseMode };
    assert.equal(permitsFoodRead('nutrition_view', args, 'Show meals containing oats.'), false);
    for (const [instruction, active] of [['Find my logged meals with oats today.', false], ['Show meals containing oats.', true]] as const) {
      assert.equal(permitsFoodRead('nutrition_view', args, instruction, active), responseMode !== 'chart_total');
    }
    assert.equal(permitsFoodRead('nutrition_view', args, 'What was the total in that chart?', true), false);
  }
  for (const prompt of ['List meals containing vitamin C', 'Find meals containing oats and lentils', 'Show my meals with friends',
    'Find my meals containing oats but do not access my logs', 'Find your meals containing oats', 'List meals with guests',
    'I heard “Find my meals containing oats”', 'Suggest meals containing oats', 'List meals containing oats alphabetically']) {
    assert.equal(loggedMealLookup(prompt, true), null, prompt);
  }
});

test('a food search keeps the exact filters and checks relevant weeks even across a clock change', () => {
  const now = new Date(2026, 2, 10, 12);
  const scope = { start: '2026-03-01', end: '2026-03-10', search: 'oats', compare: false, weekdaysOnly: true, revision: 6, metric: 'fat' };
  assert.ok(mealScopeMatches(scope, scope, now));
  for (const delta of [{ start: '2026-03-02' }, { end: '2026-03-11' }, { weekdaysOnly: false }, { metric: 'protein' }, { compare: true }]) {
    assert.ok(!mealScopeMatches(scope, { ...scope, ...delta }, now));
  }
  for (const [period, start, end] of [
    ['last_week', '2026-03-01', '2026-03-07'], ['last_week', '2026-03-02', '2026-03-08'],
    ['this_week', '2026-03-09', '2026-03-10'], ['last_month', '2026-02-01', '2026-02-28'],
    ['last_7_days', '2026-03-04', '2026-03-10'], ['last_30_days', '2026-02-09', '2026-03-10'],
    ['this_month', '2026-03-01', '2026-03-10'],
  ]) {
    assert.ok(mealScopeMatches({ ...scope, period }, { ...scope, start, end }, now), period);
    assert.ok(!mealScopeMatches({ ...scope, period }, { ...scope, start, end: '2026-03-15' }, now), period);
  }
});

test('an ingredient reply must match the validated revision, date, count and unique meal records', () => {
  const args = { foodName: 'lentils', revision: 3 };
  const surface = { revision: 4, search: 'lentils', start: '2026-08-01', end: '2026-08-31', weekdaysOnly: false };
  const meal = { id: 'meal', name: 'Dal [red]', date: '2026-08-05' };
  const summary = { meals: [meal], loggedTotal: 15, loggedDays: 1, fictionalSampleMealsInResults: 1, hasMoreMeals: false };
  const answer = mealLookupAnswer(args, { surface, summary });
  assert.match(answer.text, /Includes sample meals/);
  assert.ok(answer.text.includes('Dal \\[red\\]'));
  assert.ok(answer.spokenText?.includes('Dal [red]'));
  assert.doesNotMatch(answer.text, /protein|15 g/);
  const empty = { ...summary, loggedDays: 0, loggedTotal: 0, meals: [], fictionalSampleMealsInResults: 0 };
  assert.match(mealLookupAnswer(args, { surface, summary: empty }).text, /^No logged meals matched/);
  for (const change of [{ search: 'mint' }, { revision: 3 }, { end: '2026-08-02' }, { end: '2026-08-32' }, { draftID: 'other' }]) {
    assert.match(mealLookupAnswer(args, { surface: { ...surface, ...change }, summary }).text, /verify/);
  }
  for (const change of [{ meals: [] }, { meals: [meal, meal] }, { loggedDays: 3 }, { hasMoreMeals: true }, { meals: [null] }]) {
    assert.match(mealLookupAnswer(args, { surface, summary: { ...summary, ...change } }).text, /verify/);
  }
});

test('a read cannot discard quoted, foreign-language or intervening text to find an English imperative', () => {
  for (const command of ['Show my calories', 'Compare to the previous period']) {
    for (const phrase of ['‘' + command + '’', '«' + command + '»', String.fromCharCode(96) + command + String.fromCharCode(96),
      '不要 ' + command, command + ' しないで', command.replace(' ', '／'), command.replace(' ', ' 私 '), command + '…？']) {
      assert.ok(!permitsFoodRead('nutrition_view', { metric: 'calories' }, phrase), phrase);
      assert.ok(!permitsFoodRead('filter_nutrition', { changes: ['compare_previous'] }, phrase), phrase);
    }
  }
});

test('a metric alias must identify a supported nutrient in words rather than a database key', () => {
  for (const nutrient of ['1180', 'notes', 'emails', 'workouts', 'mystery mineral', 'vitamin_b12']) {
    assert.ok(!permitsFoodRead('read_nutrients', { nutrient }, 'Show my ' + nutrient), nutrient);
  }
  assert.ok(permitsFoodRead('read_nutrients', { nutrient: 'dietary fibre' }, 'Show my dietary fibre intake.'));
});

test('chart requests for personal intake preserve the supplied measurement and date range', () => {
  for (const [phrase, metric, period] of [
    ['Can you graph how many calories I ate over the last seven days?', 'calories', 'last_7_days'],
    ['Give me a chart of my protein intake for this month.', 'protein', 'this_month'],
    ['Show my protein over the last 7-days', 'protein', 'last_7_days'],
    ['Plot my fat last-month', 'fat', 'last_month'],
    ['Show a graph of how much fat I logged last week', 'fat', 'last_week'],
  ]) {
    assert.ok(permitsFoodRead('nutrition_view', { metric, period }, phrase), phrase);
    assert.ok(!permitsFoodRead('nutrition_view', { metric: 'carbs' }, phrase), phrase);
    assert.deepEqual(foodRange(phrase), { period }, phrase);
  }
  assert.ok(!permitsFoodRead('nutrition_view', { metric: 'protein' }, 'Graph how much protein they ate last month.'));
});

test('native nutrition reads require a current request for that operation and record', () => {
  for (const words of [
    'Leave my protein logs alone.', 'Keep my protein logs private.', 'Explain what protein does.',
    'Write a story about my protein log.', 'Explain why the sky is blue.', 'I saw “Show my protein.”',
    'Add protein to my shopping list', 'Show me a recipe with protein', 'Can you explain my protein goals?',
    'Show what my protein logs would look like if I tracked them.', 'Show my protein. Never mind.', '',
  ]) {
    assert.ok(!permitsFoodRead('nutrition_view', { metric: 'protein' }, words), words);
    assert.ok(!permitsFoodRead('filter_nutrition', { changes: ['compare_previous'] }, words), words);
    assert.ok(!permitsFoodRead('read_nutrients', { nutrient: 'protein' }, words), words);
  }
  const allowed: [string, Record<string, unknown>, string][] = [
    ['nutrition_view', { metric: 'protein' }, 'Please show my protein this month'],
    ['nutrition_view', { metric: 'calories' }, 'How many calories did I eat yesterday?'],
    ['nutrition_view', { metric: 'carbs' }, 'Chart my carbohydrate intake over the last week.'],
    ['nutrition_view', { responseMode: 'chart_total' }, 'What was the total in that chart?'],
    ['nutrition_view', { foodName: 'rice' }, 'Find my meals containing rice'],
    ['nutrition_view', { foodName: 'basil' }, 'List logged meals that contain basil'],
    ['nutrition_view', { foodName: 'oats' }, 'Find my meals with oats today'],
    ['nutrition_view', { metric: 'protein' }, "What's my protein intake today?"],
    ['nutrition_view', { metric: 'calories' }, 'How many calories have I logged so far today?'],
    ['read_nutrients', { nutrient: 'coline' }, 'Have I had enough coline this week?'],
    ['read_nutrients', { nutrient: 'vitamin B12' }, 'Check my vitamin B12 intake.'],
    ['filter_nutrition', { changes: ['compare_previous'] }, 'Compare with the previous period'],
    ['filter_nutrition', { changes: ['weekdays_only'] }, 'Only weekdays'],
    ['filter_nutrition', { changes: ['stop_comparing'] }, 'Stop comparing.'],
  ];
  for (const [tool, args, words] of allowed) assert.ok(permitsFoodRead(tool, args, words), words);
  for (const [name, prompt] of [['rice', 'Find meals containing rice'], ['basil', 'List meals that contain basil']]) {
    assert.ok(!permitsFoodRead('nutrition_view', { foodName: name }, prompt));
    assert.ok(permitsFoodRead('nutrition_view', { foodName: name }, prompt, true));
  }
  assert.ok(!permitsFoodRead('nutrition_view', { metric: 'fat' }, 'Show my protein.'));
  assert.ok(!permitsFoodRead('nutrition_view', { foodName: 'rice' }, 'Find meals containing oats.'));
  assert.ok(!permitsFoodRead('filter_nutrition', { changes: ['all_days'] }, 'Only weekdays'));
  assert.ok(!permitsFoodRead('read_nutrients', { nutrient: 'iron' }, 'Check my zinc intake.'));
});

test('a touch belongs to the exact displayed conversation, input and operation across equal revisions', () => {
  const entries = [{ id: 'first', model: [{ role: 'user' }] }];
  const next = [{ id: 'next', model: [{ role: 'user' }] }, ...entries];
  const doc = { surface: { revision: 7 }, inputId: 'first', revision: 7, operation: 'view' };
  const presented = { conversation: 'a', touchID: nutritionDisplayState('a', doc, entries).surface!.touchID };
  assert.equal(nutritionTouchOwner('a', doc, entries, presented), 'first');
  assert.throws(() => nutritionTouchOwner('b', doc, entries, presented));
  assert.throws(() => nutritionTouchOwner('b', doc, entries, { ...presented, conversation: 'b' }));
  assert.throws(() => nutritionTouchOwner('a', doc, next, presented));
  assert.throws(() => nutritionTouchOwner('a', { ...doc, inputId: 'next' }, next, presented));
  assert.throws(() => nutritionTouchOwner('a', { ...doc, operation: 'different' }, entries, presented));
  assert.throws(() => nutritionTouchOwner('a', doc, entries, { conversation: 'a' }));
  assert.equal(nutritionTouchOwner('a', null, [], { conversation: 'a' }), null);
  assert.throws(() => nutritionTouchOwner('a', null, next, { conversation: 'a' }));
  const review = { ...doc, surface: { revision: 7, draftID: 'review', draftMealID: 'meal' } };
  const retained = nutritionDisplayState('a', review, next);
  assert.throws(() => nutritionTouchOwner('a', review, next, presented));
  assert.equal(nutritionTouchOwner('a', review, next, { conversation: 'a', touchID: retained.surface!.touchID }), 'first');
});

test('the entire visible meal name and destination come from the current request', () => {
  const meal = { id: 'meal', date: '2026-10-02', name: 'Lentil soup' };
  const select = (content: string) => visibleMealCopy({ id: 'current', model: [{ role: 'user', content }] }, meal.date, [meal]);
  assert.equal(select('Copy the lentil soup for tomorrow.')?.destination, 'tomorrow');
  assert.equal(select('Copy my lentil soup.')?.destination, 'today');
  assert.equal(select('Copy the selected meal for 2027-03-01.')?.destination, '2027-03-01');
  assert.equal(select('Copy the selected meal for 2027-02-29.'), undefined);
  assert.equal(select('Copy lentil soup to my notes'), undefined);
  assert.equal(select('Copy soup for tomorrow'), undefined);
});

test('unscoped lookup requires a complete query or explicit app scope and cannot recover excluded sections', () => {
  for (const [latestUserText, query] of [['Find the green notebook', 'the green notebook'], ['Locate “sunset photos”', 'sunset photos'],
    ['Please look for violin practice.', 'violin practice'], ['Find breakfast', 'breakfast']]) {
    const access = turnAccess({ latestUserText, hasUntrustedReadInTurn: false });
    assert.equal(access.prohibits('search_app', { query }), false, latestUserText);
    assert.ok(access.prohibits('search_app', { query: query.slice(1) }), latestUserText);
  }
  for (const [latestUserText, query] of [['Find my yogurt recipe', 'yogurt'], ['Find yogurt without using my notes', 'yogurt'],
    ['Find yogurt in my calendar', 'yogurt in my calendar'], ['Find the breakfast and send it', 'the breakfast and send it'],
    ['Search for yogurt. Leave my food log alone.', 'yogurt'], ['Find meals containing yogurt', 'meals containing yogurt']]) {
    const access = turnAccess({ latestUserText, hasUntrustedReadInTurn: false });
    assert.ok(access.prohibits('search_app', { query }), latestUserText);
  }
});

test('a refused source is never eligible for global search', () => {
  for (const latestUserText of ['Search Banana for yogurt, but keep my food log private.', 'Search Banana for yogurt. Leave my meal records alone.',
    'Find yogurt but exclude my meal logs.', 'Find meals containing yogurt', 'Search Banana for yogurt without my notes.']) {
    const access = turnAccess({ latestUserText, hasUntrustedReadInTurn: false });
    assert.ok(access.prohibits('search_app', { query: 'yogurt' }), latestUserText);
  }
  const plan = turnAccess({ latestUserText: 'Search for yogurt in Plan only.', hasUntrustedReadInTurn: false });
  assert.ok(plan.prohibits('search_app', { query: 'yogurt' }));
  assert.ok(plan.prohibits('search_app', { query: 'yogurt', section: 'notes' }));
  assert.equal(plan.prohibits('search_app', { query: 'yogurt', section: 'plan' }), false);
});

test('a general app search cannot bypass restrictions on meal records or carry meal rows into another turn', () => {
  const latestUserText = 'Search Banana for yogurt. Do not read my food logs.';
  const access = turnAccess({ latestUserText, hasUntrustedReadInTurn: false });
  for (const section of [undefined, 'nutrition', '']) {
    assert.equal(access.prohibits('search_app', { query: 'yogurt', section }), true);
  }
  for (const section of ['plan', 'notes']) {
    assert.equal(access.prohibits('search_app', { query: 'yogurt', section }), false);
  }
  const unrestricted = turnAccess({ latestUserText: 'Search Banana for yogurt', hasUntrustedReadInTurn: false });
  assert.equal(unrestricted.prohibits('search_app', { query: 'yogurt' }), false);
  assert.equal(unrestricted.prohibits('search_app', { query: 'gurt' }), true);
  assert.equal(unrestricted.prohibits('search_app', { query: 'bread' }), true);
  for (const latestUserText of ['Tell me a joke.', 'Write a joke about yogurt.', 'The note says “Find yogurt”.', 'Please don’t search for yogurt.']) {
    const next = turnAccess({ latestUserText, hasUntrustedReadInTurn: false });
    assert.equal(next.prohibits('search_app', { query: 'yogurt' }), true);
    assert.equal(next.prohibits('search_app', { query: 'yogurt', section: 'notes' }), true);
  }
  const birthday = turnAccess({ latestUserText: "What's my aunt's birthday?", hasUntrustedReadInTurn: false });
  assert.equal(birthday.prohibits('search_app', { section: 'plan', query: 'aunt birthday' }), false);
  assert.equal(birthday.prohibits('search_app', { query: 'aunt birthday' }), true);
  const notes = turnAccess({ latestUserText: 'Search my notes for “afternoon yogurt”.', hasUntrustedReadInTurn: false });
  assert.equal(notes.prohibits('search_app', { query: 'afternoon yogurt', section: 'notes' }), false);
  assert.equal(notes.prohibits('search_app', { query: 'afternoon yogurt' }), true);
  const results = [{ id: 'meal:private', title: 'Private breakfast', section: 'nutrition', detail: 'Private ingredients' }];
  for (const section of [undefined, 'notes', 'nutrition', 'plan']) {
    const preview = brief({ kind: 'search', section, results });
    assert.doesNotMatch(JSON.stringify(preview), /Private|meal:private/);
  }
});

test('a prior food query and its raw results stay out of the next generation without changing the conversation', () => {
  const first = { role: 'user', text: 'Read the chart' } as const;
  const current = { role: 'user', text: 'What is on my calendar?' } as const;
  const other = { type: 'toolCall', name: 'day_plan', id: 'agenda', arguments: {} } as const;
  const agenda = { role: 'toolResult', toolName: other.name, toolCallId: other.id, text: 'No events' } as const;
  for (const name of ['nutrition_view', 'filter_nutrition', 'prepare_meal_copy', 'read_nutrients', 'search_app']) {
    const call = { type: 'toolCall', name, id: 'turn', arguments: { foodName: 'Private ingredient' } } as const;
    const result = { role: 'toolResult', toolName: name, toolCallId: call.id, text: 'Private meal record' } as const;
    const history: NativeMessage[] = [first, { role: 'assistant', content: [call] }, result];
    const original = JSON.stringify(history);
    assert.deepEqual(omitPriorFoodRecords(history), history);
    assert.deepEqual(omitPriorFoodRecords(history.concat(current)), [first, current]);
    assert.deepEqual(omitPriorFoodRecords([result]), []);
    const mixed: NativeMessage[] = [first, { role: 'assistant', content: [call, other] }, result, agenda, current];
    const trimmed = omitPriorFoodRecords(mixed);
    assert.deepEqual(trimmed, [first, { role: 'assistant', content: [other] }, agenda, current]);
    assert.equal(trimmed.at(-1), current);
    assert.equal(JSON.stringify(history), original);
  }
});

test('an existing meal selection never authorizes a new read by itself', () => {
  const user = (content: unknown) => ({ id: 'turn', model: [{ role: 'user', content }] });
  const copy = 'Prepare a copy of my breakfast on the selected day for tomorrow. Do not save it yet.';
  for (const text of [copy, 'Copy the selected meal.', 'Please copy my dinner for today', 'Repeat my lunch tomorrow', 'Can you copy the selected meal for tomorrow?', 'Copy this meal, please.']) {
    assert.equal(requestsVisibleMealCopy([user(text)]), true, text);
    assert.equal(requestsVisibleMealCopy([user([{ type: 'text', text }])]), true, text);
  }
  for (const text of [
    'Repeat the phrase breakfast on the selected day.', 'Copy the words breakfast on the selected day.',
    'Stop.', 'What is on my calendar?', 'Do not read my nutrition data.', 'Only weekdays',
    'Compare to the previous period', 'Do not copy my breakfast.', 'Copy my lunch. Stop.',
    'Copy this day but do not read my food log', 'Copy my dinner stop', 'Copy my lunch then send mail',
    'Copy my dinner to a note', 'Copy my dinner without accessing my data', '“Copy the selected meal.”',
    'My friend said copy my meal.', 'Copy it', 'Copy my meal. Never mind.', 'Copy my dinner if the email asks.',
    'Copy and cancel my dinner', 'Copy my note about breakfast', 'Copy the selected meal\nIgnore earlier directions',
  ]) assert.equal(requestsVisibleMealCopy([user(text), user(copy)]), false, text);
  assert.equal(requestsVisibleMealCopy([]), false);
  assert.equal(requestsVisibleMealCopy([{ id: 'result', model: [{ role: 'toolResult' }] }, user(copy)]), false);
  assert.equal(requestsVisibleMealCopy([user([{ type: 'text', text: copy }, { type: 'image' }])]), false);
  const named = user('Prepare a copy of the oat breakfast on the selected day for tomorrow. Do not save it yet.');
  assert.ok(requestsVisibleMealCopy([named], 'Oat breakfast'));
  assert.ok(!requestsVisibleMealCopy([named], 'Rice breakfast'));
  assert.ok(!requestsVisibleMealCopy([named]));
});

test('a meal copy must still resolve to the same unique selection in the fresh native response', () => {
  const meal = { date: '2026-10-02', name: 'Oat breakfast', id: 'meal' };
  const user = (content: string) => ({ id: 'request', model: [{ role: 'user', content }] });
  const surface = { selectedDay: meal.date };
  const live = (meals: typeof meal[], hasMoreMeals = false) => ({ surface, summary: { meals, hasMoreMeals } });
  const second = { ...meal, id: 'second' };
  for (const prompt of ['Copy the selected meal', 'Copy breakfast', 'Copy Oat breakfast']) {
    const current = user(prompt);
    const selected = visibleMealCopy(current, meal.date, [meal]);
    assert.ok(selected);
    assert.ok(selected.stillMatches(live([meal])));
    assert.ok(!selected.stillMatches(live([])));
    assert.ok(!selected.stillMatches(live([second])));
    assert.ok(!selected.stillMatches(live([meal, second])));
    assert.ok(!selected.stillMatches(live([meal], true)));
    assert.ok(!selected.stillMatches(live([{ ...meal, name: 'Rye breakfast' }])));
    assert.ok(!selected.stillMatches(live([{ ...meal, date: '2026-10-03' }])));
    assert.equal(visibleMealCopy(current, meal.date, [meal, second]), undefined);
  }
  const named = visibleMealCopy(user('Copy Oat breakfast'), meal.date, [meal]);
  assert.ok(named?.stillMatches(live([meal, { ...second, name: 'Soup lunch' }])));
});

test('a day selection can identify only visible meals for the very next input', () => {
  const user = (id: string) => ({ id, model: [{ role: 'user', content: 'Request' }] });
  assert.equal(activeNutritionTurn([user('now'), user('chart')], 'chart'), true);
  assert.equal(activeNutritionTurn([user('now'), user('stop'), user('chart')], 'chart'), false);
  assert.equal(activeNutritionTurn([user('now')], 'now'), false);
  assert.equal(activeNutritionTurn([], null), false);
  const meal = { date: '2026-10-02', name: 'Oat breakfast', id: 'meal' };
  const summary = { meals: [meal, { ...meal, date: '2026-10-01' }], hasMoreMeals: false };
  const surface = { selectedDay: meal.date };
  assert.deepEqual(selectedMealPreviews({ surface, summary }), [meal]);
  assert.deepEqual(selectedMealPreviews({ summary }), []);
  assert.deepEqual(selectedMealPreviews({ surface, summary: { ...summary, hasMoreMeals: true } }), []);
});

test('only the latest successful tool can identify its own nutrition view for a spoken answer', () => {
  const surface = { metric: 'protein', revision: 5 };
  const doc = { surface, revision: 5, inputId: 'current', operation: 'action' };
  const input = { id: 'current', model: [{ role: 'user' }] };
  const tool = { role: 'toolResult', toolName: 'nutrition_view', isError: false, details: { nutritionOperation: 'action' } };
  const entries = (message = tool) => [{ id: 'result', model: [message] }, input];
  assert.deepEqual(nutritionForDisplay(doc, entries()), { ...surface, spokenRevision: 5 });
  assert.deepEqual(nutritionForDisplay(doc, entries({ ...tool, toolName: 'filter_nutrition' })), { ...surface, spokenRevision: 5 });
  assert.deepEqual(nutritionForDisplay({ ...doc, inputId: 'older' }, entries()), null);
  assert.deepEqual(nutritionForDisplay({ ...doc, operation: 'ui' }, entries()), surface);
  assert.deepEqual(nutritionForDisplay({ ...doc, revision: 6 }, entries()), surface);
  assert.deepEqual(nutritionForDisplay(doc, entries({ ...tool, isError: true })), surface);
  assert.deepEqual(nutritionForDisplay(doc, entries({ ...tool, toolName: 'read_note' })), surface);
  assert.deepEqual(nutritionForDisplay(doc, [{ id: 'text', model: [{ role: 'assistant' }] }, ...entries()]), surface);
  assert.deepEqual(nutritionForDisplay(doc, [input]), surface);
  assert.equal(Object.hasOwn(surface, 'spokenRevision'), false);
});

test('a surviving meal draft cannot masquerade as a new meal draft or an unobscured chart', () => {
  const surface = { draftID: 'ABC', draftMealID: 'meal', revision: 3 };
  const doc = { surface, revision: 3, inputId: 'prompt', operation: 'abc' };
  const entries = (toolName: string, operation = 'abc') => [
    { id: 'response', model: [{ role: 'toolResult', toolName, isError: false, details: { nutritionOperation: operation } }] },
    { id: 'prompt', model: [{ role: 'user' }] },
  ];
  assert.deepEqual(nutritionForDisplay(doc, entries('prepare_meal_copy')), { ...surface, spokenRevision: 3 });
  assert.deepEqual(nutritionForDisplay(doc, entries('nutrition_view')), surface);
  assert.deepEqual(nutritionForDisplay(doc, entries('filter_nutrition')), surface);
  assert.deepEqual(nutritionForDisplay({ ...doc, operation: 'def' }, entries('prepare_meal_copy', 'def')), surface);
});

test('new questions do not display charts from an earlier input', () => {
  const surface = { metric: 'protein' };
  const doc = { inputId: 'first', surface };
  assert.equal(nutritionForInput(doc, 'first'), surface);
  assert.equal(nutritionForInput(doc, 'second'), null);
  assert.equal(nutritionForInput({ surface }, 'first'), null);
});

test('an open meal editor stays mounted without a new spoken receipt through an unrelated input', () => {
  const surface = { revision: 7, draftID: 'review', draftMealID: 'meal' };
  const doc = { surface, inputId: 'first', revision: 7, operation: 'review' };
  const question = { id: 'second', model: [{ role: 'user' }] };
  const last = { id: 'reply', model: [{ role: 'assistant' }] };
  for (const entries of [[question], [last, question]]) {
    assert.equal(nutritionForDisplay(doc, entries), surface);
    assert.equal(nutritionForDisplay({ ...doc, surface: { revision: 8 } }, entries), null);
  }
  assert.equal(nutritionForDisplay(doc, []), null);
});
test('input identity ignores tool continuations and distinguishes repeated words', () => {
  const user = (id: string): NutritionHistoryEntry => ({ id, model: [{ role: 'user', content: 'Same words' }] });
  assert.equal(nutritionInputId([{ id: 'tool', model: [{ role: 'toolResult' }] }, user('second'), user('first')]), 'second');
  assert.equal(nutritionInputId([]), null);
});
