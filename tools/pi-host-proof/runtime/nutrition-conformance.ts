import { BACKGROUND_CONTEXT as ctx } from '@earendil-works/chord/context';
import { createModels } from '@earendil-works/pi-ai/models';
import { fauxAssistantMessage, fauxProvider, fauxToolCall } from '@earendil-works/pi-ai/providers/faux';
import { Harness, createRegistry, type ConversationId, type ToolExecutionApi } from '@earendil-works/pi-durable';
import { SqliteStorage } from '@earendil-works/pi-durable/storage/sqlite';
import { bananaFoundationProvider } from './apple-provider.ts';
import { NativeDatabase } from './database.ts';
import { NutritionDoc, nutritionExtension, updateNutrition } from './nutrition.ts';
import { workspaceRequestText } from './workspace.ts';
import type { NativeToolInvoker } from './types.ts';

export async function runNutritionConformance() {
  const results: string[] = [];
  const check = (condition: unknown, name: string) => {
    if (!condition) throw new Error(name);
    results.push(name);
  };
  const models = createModels();
  const registry = createRegistry();
  const open = async () => Harness.open(await SqliteStorage.open(new NativeDatabase()), { models, registry }, ctx);
  let harness = await open();
  try {
    const conversation = await harness.root(ctx);
    const id = conversation.id;
    let nativeCalls = 0;
    const native: NativeToolInvoker = async ({ arguments: surface }) => {
      nativeCalls++;
      return { surface, summary: { loggedDays: 2 } };
    };
    const extension = nutritionExtension(native, () => 'schema-check', (api, context) => workspaceRequestText(harness, api, context));
    check(
      (extension.tools ?? []).every((tool) => (JSON.parse(nativeModelValidateSchema(JSON.stringify(tool.parameters))) as { ok: boolean }).ok),
      'Actual extension schema translates to Apple guided generation',
    );
    await updateNutrition(harness, id, { revision: 0, metric: 'protein', start: '2026-10-01', end: '2026-10-24' }, 'first', native, ctx);
    let doc = await harness.snapshot(NutritionDoc, id, ctx);
    check(doc?.revision === 1 && doc.surface?.metric === 'protein', 'Pi commits initial native surface');
    await updateNutrition(harness, id, { revision: 1, selectedDay: '2026-10-22' }, 'select', native, ctx);
    await updateNutrition(harness, id, { revision: 2, weekdaysOnly: true }, 'filter', native, ctx);
    doc = await harness.snapshot(NutritionDoc, id, ctx);
    check(doc?.surface?.selectedDay === null && doc.surface.weekdaysOnly && doc.surface.start === '2026-10-01', 'Filter patch preserves query and clears stale selection');
    let rejected = false;
    try {
      await updateNutrition(harness, id, { revision: 1, compare: true }, 'stale', native, ctx);
    } catch {
      rejected = true;
    }
    check(rejected, 'Old revisions cannot overwrite touch edits');
    let release: (() => void) | undefined;
    let began: (() => void) | undefined;
    const started = new Promise<void>((resolve) => {
      began = resolve;
    });
    const pending = updateNutrition(
      harness,
      id,
      { revision: 3, metric: 'fat' },
      'late',
      async (request) => {
        began?.();
        await new Promise<void>((resolve) => {
          release = resolve;
        });
        return native(request);
      },
      ctx,
    ).then(
      () => false,
      () => true,
    );
    await started;
    await updateNutrition(harness, id, { revision: 3, compare: true }, 'touch', native, ctx);
    release?.();
    check(await pending, 'Late inference loses compare-and-swap race');
    let current = true;
    const staleInput = await updateNutrition(harness, id, { revision: 4, selectedDay: '2026-10-22' }, 'stale-touch', async (request) => {
      current = false;
      return native(request);
    }, ctx, {
      inputId: 'newer',
      checkCurrent: () => {
        if (!current) throw new Error('Selection changed');
      },
    }).then(() => false, (error: unknown) => error instanceof Error && error.message === 'Selection changed');
    check(staleInput, 'A new input invalidates a pending touch even when the chart revision did not change');
    await updateNutrition(harness, id, { revision: 3, compare: true }, 'touch', native, ctx);
    doc = await harness.snapshot(NutritionDoc, id, ctx);
    check(doc?.revision === 4 && doc.surface?.metric === 'protein', 'Acknowledgement retry does not apply twice');
    const beforeSection = nativeCalls;
    const prompt = await extension.sections![0].render({ read: harness, conversationId: id } as unknown as Parameters<NonNullable<typeof extension.sections>[0]['render']>[0], ctx);
    const metadata = JSON.stringify({ surface: { revision: 4, hasDraft: false, active: false } });
    check(typeof prompt === 'string' && prompt.startsWith(`Revision 4\nCurrent native nutrition view: ${metadata}.`) && !prompt.includes('loggedDays'), 'An inactive chart exposes only the revision and display flags');
    check(nativeCalls === beforeSection, 'Rendering an inactive chart never reads food records');
    await harness.close(ctx);
    harness = await open();
    doc = await harness.snapshot(NutritionDoc, id, ctx);
    check(doc?.revision === 4 && doc.surface?.compare, 'SQLite cold reopen restores exact surface');
    const other = await harness.createConversation({ ownership: { kind: 'ownerless' } }, ctx);
    check(!(await harness.snapshot(NutritionDoc, other.id as ConversationId, ctx)), 'New conversation has no inherited active view');
    let failed = false;
    try {
      await updateNutrition(
        harness,
        id,
        { revision: 4, metric: 'fat' },
        'bad',
        async () => {
          throw new Error('Invalid native query');
        },
        ctx,
      );
    } catch {
      failed = true;
    }
    check(failed && (await harness.snapshot(NutritionDoc, id, ctx))?.revision === 4, 'Native validation failure leaves committed view unchanged');
    registry.install(extension);
    const faux = fauxProvider();
    models.setProvider(faux.provider);
    const restored = await harness.conversation(id, ctx);
    await restored!.configure({ model: { provider: 'faux', modelId: 'faux-1' } }, ctx);
    let modelCalls = 0;
    faux.setResponses([
      () => {
        modelCalls++;
        return fauxAssistantMessage([fauxToolCall('filter_nutrition', { revision: 999, changes: ['weekdays_only'] })], { stopReason: 'toolUse' });
      },
      () => {
        modelCalls++;
        return fauxAssistantMessage('Updated the view.');
      },
    ]);
    await (await restored!.submit({ type: 'input', content: 'Only weekdays', requestId: 'host-bound-revision' }, ctx)).wait(ctx);
    doc = await harness.snapshot(NutritionDoc, id, ctx);
    check(doc?.revision === 5 && doc.surface?.weekdaysOnly, 'Public generation hooks bind execution metadata instead of trusting model revision');
    check(modelCalls === 1, 'Pi terminate control completes a native view without a second generation');
    const startedLate = new Promise<void>((resolve) => {
      began = resolve;
    });
    faux.setResponses([
      async () => {
        began?.();
        await new Promise<void>((resolve) => {
          release = resolve;
        });
        return fauxAssistantMessage([fauxToolCall('filter_nutrition', { changes: ['all_days'] })], { stopReason: 'toolUse' });
      },
      fauxAssistantMessage('The view changed.'),
    ]);
    const late = await restored!.submit({ type: 'input', content: 'Include weekends', requestId: 'late-model-view' }, ctx);
    await startedLate;
    await updateNutrition(harness, id, { revision: 5, compare: false }, 'newer-touch', native, ctx);
    release?.();
    await late.wait(ctx);
    doc = await harness.snapshot(NutritionDoc, id, ctx);
    check(doc?.revision === 6 && doc.surface?.weekdaysOnly && !doc.surface.compare, 'Captured model basis cannot overwrite a touch made during inference');
    const draftID = 'a3a38a30-85ce-4bdb-8740-205576446310';
    await updateNutrition(harness, id, { revision: 6, draftMealID: 'meal-source', draftDate: '2026-10-25' }, draftID, native, ctx);
    doc = await harness.snapshot(NutritionDoc, id, ctx);
    check(doc?.surface?.draftID === draftID, 'Meal draft save identity is committed by Pi before review');
    await updateNutrition(harness, id, { revision: 7, draftMealID: null, draftDate: null }, 'dismiss', native, ctx);
    check(!(await harness.snapshot(NutritionDoc, id, ctx))?.surface?.draftID, 'Dismissing a draft removes its active save identity');
    const beforeQuestion = JSON.stringify(await harness.snapshot(NutritionDoc, id, ctx));
    modelCalls = 0;
    faux.setResponses([
      () => {
        modelCalls++;
        return fauxAssistantMessage([fauxToolCall('nutrition_view', { metric: 'protein', responseMode: 'answer' })], { stopReason: 'toolUse' });
      },
      () => {
        modelCalls++;
        return fauxAssistantMessage('Only two days were logged; the remaining days are unknown.');
      },
    ]);
    await (await restored!.submit({ type: 'input', content: 'How much protein did I log?', requestId: 'nutrition-question' }, ctx)).wait(ctx);
    check(modelCalls === 2, 'Nutrition facts continue to a written answer rather than terminating at the tool');
    check(JSON.stringify(await harness.snapshot(NutritionDoc, id, ctx)) === beforeQuestion, 'Reading nutrition facts does not replace or revise the saved chart');
    let appleCalls = 0;
    models.setProvider(
      bananaFoundationProvider({
        generate: async () => {
          appleCalls++;
          return appleCalls === 1
            ? {
                content: [
                  {
                    type: 'toolCall',
                    id: 'fixture-selection',
                    name: 'select_capability',
                    arguments: { requestSummary: 'Assess an unavailable nutrient', requirements: [], needsUnavailableData: false, operation: 'nutrition_view', section: 'nutrition' },
                  },
                ],
              }
            : { content: [{ type: 'toolCall', id: 'fixture-chart', name: 'nutrition_view', arguments: { metric: 'protein', period: 'this_month', metricEvidence: 'protein' } }] };
        },
      }),
    );
    await restored!.configure({ model: { provider: 'apple-foundation', modelId: 'on-device' } }, ctx);
    await (await restored!.submit({ type: 'input', content: 'Have I had enough choline this week?', requestId: 'application-apple-boundary' }, ctx)).wait(ctx);
    const entries = await restored!.entries({}, 100, undefined, ctx);
    const reply = entries.items
      .flatMap((entry) => entry.model ?? [])
      .filter((message) => message.role === 'assistant')
      .flatMap((message) => message.content)
      .filter((part): part is { type: 'text'; text: string } => part.type === 'text')
      .map((part) => part.text)
      .join(' ');
    check(appleCalls === 2 && reply.includes('does not match the requested nutrient'), 'iOS application provider rejects the real protein substitution before executing a view tool');
    check(JSON.stringify(await harness.snapshot(NutritionDoc, id, ctx)) === beforeQuestion, 'Rejected iOS model substitution preserves the saved chart');
    let nutrientCalls = 0;
    const nutrientExtension = nutritionExtension(async (request) => {
      if (request.name !== 'read_nutrients') return native(request);
      check(request.name === 'read_nutrients' && request.arguments.nutrient === 'choline', 'Nutrient tool passes the requested nutrient to the native bridge');
      nutrientCalls++;
      return { nutrient: { key: 'choline', unit: 'mg' }, estimateFromLoggedFoods: 125, quantifiedItems: 2, unknownItems: 1, fullDietCoverageKnown: false };
    }, () => 'nutrient-check', (api, context) => workspaceRequestText(harness, api, context));
    registry.install(nutrientExtension);
    models.setProvider(faux.provider);
    await restored!.configure({ model: { provider: 'faux', modelId: 'faux-1' } }, ctx);
    modelCalls = 0;
    faux.setResponses([
      () => {
        modelCalls++;
        return fauxAssistantMessage([fauxToolCall('read_nutrients', { nutrient: 'choline', period: 'last_7_days' })], { stopReason: 'toolUse' });
      },
      () => {
        modelCalls++;
        return fauxAssistantMessage('The logged foods provide an estimated 125 mg; one item is unknown, so full intake is not established.');
      },
    ]);
    await (await restored!.submit({ type: 'input', content: 'How much choline did I log?', requestId: 'nutrient-read' }, ctx)).wait(ctx);
    check(nutrientCalls === 1 && modelCalls === 2, 'Nutrient facts continue to a written answer after one native read');
    check(JSON.stringify(await harness.snapshot(NutritionDoc, id, ctx)) === beforeQuestion, 'Nutrient reading preserves the saved chart and revision');
    const replayId = other.id as ConversationId;
    const range = { start: '2026-12-21', end: '2026-12-27' };
    await updateNutrition(harness, replayId, { revision: 0, ...range, weekdaysOnly: true, compare: true, metric: 'calories' }, 'chart', native, ctx);
    let replayOwner = 'food-query';
    const lookup = nutritionExtension(
      async ({ arguments: surface }) => ({
        surface, summary: { meals: [], loggedTotal: 0, loggedDays: 0, fictionalSampleMealsInResults: 0, hasMoreMeals: false },
      }),
      () => 'search', async () => 'Find my logged meals containing oats from 2026-12-21 to 2026-12-27',
      async () => {}, async () => replayOwner, undefined, async () => ({ active: true }),
    ).tools!.find((tool) => tool.name === 'nutrition_view')!;
    const api = {
      conversationId: replayId,
      snapshot: harness.snapshot.bind(harness),
      commit: harness.commit.bind(harness),
      memo: async () => 'search',
    } as unknown as ToolExecutionApi;
    const search = () => lookup.execute!({ revision: 1, foodName: 'oats', responseMode: 'answer' }, api, ctx);
    const once = await search();
    const committed = await harness.snapshot(NutritionDoc, replayId, ctx);
    check(committed?.surface?.metric === 'calories' && committed.surface.weekdaysOnly && committed.surface.compare &&
      committed.surface.search === 'oats' && committed.surface.start === range.start && committed.surface.end === range.end,
    'Repeating a date range on a search preserves the active chart filters');
    const again = await search();
    check(JSON.stringify(once) === JSON.stringify(again) && JSON.stringify(await harness.snapshot(NutritionDoc, replayId, ctx)) === JSON.stringify(committed),
      'Replaying a committed lookup verifies the answer without writing the chart twice');
    replayOwner = 'next-input';
    let refused = false;
    try {
      await search();
    } catch {
      refused = true;
    }
    check(refused, 'A replay cannot attach the old answer to a later input');
    return { passed: true, results };
  } finally {
    await harness.close(ctx);
  }
}
