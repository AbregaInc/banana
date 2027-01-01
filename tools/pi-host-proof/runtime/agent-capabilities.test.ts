import test from 'node:test';
import assert from 'node:assert/strict';

import { UNTRUSTED_READ_TOOLS, WRITE_DRAFT_TOOLS, isWriteToolAllowed, writePermissions } from './policy.ts';
import { uncheckedDomainNegation } from './guardrails.ts';
import { brief } from './workspace-brief.ts';

test('WhatsApp reads and fetch_url are treated as untrusted inputs', () => {
  assert.equal(UNTRUSTED_READ_TOOLS.has('read_whatsapp_chats'), true);
  assert.equal(UNTRUSTED_READ_TOOLS.has('read_whatsapp_messages'), true);
  assert.equal(UNTRUSTED_READ_TOOLS.has('fetch_url'), true);
});

test('all new confirmation and write tools require explicit user intent after untrusted reads', () => {
  const newWriteTools = [
    'prepare_whatsapp_reply',
    'prepare_whatsapp_triage',
    'prepare_task_update',
    'prepare_note_update',
    'prepare_alarm',
    'prepare_routine_action',
    'prepare_taken_log',
    'prepare_meal_update',
    'save_personal_preference',
  ];
  for (const name of newWriteTools) {
    assert.equal(WRITE_DRAFT_TOOLS.has(name), true, `${name} should be in WRITE_DRAFT_TOOLS`);
  }

  const readOnlyPerms = writePermissions('What did Noor say on WhatsApp?');
  assert.equal(isWriteToolAllowed('prepare_whatsapp_reply', readOnlyPerms, true), false);
  assert.equal(isWriteToolAllowed('prepare_alarm', readOnlyPerms, true), false);
  assert.equal(isWriteToolAllowed('prepare_task_update', readOnlyPerms, true), false);
  assert.equal(isWriteToolAllowed('save_personal_preference', readOnlyPerms, true), false);

  const replyPerms = writePermissions('Reply to Noor on WhatsApp saying Thursday works');
  assert.equal(isWriteToolAllowed('prepare_whatsapp_reply', replyPerms, true), true);

  const alarmPerms = writePermissions('Set an alarm for 6:30am tomorrow');
  assert.equal(isWriteToolAllowed('prepare_alarm', alarmPerms, true), true);

  const taskPerms = writePermissions('Mark the dentist reminder done');
  assert.equal(isWriteToolAllowed('prepare_task_update', taskPerms, true), true);

  const takenPerms = writePermissions('I took my vitamin D and magnesium');
  assert.equal(isWriteToolAllowed('prepare_taken_log', takenPerms, true), true);

  const prefPerms = writePermissions('Remember that I prefer 30-minute meetings');
  assert.equal(isWriteToolAllowed('save_personal_preference', prefPerms, true), true);
});

test('uncheckedDomainNegation catches unchecked WhatsApp, Taken, Alarms, and Travel domains', () => {
  const tools = [
    { name: 'read_whatsapp_chats', parameters: { type: 'object', properties: {} } },
    { name: 'read_taken', parameters: { type: 'object', properties: {} } },
    { name: 'read_alarms', parameters: { type: 'object', properties: {} } },
    { name: 'read_travel', parameters: { type: 'object', properties: {} } },
  ];
  assert.equal(
    uncheckedDomainNegation("I don't have access to your WhatsApp messages.", 'Check my WhatsApp messages', tools, [])?.suggested,
    'read_whatsapp_chats or read_whatsapp_messages',
  );
  assert.equal(
    uncheckedDomainNegation("I can't see any supplements in Taken.", 'Did I take my vitamins today?', tools, [])?.suggested,
    'read_taken',
  );
  assert.equal(
    uncheckedDomainNegation('There are no flights scheduled.', 'When is my flight?', tools, [])?.suggested,
    'read_travel',
  );
});

test('workspace brief handles WhatsApp, Taken, and Note Update actions cleanly', () => {
  const longBody = 'a'.repeat(300);
  const waBrief = brief({ kind: 'whatsAppDraft', title: 'Message Noor', whatsAppBody: longBody }) as Record<string, any>;
  assert.equal(waBrief.whatsAppBody.length, 241);
  assert.equal(waBrief.whatsAppBody.endsWith('…'), true);

  const takenBrief = brief({
    kind: 'takenLog',
    title: 'Log 2 items as taken',
    takenItems: [
      { id: '1', name: 'Vitamin D', dose: '2000 IU', kind: 'supplement' },
      { id: '2', name: 'Magnesium', dose: '200 mg', kind: 'supplement' },
    ],
  }) as Record<string, any>;
  assert.equal(takenBrief.itemCount, 2);

  const noteBrief = brief({ kind: 'noteUpdate', title: 'Add to Note', notes: longBody }) as Record<string, any>;
  assert.equal(noteBrief.notes.length, 241);
  assert.equal(noteBrief.notes.endsWith('…'), true);
});
