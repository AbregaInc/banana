import type {
  Api,
  AssistantMessage,
  ImageContent,
  Model,
  SimpleStreamOptions,
  StopReason,
  TextContent,
  ThinkingContent,
  ToolCall,
  TranscriptContext,
} from '@earendil-works/pi-ai';
import { nativeUserMessage } from './policy.ts';
import { createProvider } from '@earendil-works/pi-ai/models';
import { createAssistantMessageEventStream } from '@earendil-works/pi-ai/utils/event-stream';
import { getCurrentSystemPrompt, getCurrentTools, type TranscriptMessages } from '@earendil-works/pi-ai/utils/transcript';
import { routeGeneration } from './capability-routing.ts';
import { omitPriorFoodRecords } from './nutrition-presentation.ts';
import { priorDayPlanModelOutput } from './day-plan.ts';
import { stripHostOnlyToolParams } from './guardrails.ts';
import type { NativeGenerateFn, NativeMessage, NativeModelRequest, NativeModelResult, NativePreviewOrigin, NativeToolDefinition } from './types.ts';

export const previewOriginRequest = Symbol('preview-origin');

export function previewOrigin(value: unknown): NativePreviewOrigin | undefined {
  if (!value || typeof value !== 'object' || !('conversation' in value) || !('input' in value)) return;
  const { conversation, input } = value;
  if (typeof conversation === 'string' && conversation && typeof input === 'string' && input) return { conversation, input };
}

interface CodedError extends Error {
  code?: string;
}

export type NativeRequestOptions = Omit<SimpleStreamOptions, 'reasoning' | 'toolChoice'> & {
  toolChoice?: 'auto' | 'none' | 'required';
  reasoning?: string;
  sessionId?: string;
  deferred?: boolean;
};

type RequestPart = TextContent | ThinkingContent | ImageContent | ToolCall;

export type NativeRequestContext = TranscriptContext | { readonly messages: ReadonlyArray<{ role: string; [key: string]: unknown }> };

export function requestNativeGeneration(
  request: NativeModelRequest | Record<string, unknown>, signal?: AbortSignal, origin?: NativePreviewOrigin,
): Promise<NativeModelResult> {
  return new Promise((resolve, reject) => {
    if (signal?.aborted) {
      reject(signal.reason);
      return;
    }
    let id: number | undefined;
    let settled = false;
    const finish = (error: unknown, value?: NativeModelResult, failed = false) => {
      if (settled) return;
      settled = true;
      signal?.removeEventListener('abort', abort);
      failed ? reject(error) : resolve(value!);
    };
    const abort = () => {
      if (id !== undefined) nativeModelCancel(id);
      finish(signal?.reason, undefined, true);
    };
    signal?.addEventListener('abort', abort, { once: true });
    try {
      id = nativeModelStart(JSON.stringify(request), (raw) => {
        try {
          const result = JSON.parse(raw) as { ok: boolean; error?: { message: string; code?: string }; value?: NativeModelResult };
          if (!result.ok) {
            const error: CodedError = new Error(result.error?.message ?? 'Native generation failed');
            error.code = result.error?.code;
            finish(error, undefined, true);
          } else {
            finish(null, result.value);
          }
        } catch (error) {
          finish(error, undefined, true);
        }
      }, origin ? JSON.stringify(origin) : '');
    } catch (error) {
      finish(error, undefined, true);
    }
  });
}

function textContent(content: string | ReadonlyArray<RequestPart>): string {
  if (typeof content === 'string') return content;
  return content
    .map((part) => {
      if (part.type !== 'text') throw new Error(`Apple provider does not support ${part.type} input`);
      return part.text;
    })
    .join('\n');
}

