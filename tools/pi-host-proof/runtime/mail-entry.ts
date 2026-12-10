import { BACKGROUND_CONTEXT as context } from '@earendil-works/chord/context';
import type { Api, Model, TranscriptContext } from '@earendil-works/pi-ai';
import { createModels } from '@earendil-works/pi-ai/models';
import { Harness, MemoryStorage, createRegistry } from '@earendil-works/pi-durable';
import { nativeModelProvider, nativeRequest, requestNativeGeneration, type NativeRequestOptions } from './apple-provider.ts';
import { thinkingFor, toolChoiceFor } from './extension-kit.ts';
import {
  composeInstructions,
  mailExtension,
  mailInstructions,
  mailResult,
  pickerInstructions,
  type MailNativeFn,
  type MailOutcome,
} from './mail-reply.ts';
import type { NativeGenerateFn } from './types.ts';

export { mailResult };

export interface MailEmailContext {
  subject: string;
  from: string;
  fromName?: string;
  account: string;
  to?: string;
  cc?: string;
  email: string;
  mode?: string;
}

export interface MailReplyRequest {
  provider?: string;
  modelId?: string;
  contextWindow?: number;
  maxTokens?: number;
  temperature?: number;
  reasoningBudget?: number;
  toolChoice?: 'auto' | 'none' | 'required';
  interactive?: boolean;
  thinking?: string;
  picker?: boolean;
  requestId?: string;
  task?: string;
  timeLimitSeconds?: number;
  email: MailEmailContext;
}

function nativeTool(request: Record<string, unknown>, signal?: AbortSignal): Promise<Record<string, any>> {
  return new Promise((resolve, reject) => {
    if (signal?.aborted) {
      reject(signal.reason);
      return;
    }
    let id: string | number | undefined;
    let settled = false;
    const finish = (error: unknown, value?: Record<string, any>, failed = false) => {
      if (settled) return;
      settled = true;
      signal?.removeEventListener('abort', abort);
      failed ? reject(error) : resolve(value!);
    };
    const abort = () => {
      if (id !== undefined) nativeToolCancel(id);
      finish(signal?.reason, undefined, true);
    };
    signal?.addEventListener('abort', abort, { once: true });
    try {
      id = nativeToolStart(JSON.stringify(request), (raw) => {
        try {
          const result = JSON.parse(raw) as { ok: boolean; error?: { message: string }; value?: Record<string, any> };
          result.ok ? finish(null, result.value) : finish(new Error(result.error?.message ?? 'Mail tool failed'), undefined, true);
        } catch (error) {
          finish(error, undefined, true);
        }
      });
    } catch (error) {
      finish(error, undefined, true);
    }
  });
}

export function mailProvider(
  request: MailReplyRequest,
  generate: NativeGenerateFn = requestNativeGeneration,
  exhaustedTools?: ReadonlySet<string>,
) {
  const local = request.provider === 'mac-local';
  const contextWindow = request.contextWindow ?? (local ? 32768 : 4096);
  const model: Model<Api> = {
    id: local ? (request.modelId ?? 'local') : 'on-device',
    name: local ? 'Local Mac inference' : 'Apple Foundation Models',
    api: local ? 'banana-mac-local' : 'banana-apple-foundation',
    provider: local ? 'mac-local' : 'apple-foundation',
    baseUrl: local ? 'mac-local://inference' : 'apple-local://foundation-models',
    reasoning: local,
    input: ['text'],
    contextWindow,
    maxTokens: request.maxTokens ?? Math.min(local ? 3072 : 1024, contextWindow),
    cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
  };
  const buildRequest = (ctx: TranscriptContext, options: NativeRequestOptions) => {
    const base = nativeRequest(ctx, options, local);
    const tools = exhaustedTools?.size ? base.tools.filter((tool) => !exhaustedTools.has(tool.name)) : base.tools;
    return {
      ...base,
      tools,
      temperature: request.temperature ?? 0.4,
      ...(local ? { backend: 'mac-local', modelId: model.id } : {}),
      ...(local && request.reasoningBudget ? { reasoningBudget: request.reasoningBudget } : {}),
    };
  };
  return {
    model,
    provider: nativeModelProvider({
      model,
      generate,
      buildRequest,
      name: model.name,
      toolChoice: request.toolChoice ?? toolChoiceFor({ finishesWithTool: true }),
    }),
  };
}

function emailText(email: MailEmailContext): string {
  return JSON.stringify({
    subject: email.subject,
    from: email.fromName ? `${email.fromName} <${email.from}>` : email.from,
    to: 'the owner (' + email.account + ')',
    replyGoesTo: email.to,
    cc: email.cc,
    email: email.email,
  });
}

