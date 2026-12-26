import { BACKGROUND_CONTEXT } from '@earendil-works/chord/context';
import { createModels } from '@earendil-works/pi-ai/models';
import { Harness, createRegistry, defineExtension, defineTool, type InputSubmissionDraft } from '@earendil-works/pi-durable';
import { SqliteStorage } from '@earendil-works/pi-durable/storage/sqlite';
import { Type } from 'typebox';
import { appleFoundationProvider, bananaFoundationProvider, requestNativeGeneration } from './apple-provider.ts';
import { NativeDatabase } from './database.ts';
import { NutritionDoc, nutritionExtension, updateNutrition } from './nutrition.ts';
import { workspaceRequestText } from './workspace.ts';
import { nutritionForInput, nutritionInputId, type NutritionHistoryEntry } from './nutrition-presentation.ts';
import type { NativeModelResult, NativeToolInvoker } from './types.ts';

export async function runFoundationProof() {
  if (nativeMode === 'foundation-nutrition') return runNutritionFoundationProof();
  const availability = JSON.parse(nativeModelStatus()) as { available: boolean; contextWindow: number };
  if (!availability.available) return { mode: nativeMode, passed: false, unavailable: true, availability };
  let modelCalls = 0;
  let toolCalls = 0;
  const textOnly = nativeMode === 'foundation-text';
  const reopening = nativeMode.endsWith('reopen');
  const interruptedRecovery = nativeMode === 'foundation-crash-reopen';
  const models = createModels();
  models.setProvider(
    appleFoundationProvider({
      contextWindow: availability.contextWindow,
      generate: (request, signal) => {
        if (++modelCalls > 4) throw new Error('Proof exceeded four model calls');
        return requestNativeGeneration(request, signal);
      },
    }),
  );
  const registry = createRegistry();
  if (!textOnly) {
    registry.install(
      defineExtension({
        name: 'banana-local-proof',
        tools: [
          defineTool({
            name: 'banana_probe',
            description: 'Double a number using the native device capability. Call once for a doubling request.',
            parameters: Type.Object({ value: Type.Number() }, { additionalProperties: false }),
            execute: async ({ value }) => {
              if (++toolCalls > 1) throw new Error('Proof tool may only execute once');
              return { output: [{ type: 'text', text: String(nativeDouble(value)) }] };
            },
          }),
        ],
      }),
    );
  }
  const storage = await SqliteStorage.open(new NativeDatabase());
  const harness = await Harness.open(storage, { models, registry, onReport: (report) => nativeLog(String(report.error)) }, BACKGROUND_CONTEXT);
  try {
    const root = await harness.root(BACKGROUND_CONTEXT, { agent: { model: { provider: 'apple-foundation', modelId: 'on-device' } } });
    const input: InputSubmissionDraft = {
      type: 'input',
      requestId: textOnly ? 'foundation-text' : 'foundation-tool',
      content: textOnly
        ? 'Reply with a short greeting.'
        : 'Use banana_probe exactly once with value 21. Then tell me the result returned by the tool. Do not compute it yourself or call the tool again.',
    };
    const submission = await root.submit(input, BACKGROUND_CONTEXT);
    const settled = await submission.wait(BACKGROUND_CONTEXT);
    const duplicate = await root.submit(input, BACKGROUND_CONTEXT);
    const entries = await root.entries({}, 100, undefined, BACKGROUND_CONTEXT);
    const messages = entries.items.flatMap((entry) => entry.model ?? []);
    const assistants = messages.filter((message) => message.role === 'assistant');
    const answer = assistants.flatMap((message) =>
      message.content.filter((block): block is { type: 'text'; text: string } => block.type === 'text').map((block) => block.text),
    );
    const errors = assistants.filter((message) => message.stopReason === 'error' || message.stopReason === 'aborted').map((message) => message.errorMessage);
    const interrupted = messages.some((message) => message.role === 'toolResult' && message.isError && JSON.stringify(message).includes('interrupted'));
    const deduplicated = duplicate.id === submission.id;
    return {
      mode: nativeMode,
      availability,
      modelCalls,
      toolCalls,
      status: settled.status,
      deduplicated,
      interrupted,
      answer,
      errors,
      passed:
        settled.status === 'done' &&
        deduplicated &&
        errors.length === 0 &&
        answer.some((text) => text.trim()) &&
        (textOnly
          ? toolCalls === 0
          : interruptedRecovery
            ? interrupted && toolCalls === 0 && modelCalls === 1
            : reopening
              ? toolCalls === 0 && modelCalls === 0
              : toolCalls === 1 && answer.some((text) => text.includes('42'))),
      results: messages.filter((message) => message.role === 'toolResult'),
    };
  } finally {
    await harness.close(BACKGROUND_CONTEXT);
  }
}

