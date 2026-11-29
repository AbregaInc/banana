export interface NutritionHistoryEntry {
  id: unknown;
  model?: Array<{ role: string; [key: string]: unknown }>;
}

export interface NutritionSurfaceDocLike {
  inputId?: string | null;
  surface?: unknown;
}

// Entries arrive newest first. A chart belongs to the input that requested it,
// even when two consecutive inputs happen to contain the same words.
export function nutritionInputId(entries: NutritionHistoryEntry[]): string | null {
  const entry = entries.find((item) => item.model?.some((message) => message.role === 'user'));
  return entry ? String(entry.id) : null;
}

export function nutritionForInput(doc: NutritionSurfaceDocLike | null | undefined, inputId: string | null): unknown {
  return doc?.inputId === inputId ? doc?.surface ?? null : null;
}