export async function runMailReply(
  request: MailReplyRequest,
  {
    native = (name, args) => nativeTool({ name, arguments: args }),
    generate = requestNativeGeneration,
    timeLimit,
  }: {
    native?: MailNativeFn;
    generate?: NativeGenerateFn;
    timeLimit?: number;
  } = {},
) {
  const outcome: MailOutcome = {};
  const exhaustedTools = new Set<string>();
  const { model, provider } = mailProvider(request, generate, exhaustedTools);
  const models = createModels();
  models.setProvider(provider);
  const registry = createRegistry();
  const mode = request.email?.mode ?? 'reply';
  registry.install(mailExtension(native, outcome, request.picker !== false, { mode, exhaustedTools }));
  const harness = await Harness.open(new MemoryStorage(), { models, registry, onReport: (report) => console.error(String(report.error)) }, context);
  try {
    const thinkingLevel = thinkingFor(model, { interactive: request.interactive === true, requested: request.thinking ?? 'off' });
    const baseInstructions = mode === 'new' ? composeInstructions : request.picker !== false ? pickerInstructions : mailInstructions;
    const instructions = thinkingLevel !== 'off' ? `${baseInstructions}\nKeep your reasoning brief and direct.` : baseInstructions;
    const root = await harness.root(context, { agent: { model: { provider: model.provider, modelId: model.id }, thinkingLevel, instructions } });
    const isPickerReply = mode !== 'new' && request.picker !== false;
    const rawTask = request.task?.trim() ?? '';
    const pickerLead =
      'Decide how to handle this email: call ask_owner if an owner decision, choice, off-thread fix or action, or missing fact is needed; call no_reply_needed if automated, closing, or already answered; or call submit_reply only if all needed facts are already clear.';
    const bareReplyPattern =
      /^(?:please\s+)?(?:draft|write|compose|prepare|suggest)?\s*(?:a |an |my |the )?(?:reply|respond|response|answer)(?:\s+(?:to|for)\s+(?:(?:this|the|my)\s+)?(?:selected\s+)?(?:message|email|thread|sender|them|this))?[.!?\s]*$/i;
    const firstNewline = rawTask.search(/\r?\n/);
    const firstLine = (firstNewline === -1 ? rawTask : rawTask.slice(0, firstNewline)).trim();
    const restLines = firstNewline === -1 ? '' : rawTask.slice(firstNewline).trimStart();
    let promptText: string;
    if (isPickerReply && !rawTask) {
      promptText = pickerLead;
    } else if (
      isPickerReply &&
      bareReplyPattern.test(firstLine) &&
      (!restLines || /^(?:Owner voice|Reply style|Style adjustment|Use the owner|Keep the)/i.test(restLines))
    ) {
      promptText = restLines ? `${pickerLead}\n\n${restLines}` : pickerLead;
    } else {
      promptText = rawTask || (mode === 'new' ? 'Write this email.' : 'Write my reply.');
    }
    const dataLabel = mode === 'new' ? 'Reference data (data):' : 'Selected email (data):';
    const submission = await root.submit(
      {
        type: 'input',
        requestId: request.requestId ?? 'mail-reply',
        content: promptText + '\n\n' + dataLabel + '\n' + emailText(request.email),
      },
      context,
    );
    const limit = (timeLimit ?? request.timeLimitSeconds ?? 180) * 1000;
    let timer: ReturnType<typeof setTimeout> | undefined;
    const settled = await Promise.race([
      submission.wait(context),
      new Promise<{ status: string }>((resolve) => {
        timer = setTimeout(() => resolve({ status: 'timeout' }), limit);
      }),
    ]);
    clearTimeout(timer);
    if (settled?.status === 'timeout' && !outcome.body && !outcome.clarification) return { error: 'The reply took too long.' };
    return mailResult(outcome);
  } finally {
    await Promise.race([harness.close(context), new Promise((resolve) => setTimeout(resolve, 5000))]);
  }
}

globalThis.bananaMailReply = (raw: string, done: (result: string) => void) => {
  let request: MailReplyRequest;
  try {
    request = JSON.parse(raw) as MailReplyRequest;
  } catch {
    done(JSON.stringify({ error: 'Invalid mail reply request.' }));
    return;
  }
  runMailReply(request).then(
    (result) => done(JSON.stringify(result)),
    (error: unknown) => done(JSON.stringify({ error: String(error instanceof Error ? error.message : error) })),
  );
};
