import { createToolSearchExtension, TOOL_SEARCH_TOOL_NAME } from '@earendil-works/pi-durable/tool-search';

export { TOOL_SEARCH_TOOL_NAME };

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

export function resolveDeferredToolSet(setting: boolean | ReadonlyArray<string> | undefined): ReadonlySet<string> {
  if (!setting) return new Set();
  if (setting === true) return DEFAULT_DEFERRED_TOOLS;
  return new Set(setting);
}

export function createBananaToolSearchExtension() {
  return createToolSearchExtension();
}
