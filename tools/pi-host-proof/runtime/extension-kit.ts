import { hook, GenerationTask, type HookRegistration, type ToolExecutionResult } from '@earendil-works/pi-durable';

export const toolText = (value: unknown): ToolExecutionResult => ({
  output: [{ type: 'text', text: JSON.stringify(value) }],
});

export const finishWith = (value: unknown): ToolExecutionResult => ({
  ...toolText(value),
  control: { terminate: true },
});

export function finishNudge(isFinished: () => boolean, message: string, onNudge?: () => void): HookRegistration {
  let nudged = false;
  return hook(GenerationTask, {
    onYield: async () => {
      if (isFinished() || nudged) return undefined;
      nudged = true;
      onNudge?.();
      return { kind: 'continue', continue: message };
    },
  });
}

export function toolBudget(limits: Record<string, number>, message: string) {
  const used: Record<string, number> = {};
  return {
    spend: (kind: string) => (used[kind] = (used[kind] ?? 0) + 1) > (limits[kind] ?? Infinity),
    used: (kind: string) => used[kind] ?? 0,
    exhausted: toolText({ error: message }),
  };
}

export function toolChoiceFor({ finishesWithTool }: { finishesWithTool?: boolean }): 'required' | undefined {
  return finishesWithTool ? 'required' : undefined;
}

export function thinkingFor(
  model: { reasoning?: boolean },
  { interactive, requested }: { interactive?: boolean; requested?: string },
): 'off' | 'minimal' | 'low' | 'medium' | 'high' | 'xhigh' {
  if (!model.reasoning || interactive) return 'off';
  return (requested as 'off' | 'minimal' | 'low' | 'medium' | 'high' | 'xhigh' | undefined) ?? 'low';
}
