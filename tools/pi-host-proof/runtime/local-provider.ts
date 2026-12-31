import type { Api, Model } from '@earendil-works/pi-ai';
import { nativeModelProvider, nativeRequest, requestNativeGeneration } from './apple-provider.ts';
import { deviceOnlyMailTools, routeGeneration } from './capability-routing.ts';
import { frontierGeneration, guardrailedGeneration } from './guardrails.ts';
import type { NativeGenerateFn, NativeModelRequest } from './types.ts';

export interface LocalModelConfiguration {
  modelId: string;
  name: string;
  contextWindow: number;
  maxTokens: number;
  directToolUse?: boolean;
  frontier?: boolean;
}

export function macLocalProvider(
  configuration: LocalModelConfiguration,
  generate?: NativeGenerateFn,
  pairedRecipient?: (sessionId: string | undefined) => Promise<string | undefined>,
  options?: { allowPeerMail?: boolean },
) {
  const allowPeerMail = options?.allowPeerMail === true;
  const runGeneration =
    configuration.frontier === true
      ? frontierGeneration
      : configuration.directToolUse === true
        ? guardrailedGeneration
        : routeGeneration;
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
    generate: async (request, signal, origin) => {
      const invoke: NativeGenerateFn = (step, abort) => (generate ?? requestNativeGeneration)(step, abort, origin);
      if (!pairedRecipient) return runGeneration(request, invoke, signal);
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
        return routeGeneration(device, invoke, signal);
      }
      if (!allowPeerMail) {
        input.tools = input.tools.filter((tool) => !deviceOnlyMailTools.includes(tool.name));
      }
      return runGeneration(
        input,
        async (step: NativeModelRequest, abort?: AbortSignal) => {
          if ((await pairedRecipient(sessionId)) !== recipient) throw new Error('This conversation can only use the on-device model.');
          return invoke({ ...step, pairedRecipient: recipient }, abort);
        },
        signal,
      );
    },
    buildRequest: (context, options) => ({
      ...nativeRequest(context, options, true),
      backend: 'mac-local',
      modelId: model.id,
      ...(configuration.frontier === true ? { frontier: true } : {}),
      ...(pairedRecipient ? { sessionId: options.sessionId } : {}),
    }),
  });
}
