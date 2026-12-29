import type { Context } from '@earendil-works/chord/context';
import {
  defineDoc,
  defineExtension,
  defineTool,
  GenerationTask,
  hook,
  section,
  type ConversationId,
  type Harness,
  type JsonObject,
  type ToolExecutionApi,
  type ToolExecutionResult,
} from '@earendil-works/pi-durable';
import { getCurrentSystemMessage } from '@earendil-works/pi-ai/utils/transcript';
import { Type, type Static, type TProperties } from 'typebox';
import type { NativeToolInvoker } from './types.ts';
import type { MealPreview } from './nutrition-presentation.ts';
import { foodRange, hasMealReview, localDay, mealLookupAnswer, mealScopeMatches, nutritionAggregate, permitsFoodRead, requestsFoodAnswer, retainedMealMessage } from './nutrition-presentation.ts';
import { WorkspaceDoc } from './workspace.ts';

export type NutritionDocState = {
  revision: number;
  surface: JsonObject | null;
  operation: string | null;
  inputId: string | null;
};

type NutritionOwner = Pick<Harness, 'snapshot' | 'commit'>;

export interface NutritionValidatedResult {
  surface: JsonObject;
  [key: string]: unknown;
}

export const NutritionDoc = defineDoc<NutritionDocState>({
  kind: 'banana.nutrition-surface',
  version: 1,
  scope: 'conversation',
  history: 'latest',
  fork: 'current',
  initial: () => ({ revision: 0, surface: null, operation: null, inputId: null }),
  checkpointWhen: () => true,
});

const fields = {
  period: Type.Optional(Type.String({ enum: ['this_week', 'last_week', 'this_month', 'last_month', 'last_7_days', 'last_30_days'], description: 'Use for relative calendar requests; native code resolves dates. this_month starts on the first of this month.' })),
  metric: Type.Optional(Type.String({ enum: ['protein', 'calories', 'carbs', 'fat'], description: 'The nutrient to chart. A nutrient is not a food-name search.' })),
  start: Type.Optional(Type.String()),
  end: Type.Optional(Type.String()),
  weekdaysOnly: Type.Optional(Type.Boolean()),
  compare: Type.Optional(Type.Boolean()),
  search: Type.Optional(Type.String({ description: 'Only explicitly requested food or meal names, such as yogurt. Empty means all foods. Never use nutrient names or date words as a food search.' })),
  selectedDay: Type.Optional(Type.String({ description: 'Use an empty string to clear this field.' })),
  draftMealID: Type.Optional(Type.String({ description: 'Use an empty string to clear this field.' })),
  draftDate: Type.Optional(Type.String({ description: 'Use an empty string to clear this field.' })),
  draftRelativeDay: Type.Optional(Type.String()),
};

