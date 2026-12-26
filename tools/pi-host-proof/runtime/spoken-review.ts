import { followsMailLookup, followsMailProposal, turnAccess } from './policy.ts';
import { mailOrdinal, subjectFollowUp } from './request-language.ts';
import { suppliedInterval } from './mail-interval.ts';

interface TurnEntry {
  readonly kind: string;
  readonly data?: unknown;
  readonly model?: ReadonlyArray<{ readonly role: string; readonly toolName?: string }>;
}

export function needsSpokenReview(newestFirst: ReadonlyArray<TurnEntry>, truncated: boolean, transcript = ''): boolean {
  const tools: string[] = [];
  let unresolved = truncated;
  for (const entry of newestFirst) {
    const data = entry.data;
    if (data && typeof data === 'object' && 'syncEntryId' in data) return true;
    if (entry.kind === 'pi.reset') return true;
    if (entry.kind === 'pi.user') {
      if (!entry.model?.some(message => message.role === 'user') || followsMailProposal(tools)) return true;
      if (!followsMailLookup(tools) || !transcript) return false;
      const scope = turnAccess({ latestUserText: transcript, priorMailLookup: true, hasUntrustedReadInTurn: false });
      return scope.mail === 'read' || mailOrdinal.test(transcript.trim()) || !!suppliedInterval(transcript)
        || !!subjectFollowUp(transcript) || !scope.prohibits('prepare_mail_reply') || !scope.prohibits('prepare_mail_triage');
    }
    if (entry.kind === 'pi.system') continue;
    unresolved = true;
    if (entry.kind === 'pi.compaction') continue;
    for (const message of entry.model ?? []) {
      if (message.role !== 'toolResult' || !message.toolName) continue;
      tools.push(message.toolName);
    }
  }
  return unresolved;
}