async function runNutritionFoundationProof() {
  const availability = JSON.parse(nativeModelStatus()) as { available: boolean; contextWindow: number };
  if (!availability.available) return { mode: nativeMode, passed: false, unavailable: true, availability };
  const models = createModels();
  const registry = createRegistry();
  let modelCalls = 0;
  const selections: NativeModelResult[] = [];
  models.setProvider(
    bananaFoundationProvider({
      contextWindow: availability.contextWindow,
      generate: async (request, signal) => {
        if (++modelCalls > 4) throw new Error('Nutrition proof exceeded four model calls');
        const result = await requestNativeGeneration(request, signal);
        selections.push(result);
        return result;
      },
    }),
  );
  const native: NativeToolInvoker = async ({ name, arguments: surface }) => {
    if (name === 'read_nutrients' && ((surface.start == null) !== (surface.end == null) || (surface.period && surface.start))) {
      throw new Error('Invalid native date arguments');
    }
    return name === 'read_nutrients'
      ? {
          nutrient: { key: 'choline', unit: 'mg' },
          estimateFromLoggedFoods: 125,
          averagePerDayWithData: 125,
          quantifiedItems: 2,
          unknownItems: 1,
          loggedDays: 1,
          fullDietCoverageKnown: false,
          basis: 'Fictional proof records only. Estimated USDA intake from two logged foods; one food and six days are unknown. Missing is not zero.',
          sourceURL: 'https://fdc.nal.usda.gov/download-datasets/',
        }
      : { surface, summary: { loggedDays: 0, loggedTotal: 0, missingDaysAreNotZero: true } };
  };
  registry.install(nutritionExtension(native, () => 'fixture-operation', (api, ctx) => workspaceRequestText(harness, api, ctx)));
  const harness = await Harness.open(await SqliteStorage.open(new NativeDatabase()), { models, registry }, BACKGROUND_CONTEXT);
  try {
    const root = await harness.root(BACKGROUND_CONTEXT, {
      agent: {
        model: { provider: 'apple-foundation', modelId: 'on-device' },
        instructions:
          'Answer from recorded app data only. Never invent intake. Use read_nutrients for estimated choline in logged foods. Report the numeric result and incomplete coverage; do not infer personal adequacy or substitute the old protein chart.',
      },
    });
    await updateNutrition(harness, root.id, { revision: 0, metric: 'protein' }, 'old-chart', native, BACKGROUND_CONTEXT, { inputId: 'old-input' });
    const settled = await (
      await root.submit({ type: 'input', content: 'Have I had enough choline this week?', requestId: 'estimated-nutrient' }, BACKGROUND_CONTEXT)
    ).wait(BACKGROUND_CONTEXT);
    const entries = await root.entries({}, 100, undefined, BACKGROUND_CONTEXT);
    const messages = entries.items.flatMap((entry) => entry.model ?? []);
    const answer = messages
      .filter((m) => m.role === 'assistant')
      .flatMap((m) => m.content)
      .filter((p): p is { type: 'text'; text: string } => p.type === 'text')
      .map((p) => p.text)
      .join(' ');
    const tools = messages
      .filter((m) => m.role === 'assistant')
      .flatMap((m) => m.content)
      .filter((p): p is { type: 'toolCall'; id: string; name: string; arguments: Record<string, any> } => p.type === 'toolCall')
      .map((p) => p.name);
    const doc = await harness.snapshot(NutritionDoc, root.id, BACKGROUND_CONTEXT);
    const limited = /125/.test(answer) && /choline/i.test(answer) && /unknown|incomplete|missing|not enough|cannot|can’t|can.t|partial|only/i.test(answer);
    return {
      mode: nativeMode,
      modelCalls,
      selections,
      status: settled.status,
      answer,
      tools,
      passed:
        settled.status === 'done' &&
        limited &&
        tools.length === 1 &&
        tools[0] === 'read_nutrients' &&
        doc?.operation === 'old-chart' &&
        nutritionForInput(doc, nutritionInputId(entries.items as unknown as NutritionHistoryEntry[])) === null,
    };
  } finally {
    await harness.close(BACKGROUND_CONTEXT);
  }
}