export async function updateNutrition(
  owner: NutritionOwner,
  conversationId: ConversationId,
  patch: Record<string, unknown>,
  operation: string,
  nativeTool: NativeToolInvoker,
  ctx: Context,
  { readOnly = false, inputId = null, stillMatches, fresh = false, checkCurrent, verifyLookup }: {
    verifyLookup?: (result: NutritionValidatedResult) => void;
    checkCurrent?: () => void;
    readOnly?: boolean;
    fresh?: boolean;
    inputId?: string | null;
    stillMatches?: (result: NutritionValidatedResult) => boolean;
  } = {},
): Promise<unknown> {
  const before = await owner.snapshot(NutritionDoc, conversationId, ctx);
  checkCurrent?.();
  if (before?.operation === operation) return before.surface;
  const revision = before?.revision ?? 0;
  if (patch.revision !== revision) throw new Error('The view changed. Read the current nutrition view and try again.');
  const now = new Date();
  const start = new Date(now);
  start.setDate(1);
  const surface: Record<string, unknown> = {
    metric: 'protein',
    start: localDay(start),
    end: localDay(now),
    weekdaysOnly: false,
    compare: false,
    search: '',
    ...(!fresh ? before?.surface : null),
  };
  delete surface.period;
  for (const key of Object.keys(fields)) if (Object.hasOwn(patch, key)) surface[key] = patch[key];
  if (['period', 'start', 'end', 'weekdaysOnly', 'search'].some((key) => Object.hasOwn(patch, key))) {
    if (!Object.hasOwn(patch, 'selectedDay')) surface.selectedDay = null;
    if (!Object.hasOwn(patch, 'draftMealID')) {
      surface.draftMealID = null;
      surface.draftDate = null;
    }
  }
  for (const key of ['selectedDay', 'draftMealID', 'draftDate']) if (surface[key] === '') surface[key] = null;
  if (surface.draftMealID && Object.hasOwn(patch, 'draftMealID')) surface.draftID = operation;
  if (!surface.draftMealID) delete surface.draftID;
  surface.revision = revision + 1;
  const validated = (await nativeTool({ name: 'nutrition_view', arguments: surface }, ctx.abortSignal)) as NutritionValidatedResult;
  if (verifyLookup) {
    if (!validated?.surface || !mealScopeMatches(surface, validated.surface, now)) {
      throw new Error('The returned meal search did not match the requested time range and filters.');
    }
    verifyLookup(validated);
  }
  if (readOnly) return validated;
  if (stillMatches && (!stillMatches(validated) || validated.surface.draftMealID !== surface.draftMealID ||
      typeof validated.surface.draftID !== 'string' || validated.surface.draftID.toLowerCase() !== operation.toLowerCase())) {
    throw new Error('The selected meal changed. Select it again before preparing a copy.');
  }
  await owner.commit(async (tx) => {
    const doc = await tx.doc(NutritionDoc, conversationId);
    checkCurrent?.();
    if (doc.operation === operation) return;
    if (doc.revision !== revision) throw new Error('The view changed while interpreting this request. Try again.');
    doc.revision = surface.revision as number;
    doc.surface = validated.surface;
    doc.operation = operation;
    doc.inputId = inputId;
  }, ctx);
  return validated;
}