export function nativeRequest(
  context: NativeRequestContext,
  options: NativeRequestOptions = {},
  allowReasoning = false,
): NativeModelRequest {
  if (!allowReasoning && options.reasoning !== undefined && options.reasoning !== 'off') {
    throw new Error('Apple provider does not expose reasoning controls');
  }
  if (options.thinkingBudgets !== undefined) throw new Error('Apple provider does not expose thinking budgets');
  if (options.deferred) throw new Error('Apple provider does not support deferred inference');
  if (options.toolChoice !== undefined && !['auto', 'none', 'required'].includes(options.toolChoice)) {
    throw new Error('Unsupported Apple tool choice');
  }
  if (options.maxTokens !== undefined && (!Number.isSafeInteger(options.maxTokens) || options.maxTokens < 1)) {
    throw new Error('Invalid Apple maxTokens');
  }
  if (options.temperature !== undefined && (!Number.isFinite(options.temperature) || options.temperature < 0)) {
    throw new Error('Invalid Apple temperature');
  }
  const transcript = context.messages as TranscriptMessages;
  return {
    instructions: getCurrentSystemPrompt(transcript),
    tools: options.toolChoice === 'none' ? [] : stripHostOnlyToolParams(getCurrentTools(transcript) as unknown as NativeToolDefinition[]),
    messages: omitPriorFoodRecords(context.messages
      .filter((message) => message.role !== 'system')
      .map((message): NativeMessage => {
        if (message.role === 'assistant') {
          const msg = message as unknown as AssistantMessage;
          const content =
            !allowReasoning && msg.provider === 'mac-local'
              ? msg.content.filter((part) => part.type !== 'thinking')
              : msg.content;
          if (!allowReasoning && content.some((part) => part.type === 'thinking')) {
            throw new Error('Apple provider cannot replay reasoning blocks');
          }
          return { role: 'assistant', content: content as NativeMessage extends { role: 'assistant'; content: infer C } ? C : never };
        }
        if (message.role === 'user') {
          return nativeUserMessage(message, textContent(message.content as string | ReadonlyArray<RequestPart>));
        }
        const toolMsg = message as unknown as { toolCallId: string; toolName: string; content: string | ReadonlyArray<RequestPart>; isError?: boolean };
        const text = textContent(toolMsg.content);
        return {
          role: 'toolResult',
          toolCallId: toolMsg.toolCallId,
          toolName: toolMsg.toolName,
          text: toolMsg.toolName === 'day_plan' && !toolMsg.isError ? priorDayPlanModelOutput(text) : text,
          isError: toolMsg.isError,
        };
      })),
    ...(allowReasoning ? { reasoning: options.reasoning ?? 'off' } : {}),
    ...(options.toolChoice === 'required' ? { toolChoice: 'required' as const } : {}),
    ...(options.temperature === undefined ? {} : { temperature: options.temperature }),
    ...(options.maxTokens === undefined ? {} : { maxTokens: options.maxTokens }),
  };
}

export function appleRequest(context: NativeRequestContext, options: NativeRequestOptions = {}): NativeModelRequest {
  return nativeRequest(context, options);
}

export function appleFoundationProvider({
  generate = requestNativeGeneration,
  contextWindow = 4096,
}: {
  generate?: NativeGenerateFn;
  contextWindow?: number;
} = {}) {
  const model: Model<Api> = {
    id: 'on-device',
    name: 'Apple Foundation Models (on device)',
    api: 'banana-apple-foundation',
    provider: 'apple-foundation',
    baseUrl: 'apple-local://foundation-models',
    reasoning: false,
    input: ['text'],
    contextWindow,
    maxTokens: Math.min(1024, contextWindow),
    cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
  };
  return nativeModelProvider({ model, generate, buildRequest: appleRequest, name: 'Apple Foundation Models' });
}

export function bananaFoundationProvider({
  generate = requestNativeGeneration,
  ...options
}: {
  generate?: NativeGenerateFn;
  contextWindow?: number;
} = {}) {
  return appleFoundationProvider({
    ...options,
    generate: (request, signal, origin) => routeGeneration(request, (step, abort) => generate(step, abort, origin), signal),
  });
}

