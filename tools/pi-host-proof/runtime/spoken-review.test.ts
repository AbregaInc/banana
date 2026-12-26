import assert from 'node:assert/strict';
import test from 'node:test';
import { MAIL_READ_TOOLS, WRITE_DRAFT_TOOLS, followsMailProposal } from './policy.ts';
import { needsSpokenReview } from './spoken-review.ts';

const user = { kind: 'pi.user', model: [{ role: 'user' }] };
const result = (toolName: string) => ({ kind: 'pi.tool-result', model: [{ role: 'toolResult', toolName }] });
const read = result('read_mail_thread');
const action = result('prepare_task');
const summary = { kind: 'pi.compaction', model: [{ role: 'user' }] };

test('mail attempts with incomplete results and reset history also require review', () => {
  const failed = { kind: 'pi.tool-result', model: [{ role: 'toolResult', toolName: 'prepare_mail_reply', isError: true }] };
  assert.equal(needsSpokenReview([failed, user], false), true);
  assert.equal(needsSpokenReview([{ kind: 'pi.reset' }, user], false), true);
});

test('reply and triage resolve mail as part of preparing the proposal', () => {
  for (const tool of ['prepare_mail_reply', 'prepare_mail_triage']) {
    assert.equal(followsMailProposal([tool]), true);
    assert.equal(needsSpokenReview([result(tool), user], false), true);
    assert.equal(needsSpokenReview([user, result(tool), user], false), false);
  }
  assert.equal(followsMailProposal(['read_mail_thread', 'prepare_event', 'read_mail_inbox']), true);
  assert.equal(followsMailProposal(['prepare_task', 'read_mail_thread']), true);
  assert.equal(followsMailProposal(['prepare_mail_draft']), false);
  assert.equal(needsSpokenReview([result('prepare_mail_draft'), user], false), false);
});

test('spoken permission cannot be inferred from a transcript after mail and a proposal', () => {
  for (const source of MAIL_READ_TOOLS) {
    for (const proposal of WRITE_DRAFT_TOOLS) {
      assert.equal(needsSpokenReview([result(proposal), result(source), user], false), true);
      assert.equal(needsSpokenReview([result(source), result(proposal), user], false), true);
    }
  }
  assert.equal(needsSpokenReview([read, action, read, user], false), true);
  assert.equal(needsSpokenReview([action, summary, read, user], false), true);
  assert.equal(needsSpokenReview([{ kind: 'pi.tool-result', model: [...action.model, ...read.model] }, user], false), true);
});

test('unrelated turns remain hands-free and actions never accumulate across user turns', () => {
  for (const entries of [[], [user], [read, user], [action, user], [result('read_note'), action, user],
                         [read, user, action, user], [action, user, read, user], [user, action, read, user]]) {
    assert.equal(needsSpokenReview(entries, false), false);
  }
  assert.equal(needsSpokenReview([read, user], true), false);
  assert.equal(needsSpokenReview([summary, read, user], true), false);
});

test('truncation and imported text cannot silently clear the need for review', () => {
  const imported = { ...user, data: { syncEntryId: 'source' } };
  assert.equal(needsSpokenReview([{ kind: 'pi.assistant' }, imported, user], false), true);
  assert.equal(needsSpokenReview([user, imported], false), false);
  assert.equal(needsSpokenReview(Array.from({ length: 100 }, () => action), true), true);
  assert.equal(needsSpokenReview([summary], false), true);
  assert.equal(needsSpokenReview([action, read], false), true);
  assert.equal(needsSpokenReview([{ kind: 'pi.user', model: [] }], false), true);
  assert.equal(needsSpokenReview([{ kind: 'pi.system' }], false), false);
  assert.equal(needsSpokenReview([], true), true);
});

test('speech that would grant another mailbox access after a read must be reviewed first', () => {
  for (const source of MAIL_READ_TOOLS) {
    const entries = [result(source), user];
    for (const text of ['You can open the message again.', 'Please check my inbox.', 'Read it again.',
      'Reply to that email and thank them.', 'The second one.']) {
      assert.equal(needsSpokenReview(entries, false, text), true, text);
      assert.equal(needsSpokenReview([user, ...entries], false, text), false);
    }
    for (const text of ['Thanks.', 'List my tasks.', 'Open settings.', 'Do not reopen the email.', 'Stop.']) {
      assert.equal(needsSpokenReview(entries, false, text), false, text);
    }
  }
});
