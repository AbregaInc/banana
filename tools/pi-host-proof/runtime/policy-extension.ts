import type { Context } from '@earendil-works/chord/context';
import type { Message, ToolResultMessage } from '@earendil-works/pi-ai';
import {
  defineExtension,
  defineSignal,
  hook,
  ToolTask,
  type HookApi,
  type JsonObject,
  type ToolHookCall,
} from '@earendil-works/pi-durable';
import { bool, obj, opt, str, unsafe } from '@earendil-works/pi-schema';
import {
  defaultBananaPolicyRules,
  evaluatePolicyRules,
  followsMailProposal,
  canonicalToolKey,
  WRITE_DRAFT_TOOLS,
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

function userMessageText(content: Message['content']): string {
  if (typeof content === 'string') return content;
  return content
    .filter((part): part is { type: 'text'; text: string } => part.type === 'text' && typeof part.text === 'string')
    .map((part) => part.text)
    .join('\n');
}

async function readActiveTurnPolicyContext(api: HookApi, ctx: Context): Promise<PolicyEvalContext> {
  let latestUserText: string | undefined;
  const previousTools: string[] = [];
  const previousWrites = new Set<string>();
  const context = (): PolicyEvalContext => ({
    latestUserText: latestUserText ?? '',
    hasUntrustedReadInTurn,
    priorMailProposal: followsMailProposal(previousTools), previousWrites,
  });
  let hasUntrustedReadInTurn = false;
  let cursor = undefined;

  for (let pageIndex = 0; pageIndex < 4; pageIndex++) {
    const page = await api.entries({ order: 'descending' }, 25, cursor, ctx);
    for (const entry of page.items) {
      const messages = entry.model;
      if (!messages?.length) continue;
      for (let i = messages.length - 1; i >= 0; i--) {
        const message = messages[i];
        if (message.role === 'toolResult') {
          const toolResult = message as ToolResultMessage;
          if (latestUserText !== undefined) {
            previousTools.unshift(toolResult.toolName);
          } else if (UNTRUSTED_READ_TOOLS.has(toolResult.toolName)) {
            hasUntrustedReadInTurn = true;
          }
        } else if (message.role === 'assistant' && latestUserText !== undefined) {
          for (const part of message.content) {
            if (part.type === 'toolCall' && WRITE_DRAFT_TOOLS.has(part.name)) {
              previousWrites.add(canonicalToolKey(part.name, part.arguments));
            }
          }
        } else if (message.role === 'user') {
          if (latestUserText !== undefined) return context();
          latestUserText = userMessageText(message.content);
        }
      }
    }
    if (page.next === undefined) break;
    cursor = page.next;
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
