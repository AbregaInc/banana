import type { Message } from '@earendil-works/pi-ai';
import type { Cursor, Page } from '@earendil-works/pi-durable';

type InputEntry = { kind: string; model?: readonly Message[]; data?: unknown };

export async function* turnPages<T extends InputEntry>(load: (cursor?: Cursor) => Promise<Page<T, Cursor>>) {
  let cursor: Cursor | undefined;
  const seen = new Set<string>();
  for (;;) {
    const page = await load(cursor);
    const reset = page.items.findIndex((entry) => entry.kind === 'pi.reset');
    if (reset >= 0) {
      yield page.items.slice(0, reset);
      return;
    }
    yield page.items;
    if (page.next === undefined) return;
    const key = JSON.stringify(page.next);
    if (seen.has(key)) throw new Error('Unable to verify conversation history.');
    seen.add(key);
    cursor = page.next;
  }
}

export async function latestUserRequest(load: (cursor?: Cursor) => Promise<Page<InputEntry, Cursor>>): Promise<string> {
  for await (const items of turnPages(load)) {
    for (const entry of items) {
      const text = userTurnText(entry);
      if (text !== undefined) return text;
    }
  }
  return '';
}

export function userTurnText(entry: InputEntry): string | undefined {
  if (entry.kind !== 'pi.user') return undefined;
  if (entry.data && typeof entry.data === 'object' && 'syncEntryId' in entry.data) return '';
  const user = entry.model?.findLast((message) => message.role === 'user');
  if (!user) return '';
  if (typeof user.content === 'string') return user.content;
  return user.content
    .filter((part): part is { type: 'text'; text: string } => part.type === 'text' && typeof part.text === 'string')
    .map((part) => part.text)
    .join('\n');
}