export function nativeModelProvider({
  model,
  generate = requestNativeGeneration,
  buildRequest,
  name,
  toolChoice,
}: {
  model: Model<Api>;
  generate?: NativeGenerateFn;
  buildRequest: (context: TranscriptContext, options: NativeRequestOptions) => NativeModelRequest;
  name: string;
  toolChoice?: 'auto' | 'none' | 'required';
}) {
  const stream = (selected: Model<Api>, context: TranscriptContext, given: SimpleStreamOptions = {}) => {
    const baseOptions = given as NativeRequestOptions;
    const options: NativeRequestOptions = toolChoice === undefined ? baseOptions : { ...baseOptions, toolChoice };
    const events = createAssistantMessageEventStream();
    const message: AssistantMessage = {
      role: 'assistant',
      content: [],
      api: selected.api,
      provider: selected.provider,
      model: selected.id,
      timestamp: Date.now(),
      stopReason: 'pending',
      usage: {
        input: 0,
        output: 0,
        cacheRead: 0,
        cacheWrite: 0,
        totalTokens: 0,
        cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, total: 0 },
      },
    };
    queueMicrotask(async () => {
      try {
        options.signal?.throwIfAborted();
        const built = buildRequest(context, options);
        const request = built.contextWindow === undefined ? { ...built, contextWindow: selected.contextWindow } : built;
        request.maxTokens = Math.min(request.maxTokens ?? selected.maxTokens, selected.maxTokens);
        const origin = previewOrigin(await options.onPayload?.(previewOriginRequest, selected));
        options.signal?.throwIfAborted();
        const result = await generate(request, options.signal, origin);
        options.signal?.throwIfAborted();
        if (!result || !Array.isArray(result.content) || result.content.length === 0) throw new Error('Empty Apple model response');
        const tools = new Map(request.tools.map((tool) => [tool.name, tool]));
        const ids = new Set<string>();
        for (const part of result.content) {
          if (part.type === 'text' && typeof part.text === 'string') continue;
          if (model.reasoning && part.type === 'thinking' && typeof part.thinking === 'string') continue;
          if (
            part.type !== 'toolCall' ||
            !tools.has(part.name) ||
            typeof part.id !== 'string' ||
            !part.id ||
            ids.has(part.id) ||
            !part.arguments ||
            typeof part.arguments !== 'object' ||
            Array.isArray(part.arguments)
          ) {
            throw new Error('Invalid Apple model tool call');
          }
          ids.add(part.id);
        }
        events.push({ type: 'start', partial: message });
        for (const part of result.content) {
          const index = message.content.length;
          if (part.type === 'thinking') {
            const block: ThinkingContent = { type: 'thinking', thinking: '' };
            message.content.push(block);
            events.push({ type: 'thinking_start', contentIndex: index, partial: message });
            block.thinking = part.thinking;
            events.push({ type: 'thinking_delta', contentIndex: index, delta: part.thinking, partial: message });
            events.push({ type: 'thinking_end', contentIndex: index, content: part.thinking, partial: message });
          } else if (part.type === 'text') {
            const block: TextContent = { type: 'text', text: '' };
            message.content.push(block);
            events.push({ type: 'text_start', contentIndex: index, partial: message });
            block.text = part.text;
            events.push({ type: 'text_delta', contentIndex: index, delta: part.text, partial: message });
            events.push({ type: 'text_end', contentIndex: index, content: part.text, partial: message });
          } else {
            const block: ToolCall = { type: 'toolCall', id: part.id, name: part.name, arguments: {} };
            message.content.push(block);
            events.push({ type: 'toolcall_start', contentIndex: index, partial: message });
            events.push({ type: 'toolcall_delta', contentIndex: index, delta: JSON.stringify(part.arguments), partial: message });
            block.arguments = part.arguments;
            events.push({ type: 'toolcall_end', contentIndex: index, toolCall: part as ToolCall, partial: message });
          }
        }
        const doneReason: Extract<StopReason, 'toolUse' | 'stop'> = ids.size ? 'toolUse' : 'stop';
        message.stopReason = doneReason;
        events.push({ type: 'done', reason: doneReason, message });
        events.end(message);
      } catch (error) {
        const errReason: Extract<StopReason, 'error' | 'aborted'> = options.signal?.aborted ? 'aborted' : 'error';
        message.stopReason = errReason;
        message.errorMessage = error instanceof Error && error.message ? error.message : String(error);
        events.push({ type: 'error', reason: errReason, error: message });
        events.end(message);
      }
    });
    return events;
  };
  return createProvider({
    id: model.provider,
    name,
    models: [model],
    auth: { apiKey: { name: 'On-device availability', resolve: async () => ({ auth: {} }) } },
    api: { stream, streamSimple: stream },
  });
}
