import type { WorkspaceAction } from './types.ts';

export function brief(action: WorkspaceAction | null | undefined): Record<string, unknown> | null | undefined {
  if (!action) return action;
  const { sourceRequest, ...descriptor } = action;
  if (descriptor.kind === 'search' && descriptor.section === 'mail') {
    return {
      kind: 'search',
      section: 'mail',
      matchCount: descriptor.results?.length ?? 0,
      ...(descriptor.hasMoreResults ? { hasMoreResults: true } : {}),
      ...(descriptor.nextCursor ? { nextCursor: descriptor.nextCursor } : {}),
      ...(descriptor.searchedRemote ? { searchedRemote: true } : {}),
    };
  }
  if (descriptor.kind === 'mailDraft') {
    return {
      ...descriptor,
      ...(typeof descriptor.mailBody === 'string' && descriptor.mailBody.length > 240
        ? { mailBody: descriptor.mailBody.slice(0, 240) + '…' }
        : {}),
    };
  }
  if (descriptor.kind === 'mailTriage') {
    const targets = Array.isArray(descriptor.mailTargets) ? descriptor.mailTargets : [];
    return {
      ...descriptor,
      mailTargets: targets.slice(0, 4).map((t: any) => ({ subject: t.subject, sender: t.sender, date: t.date })),
      targetCount: targets.length,
    };
  }
  if (descriptor.kind !== 'search') return descriptor;
  const results = (descriptor.results ?? []).filter((row) =>
    row.section !== 'nutrition' && !row.id.startsWith('meal:') && (!descriptor.section || row.section === descriptor.section)
  );
  return {
    ...descriptor,
    results: results.slice(0, 5),
    hasMoreResults: descriptor.hasMoreResults === true || results.length > 5,
  };
}
