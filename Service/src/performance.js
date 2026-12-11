import { reportRows } from './diagnostics.js';

const fields = new Set(['schema', 'operation', 'name', 'outcome', 'memory', 'thermal', 'lowPower',
  'duration', 'ttft', 'prefill', 'decode', 'inputBytes', 'outputBytes', 'promptTokens', 'outputTokens',
  'cachedTokens', 'contextLimit', 'outputLimit', 'engine', 'thinking', 'adapter', 'recovery', 'runtime',
  'quantization', 'chip', 'chipClass', 'hasInput', 'hasOutput', 'modelCalls', 'toolCalls', 'count']);

export function performanceRows(batch) {
  if (!Array.isArray(batch?.reports)) return null;
  const reports = batch.reports.filter(report => report?.kind === 'performance')
    .map(report => ({ kind: 'metrics', payload: Object.fromEntries(Object.entries(report.payload ?? {})
      .filter(([key]) => fields.has(key))) }));
  return reportRows({ ...batch, reports })?.map(row => ({ ...row, kind: 'performance' })) ?? null;
}
