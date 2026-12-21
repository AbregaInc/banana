import { withConnection } from './connections.ts';
import type { Api, Model } from '@earendil-works/pi-ai';
import { nativeModelProvider, nativeRequest, requestNativeGeneration } from './apple-provider.ts';
import { deviceOnlyMailTools, routeGeneration } from './capability-routing.ts';
import { guardrailedGeneration } from './guardrails.ts';
import type { NativeGenerateFn, NativeModelRequest } from './types.ts';

export interface LocalModelConfiguration {
  modelId: string;
  name: string;
  contextWindow: number;
  maxTokens: number;
  directToolUse?: boolean;
}

export function macLocalProvider(
  configuration: LocalModelConfiguration,
  generate?: NativeGenerateFn,
  pairedRecipient?: (sessionId: string | undefined) => Promise<string | undefined>,
  options?: { allowPeerMail?: boolean },
) {
  const allowPeerMail = options?.allowPeerMail === true;
  const standard = configuration.directToolUse === true ? guardrailedGeneration : routeGeneration;
  const runGeneration = (request: NativeModelRequest, run: NativeGenerateFn, signal?: AbortSignal) =>
    withConnection(request, run, (step, abort) => standard(step, run, abort), signal);
  const model: Model<Api> = {
    id: configuration.modelId,
    name: configuration.name,
    api: 'banana-mac-local',
    provider: 'mac-local',
    baseUrl: 'mac-local://inference',
    reasoning: true,
    input: ['text'],
    contextWindow: configuration.contextWindow,
    maxTokens: configuration.maxTokens,
    cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
  };
  return nativeModelProvider({
    model,
    name: 'Local Mac inference',
    generate: async (request, signal) => {
      if (!pairedRecipient) return runGeneration(request, generate ?? requestNativeGeneration, signal);
      const { sessionId, ...input } = request;
      const recipient = await pairedRecipient(sessionId);
      if (!recipient) {
        const { backend, modelId, reasoning, ...device } = input;
        void backend;
        void modelId;
        void reasoning;
        device.maxTokens = Math.min(device.maxTokens ?? 1024, 1024);
        device.contextWindow = 4096;
        device.messages = device.messages.map((message) =>
          message.role === 'assistant'
            ? { ...message, content: message.content.filter((part) => part.type !== 'thinking') }
            : message,
        );
        return withConnection(device, generate ?? requestNativeGeneration, (step, abort) => routeGeneration(step, generate ?? requestNativeGeneration, abort), signal);
      }
      if (!allowPeerMail) {
        input.tools = input.tools.filter((tool) => !deviceOnlyMailTools.includes(tool.name));
      }
      return runGeneration(
        input,
        async (step: NativeModelRequest, abort?: AbortSignal) => {
          if ((await pairedRecipient(sessionId)) !== recipient) throw new Error('This conversation can only use the on-device model.');
          return (generate ?? requestNativeGeneration)({ ...step, pairedRecipient: recipient }, abort);
        },
        signal,
      );
    },
    buildRequest: (context, options) => ({
      ...nativeRequest(context, options, true),
      backend: 'mac-local',
      modelId: model.id,
      ...(pairedRecipient ? { sessionId: options.sessionId } : {}),
    }),
  });
}
