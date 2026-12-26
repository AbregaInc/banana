import type { Context } from '@earendil-works/chord/context';
import type { ToolResultMessage } from '@earendil-works/pi-ai';
import { turnPages, userTurnText } from './user-turn.ts';
import {
  defineExtension,
  defineSignal,
  hook,
  GenerationTask,
  ToolTask,
  type HookApi,
  type JsonObject,
  type ToolHookCall,
} from '@earendil-works/pi-durable';
import { bool, obj, opt, str, unsafe } from '@earendil-works/pi-schema';
import {
  defaultBananaPolicyRules,
  evaluatePolicyRules,
  previousMailContext,
  withGenerationPolicy,
  type ExchangeMessage,
  ruleMatchesToolName,
  UNTRUSTED_READ_TOOLS,
  type PolicyEvalContext,
  type PolicyRule,
} from './policy.ts';

export const ToolApprovalSignal = defineSignal({
  name: 'banana.tool-approval',
  version: 1,
  schema: obj(
    {
      approved: bool(),
      reason: opt(str()),
      arguments: opt(unsafe<JsonObject>(obj({}, { open: true }))),
    },
    { open: false },
  ),
});

export interface BananaPolicyExtensionOptions {
  readonly rules?: ReadonlyArray<PolicyRule>;
  readonly extraRules?: ReadonlyArray<PolicyRule>;
  readonly approvalTimeoutMs?: number;
  readonly approvalSignal?: typeof ToolApprovalSignal;
}

async function readActiveTurnPolicyContext(api: HookApi, ctx: Context): Promise<PolicyEvalContext> {
  let latestUserText: string | undefined;
  const exchange: ExchangeMessage[] = [];
  const current: ExchangeMessage[] = [];
  const context = (): PolicyEvalContext => ({
    latestUserText: latestUserText ?? '',
    hasUntrustedReadInTurn,
    ...previousMailContext(exchange.reverse(), current.reverse()),
  });
  let hasUntrustedReadInTurn = false;
  for await (const entries of turnPages((cursor) => api.entries({ order: 'descending' }, 25, cursor, ctx))) {
    for (const entry of entries) {
      const request = userTurnText(entry);
      if (request !== undefined) {
        if (latestUserText !== undefined) return context();
        latestUserText = request;
        continue;
      }
      if (entry.kind === 'pi.compaction') continue;
      const messages = entry.model;
      if (!messages?.length) continue;
      for (let i = messages.length - 1; i >= 0; i--) {
        const message = messages[i];
        if (message.role === 'toolResult') {
          const toolResult = message as ToolResultMessage;
          if (latestUserText !== undefined) exchange.push(toolResult);
          else {
            current.push(toolResult);
            if (UNTRUSTED_READ_TOOLS.has(toolResult.toolName)) hasUntrustedReadInTurn = true;
          }
        } else if (message.role === 'assistant') {
          (latestUserText === undefined ? current : exchange).push(message);
        }
      }
    }
  }

  return context();
}

export function createBananaPolicyExtension(options: BananaPolicyExtensionOptions = {}) {
  const rules: ReadonlyArray<PolicyRule> = [
    ...(options.extraRules ?? []),
    ...(options.rules ?? defaultBananaPolicyRules),
  ];
  const signalToken = options.approvalSignal ?? ToolApprovalSignal;

  return defineExtension({
    name: 'banana-policy',
    hooks: [
      hook(GenerationTask, {
        beforeRequest: async ({ messages }, api, ctx) => {
          const index = messages.findLastIndex(message => message.role === 'user');
          if (index < 0) return;
          const context = await readActiveTurnPolicyContext(api, ctx);
          if (!context.priorMailLookup) return;
          const prepared = messages.slice();
          prepared[index] = withGenerationPolicy(messages[index], context);
          return { messages: prepared };
        },
      }),
      hook(ToolTask, {
        beforeTool: async (call: ToolHookCall, api: HookApi, ctx: Context) => {
          const needsContext = rules.some((rule) => rule.needsTurnContext === true && ruleMatchesToolName(rule, call.name));
          const evalCtx = needsContext
            ? await readActiveTurnPolicyContext(api, ctx)
            : { latestUserText: '', hasUntrustedReadInTurn: false };

          const result = evaluatePolicyRules(
            { name: call.name, arguments: call.arguments as Record<string, unknown> },
            evalCtx,
            rules,
          );
          if (result.decision === 'allow') return undefined;
          if (result.decision === 'deny') {
            return { block: result.reason ?? 'Blocked by Banana policy.' };
          }

          const signalState = await api.readSignal(signalToken, call.id, ctx);
          if (signalState === undefined) {
            return {
              sleep: {
                signals: [signalToken.key(call.id)],
                ...(options.approvalTimeoutMs !== undefined && options.approvalTimeoutMs > 0
                  ? { until: api.now() + options.approvalTimeoutMs }
                  : {}),
              },
            };
          }
          if (signalState.kind === 'expired') {
            return {
              block: result.reason ? `${result.reason} (approval timed out)` : 'Approval timed out.',
            };
          }
          if (signalState.value.approved) {
            return signalState.value.arguments !== undefined
              ? { arguments: signalState.value.arguments }
              : undefined;
          }
          return {
            block: signalState.value.reason ?? result.reason ?? 'Declined by owner.',
          };
        },
      }),
    ],
  });
}
