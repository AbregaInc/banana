import { createToolSearchExtension, TOOL_SEARCH_TOOL_NAME } from '@earendil-works/pi-durable/tool-search';

export { TOOL_SEARCH_TOOL_NAME };

/**
 * Secondary non-Email/non-Plan domains that can be deferred on tight context
 * budgets and loaded on demand via `tool_search`.
 */
export const DEFAULT_DEFERRED_TOOLS: ReadonlySet<string> = new Set([
  'read_workouts',
  'read_sleep_health',
  'read_podcasts',
  'read_routines',
  'read_weather',
  'nutrition_view',
  'filter_nutrition',
  'read_nutrients',
  'prepare_meal',
  'prepare_meal_copy',
]);

/** Resolve configuration (`false`/`undefined`, `true`, or explicit tool list) into deferred names. */
export function resolveDeferredToolSet(setting: boolean | ReadonlyArray<string> | undefined): ReadonlySet<string> {
  if (!setting) return new Set();
  if (setting === true) return DEFAULT_DEFERRED_TOOLS;
  return new Set(setting);
}

/** Pluggable Pi Durable extension exposing `tool_search` BM25 deferred discovery. */
export function createBananaToolSearchExtension() {
  return createToolSearchExtension();
}