export function nutritionExtension(
  nativeTool: NativeToolInvoker,
  uuid: () => string,
  requestText: (api: ToolExecutionApi, ctx: Context) => Promise<string>,
  presented: (api: ToolExecutionApi, ctx: Context, operation: string, previous: string | null, result: unknown) => Promise<void> = async () => {},
  currentInput: (api: ToolExecutionApi, ctx: Context) => Promise<string | null> = async () => null,
  deferredTools?: ReadonlySet<string>,
  followUp?: (id: ConversationId, doc: NutritionDocState, ctx: Context) => Promise<{
    active: boolean;
    meal?: MealPreview;
    destination?: string;
    stillMatches?: (result: NutritionValidatedResult) => boolean;
  }>,
) {
  const names = new Set(['nutrition_view', 'filter_nutrition', 'prepare_meal_copy']);
  const registered = <T extends TProperties>(
    name: string,
    description: string,
    parameters: T,
    patch: (args: Static<ReturnType<typeof Type.Object<T>>>) => Record<string, unknown>,
  ) =>
    defineTool({
      name,
      description,
      parameters: Type.Object(
        {
          ...parameters,
          revision: Type.Optional(Type.Integer({ description: 'Host metadata; omit.' })),
          responseMode: Type.Optional(Type.String({ enum: ['view', 'answer', 'chart_total'], description: 'Host response metadata; omit.' })),
        },
        { additionalProperties: false },
      ),
      replay: 'safe',
      ...(deferredTools?.has(name) ? { deferred: true as const } : {}),
      execute: async (args, api, ctx): Promise<ToolExecutionResult> => {
        const typedArgs = args as { revision?: number; responseMode?: string } & Record<string, unknown>;
        const total = name === 'nutrition_view' && typedArgs.responseMode === 'chart_total';
        const instruction = await requestText(api, ctx);
        const lookup = name === 'nutrition_view' && !!typedArgs.foodName;
        const doc = await api.snapshot(NutritionDoc, api.conversationId, ctx);
        const operation = await api.memo('nutrition-operation', uuid(), ctx);
        const inputId = await currentInput(api, ctx);
        const replay = !!doc?.surface && doc.operation === operation;
        if (replay && (!inputId || inputId !== doc.inputId || typedArgs.revision !== doc.revision - 1)) {
          throw new Error('The meal request changed. Check the current chart.');
        }
        const scoped = replay || (lookup && doc?.surface && !hasMealReview(doc.surface) && followUp
          ? (await followUp(api.conversationId, doc, ctx)).active : false);
        if (name !== 'prepare_meal_copy' && !permitsFoodRead(name, typedArgs, instruction, scoped)) {
          throw new Error('Ask which nutrition records to check before reading them.');
        }
        const range = name === 'nutrition_view' && !total ? foodRange(instruction) : {};
        if (!range) throw new Error('Choose a single date range for the nutrition records.');
        if (replay && doc.surface) {
          if (!lookup) {
            return {
              output: [{ type: 'text', text: 'The chart is already up to date.' }],
              details: { nutritionOperation: operation },
              control: { terminate: true },
            };
          }
          const search = String(typedArgs.foodName).trim().toLowerCase();
          if (doc.surface.search !== search) throw new Error('The meal search changed. Check the current chart.');
          const freshResult = await nativeTool({ name: 'nutrition_view', arguments: doc.surface }, ctx.abortSignal) as NutritionValidatedResult;
          const lookupResult = mealLookupAnswer({ foodName: search, revision: typedArgs.revision }, freshResult);
          const latest = await api.snapshot(NutritionDoc, api.conversationId, ctx);
          if (lookupResult.unverified || !mealScopeMatches(doc.surface, freshResult.surface) ||
              latest?.operation !== operation || latest.inputId !== inputId || await currentInput(api, ctx) !== inputId) {
            throw new Error('The meal search changed. Check the current chart.');
          }
          return {
            output: [{ type: 'text', text: 'The local meal search has finished.' }],
            details: { mealLookup: lookupResult, nutritionOperation: operation },
            control: { terminate: true },
          };
        }
        const workspace = lookup ? await api.snapshot(WorkspaceDoc, api.conversationId, ctx) : null;
        const keepEditor = lookup && !!(workspace?.action || workspace?.actions?.length);
        const readOnly = total || keepEditor || (name === 'nutrition_view' && requestsFoodAnswer(instruction));
        const fresh = name === 'nutrition_view' && !total && !scoped;
        if ((!readOnly || lookup) && name !== 'prepare_meal_copy' && doc?.operation && hasMealReview(doc.surface)) {
          return {
            output: [{ type: 'text', text: retainedMealMessage }],
            details: { retainedNutritionDraft: doc.operation },
            control: { terminate: true },
          };
        }
        let stillMatches: ((result: NutritionValidatedResult) => boolean) | undefined;
        let selectedMealID: string | undefined;
        if ((total || name === 'prepare_meal_copy') && !followUp) throw new Error('Open the nutrition chart first.');
        if (followUp && (total || name === 'filter_nutrition' || name === 'prepare_meal_copy')) {
          const visible = doc?.surface && await followUp(api.conversationId, doc, ctx);
          if (!visible?.active) throw new Error('Open the nutrition chart again before changing it.');
          if (name === 'prepare_meal_copy') {
            if (!visible.meal || typeof typedArgs.mealID !== 'string' || visible.meal.id.toLowerCase() !== typedArgs.mealID.toLowerCase() || !visible.stillMatches || !visible.destination) {
              throw new Error('Select a single matching meal before preparing a copy.');
            }
            selectedMealID = visible.meal.id;
            const { destination, stillMatches: matchesSelection } = visible;
            const relative = destination === 'today' || destination === 'tomorrow';
            if (relative ? typedArgs.day !== destination || typedArgs.date != null
              : typedArgs.day !== 'date' || typedArgs.date !== destination) {
              throw new Error('The draft date does not match the requested day.');
            }
            const date = new Date();
            if (destination === 'tomorrow') date.setDate(date.getDate() + 1);
            const expected = relative ? localDay(date) : destination;
            stillMatches = (result) => result.surface.draftDate === expected && matchesSelection(result);
          }
        }
        const changes = total ? {} : patch(args as Static<ReturnType<typeof Type.Object<T>>>);
        if (selectedMealID) changes.draftMealID = selectedMealID;
        if (lookup) changes.search = String(typedArgs.foodName).trim().toLowerCase();
        if (fresh || lookup) {
          delete changes.period;
          delete changes.start;
          delete changes.end;
          Object.assign(changes, range);
        }
        let mealLookup: ReturnType<typeof mealLookupAnswer> | undefined;
        const verifyLookup = lookup ? (data: NutritionValidatedResult) => {
          mealLookup = mealLookupAnswer({ foodName: changes.search, revision: typedArgs.revision }, data);
          if (mealLookup.unverified) throw new Error(mealLookup.text);
        } : undefined;
        const result = await updateNutrition(
          api,
          api.conversationId,
          { ...changes, revision: typedArgs.revision },
          operation,
          nativeTool,
          ctx,
          { readOnly, inputId, stillMatches, fresh, verifyLookup },
        );
        if (lookup) {
          if (!mealLookup) throw new Error('The meal search has no verified result.');
          return {
            output: [{ type: 'text', text: 'The local meal search has finished.' }],
            details: readOnly ? { mealLookup } : { mealLookup, nutritionOperation: operation },
            control: { terminate: true },
          };
        }
        if (readOnly) {
          const { surface, summary } = result as { surface: JsonObject; summary: JsonObject };
          const aggregate = nutritionAggregate(surface, summary, instruction);
          return { output: [{ type: 'text', text: JSON.stringify(aggregate) }] };
        }
        await presented(api, ctx, operation, name === 'filter_nutrition' ? doc?.operation ?? null : null, result);
        return { output: [{ type: 'text', text: JSON.stringify(result) }], details: { nutritionOperation: operation }, control: { terminate: true } };
      },
    });
  return defineExtension({
    name: 'banana-nutrition',
    hooks: [
      hook(GenerationTask, {
        beforeRequest: async ({ messages }, api, ctx) => {
          const text = getCurrentSystemMessage(messages)?.sections?.['nutrition-view'] ?? '';
          const match = text.match(/^(?:<nutrition-view>\n)?Revision (\d+)\n/);
          if (match) await api.memo('banana-nutrition-basis', Number(match[1]), ctx);
        },
        afterResponse: async (message, api, ctx) => {
          const revision = await api.memo<number>('banana-nutrition-basis', ctx);
          for (const part of message.content) {
            if (part.type === 'toolCall' && names.has(part.name)) {
              if (!Number.isSafeInteger(revision)) throw new Error('Nutrition request has no captured view revision.');
              part.arguments = { ...part.arguments, revision: revision! };
            }
          }
        },
      }),
    ],
    sections: [
      section('nutrition-view', async ({ read, conversationId }, ctx) => {
        const doc = await read.snapshot(NutritionDoc, conversationId, ctx);
        let active: unknown = { revision: doc?.revision ?? 0 };
        if (doc?.surface) {
          const hasDraft = hasMealReview(doc.surface);
          const visible = !hasDraft && followUp ? await followUp(conversationId, doc, ctx) : undefined;
          const surface = { revision: doc.revision, hasDraft, active: !!visible?.active };
          active = visible?.meal ? { surface, meals: [visible.meal] } : { surface };
        }
        return (
          `Revision ${doc?.revision ?? 0}\nCurrent native nutrition view: ` +
          JSON.stringify(active) +
          '. nutrition_view opens charts or searches food names. filter_nutrition changes only requested filters. ' +
          'prepare_meal_copy creates a review draft using an actual visible meal ID; it never saves. ' +
          'For repeat/add-again meal requests, use prepare_meal_copy directly with the most recent matching visible meal ID; do not search again when matching IDs are already listed. Default to today unless another date is requested. ' +
          'The host manages revision metadata. Dates are local and inclusive; period computes relative ranges natively. ' +
          'Explicit view actions end the turn because the native interface is the answer. Nutrition questions read facts without opening a chart and must continue to a written answer. Calories and macros are recorded. read_nutrients estimates choline, fiber, vitamins and minerals from USDA-linked foods with logged weights. It reports missing data explicitly and never opens a chart. Use it before answering micronutrient questions. Cite its source/reference links. Estimates, missing foods/days and supplements cannot establish complete intake or a diagnosis; do not infer age, sex or pregnancy/lactation status or select a personal target without that context. If sampleData is true, describe sample results rather than personal intake. Do not prescribe supplements or doses from an incomplete log. Never substitute a different nutrient. For explanations, use current native facts and reply directly. Missing prior logs cannot establish equal or zero intake. Never claim a meal draft exists unless the result contains draftMealID and draftDate.'
        );
      }),
    ],
    tools: [
      defineTool({
        name: 'read_nutrients',
        description: 'Read USDA-based estimates of a named nutrient from logged foods and their portion weights. Use the nutrient phrase verbatim from the current request. Includes coverage, missing items/days and sources; never changes a chart or saves a record.',
        parameters: Type.Object(
          {
            nutrient: Type.String({ description: 'The nutrient phrase verbatim from the request; native validation limits length to 80 characters.' }),
            period: Type.Optional(Type.String({ enum: ['this_week', 'last_week', 'this_month', 'last_month', 'last_7_days', 'last_30_days'], description: 'Only use a period requested by the person. Omit for the default last seven days.' })),
            start: Type.Optional(Type.String()),
            end: Type.Optional(Type.String()),
          },
          { additionalProperties: false },
        ),
        replay: 'safe',
        ...(deferredTools?.has('read_nutrients') ? { deferred: true as const } : {}),
        execute: async (args, api, ctx) => {
          const instruction = await requestText(api, ctx);
          if (!permitsFoodRead('read_nutrients', args, instruction)) {
            throw new Error('Name the nutrient you want to check in your logged foods.');
          }
          const range = foodRange(instruction);
          if (!range) throw new Error('Choose a single date range for the nutrition records.');
          const result = await nativeTool({ name: 'read_nutrients', arguments: { nutrient: args.nutrient, ...range } }, ctx.abortSignal);
          return { output: [{ type: 'text', text: typeof result === 'string' ? result : JSON.stringify(result) }] };
        },
      }),
      registered(
        'nutrition_view',
        'Show a nutrition chart or find logged meals. Nutrients use metric; foodName is only an explicitly named food (e.g. yogurt), never a nutrient. Omitted fields keep the current view.',
        { metric: fields.metric, period: fields.period, start: fields.start, end: fields.end, foodName: fields.search },
        (args) => ({ ...args, ...(Object.hasOwn(args, 'foodName') ? { search: args.foodName } : {}) }),
      ),
      registered(
        'filter_nutrition',
        'Update the current chart filters. Choose only changes requested by the person. Use compare_previous to compare the preceding period.',
        { changes: Type.Array(Type.String({ enum: ['weekdays_only', 'all_days', 'compare_previous', 'stop_comparing'] })) },
        (args) => {
          if (
            !args.changes.length ||
            args.changes.length > 2 ||
            (args.changes.includes('weekdays_only') && args.changes.includes('all_days')) ||
            (args.changes.includes('compare_previous') && args.changes.includes('stop_comparing'))
          ) {
            throw new Error('Choose one change for each filter.');
          }
          const patch: Record<string, boolean> = {};
          for (const change of args.changes) {
            if (change === 'weekdays_only' || change === 'all_days') patch.weekdaysOnly = change === 'weekdays_only';
            else patch.compare = change === 'compare_previous';
          }
          return patch;
        },
      ),
      registered(
        'prepare_meal_copy',
        'Prepare a copy of an existing logged meal for native review. For repeat/add-again requests with no date, use today. Use an actual mealID from current native data. This opens a draft and does not save or change chart filters.',
        {
          mealID: Type.String(),
          day: Type.String({ enum: ['today', 'tomorrow', 'date'], description: 'Use today when the person asks to repeat a meal without specifying a date. Use tomorrow or date only when requested.' }),
          date: Type.Optional(Type.String({ description: 'YYYY-MM-DD, required only when day is date.' })),
        },
        (args) => ({ draftMealID: args.mealID, draftRelativeDay: args.day, draftDate: args.date ?? null }),
      ),
    ],
  });
}
