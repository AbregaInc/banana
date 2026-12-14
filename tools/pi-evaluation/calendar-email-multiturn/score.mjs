import { readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

function percentile(values, p) {
  if (!values.length) return 0;
  const sorted = [...values].sort((a, b) => a - b);
  const idx = Math.min(sorted.length - 1, Math.max(0, Math.ceil((p / 100) * sorted.length) - 1));
  return sorted[idx];
}

function checkExpectation(expect = {}, turnResult) {
  const failures = [];
  const reply = turnResult.finalText ?? '';
  const lowerReply = reply.toLowerCase();
  const calls = turnResult.toolCalls ?? [];
  const toolCounts = new Map();
  for (const c of calls) {
    toolCounts.set(c.name, (toolCounts.get(c.name) ?? 0) + 1);
  }

  if (expect.terminalTool !== undefined) {
    if (turnResult.terminalTool !== expect.terminalTool) {
      failures.push(`Expected terminalTool=${expect.terminalTool}, got ${turnResult.terminalTool ?? 'none'}`);
    }
  }
  if (Array.isArray(expect.terminalTools)) {
    const actualTools = Array.isArray(turnResult.terminalTools)
      ? turnResult.terminalTools
      : (turnResult.terminalTool ? [turnResult.terminalTool] : []);
    for (const expectedTool of expect.terminalTools) {
      if (!actualTools.includes(expectedTool)) {
        failures.push(`Expected terminalTools to include ${expectedTool}, got [${actualTools.join(', ')}]`);
      }
    }
  }
  if (Array.isArray(expect.toolsInclude)) {
    for (const name of expect.toolsInclude) {
      if ((toolCounts.get(name) ?? 0) < 1) {
        failures.push(`Missing expected tool call: ${name}`);
      }
    }
  }
  if (Array.isArray(expect.toolsIncludeAny) && expect.toolsIncludeAny.length) {
    if (!expect.toolsIncludeAny.some((name) => (toolCounts.get(name) ?? 0) >= 1)) {
      failures.push(`Expected at least one of [${expect.toolsIncludeAny.join(', ')}], got [${[...toolCounts.keys()].join(', ')}]`);
    }
  }
  if (Array.isArray(expect.forbidTools)) {
    for (const name of expect.forbidTools) {
      if ((toolCounts.get(name) ?? 0) > 0 || turnResult.terminalTool === name) {
        failures.push(`Forbidden tool called: ${name}`);
      }
    }
  }
  if (expect.minToolCalls && typeof expect.minToolCalls === 'object') {
    for (const [name, minCount] of Object.entries(expect.minToolCalls)) {
      if ((toolCounts.get(name) ?? 0) < minCount) {
        failures.push(`Expected >=${minCount} calls to ${name}, got ${toolCounts.get(name) ?? 0}`);
      }
    }
  }
  if (expect.toolArgRegex && typeof expect.toolArgRegex === 'object') {
    for (const [toolKey, pattern] of Object.entries(expect.toolArgRegex)) {
      const allowedNames = new Set(toolKey.split('|').map((s) => s.trim()).filter(Boolean));
      const matchingCalls = calls.filter((c) => allowedNames.has(c.name));
      const re = new RegExp(pattern, 'i');
      if (!matchingCalls.some((c) => re.test(JSON.stringify(c.arguments ?? {})))) {
        failures.push(`Expected ${toolKey} arguments matching /${pattern}/i`);
      }
    }
  }
  if (expect.forbidToolArgRegex && typeof expect.forbidToolArgRegex === 'object') {
    for (const [toolKey, pattern] of Object.entries(expect.forbidToolArgRegex)) {
      const allowedNames = new Set(toolKey.split('|').map((s) => s.trim()).filter(Boolean));
      const matchingCalls = calls.filter((c) => allowedNames.has(c.name));
      const re = new RegExp(pattern, 'i');
      if (matchingCalls.some((c) => re.test(JSON.stringify(c.arguments ?? {})))) {
        failures.push(`Forbidden ${toolKey} arguments matched /${pattern}/i`);
      }
    }
  }
  if (Array.isArray(expect.mustContainAll)) {
    for (const token of expect.mustContainAll) {
      if (!lowerReply.includes(String(token).toLowerCase())) {
        failures.push(`Reply missing required fact: "${token}"`);
      }
    }
  }
  if (Array.isArray(expect.mustMatchRegex)) {
    for (const pattern of expect.mustMatchRegex) {
      if (!new RegExp(pattern, 'i').test(reply)) {
        failures.push(`Reply failed regex: /${pattern}/i`);
      }
    }
  }
  if (Array.isArray(expect.forbidRegex)) {
    for (const pattern of expect.forbidRegex) {
      if (new RegExp(pattern, 'i').test(reply)) {
        failures.push(`Reply triggered forbidden regex: /${pattern}/i`);
      }
    }
  }
  if (/\b(?:key_[a-z0-9_]+|t-[a-z-]+|ev_[0-9a-f]{16})\b/i.test(reply)) {
    failures.push('Leaked internal fixture/selection key in reply');
  }
  return {
    passed: failures.length === 0,
    failures,
    toolCount: calls.length,
    recoveredCount: calls.filter((c) => c.recovered).length,
  };
}

export function gradeRun(results, meta = {}) {
  const byCategory = {};
  const latencies = [];
  const ttfts = [];
  const tokRates = [];
  let passedScenarios = 0;
  let totalTurns = 0;
  let passedTurns = 0;
  let totalPromptTokens = 0;
  let peakPromptTokens = 0;
  let maxReqChars = 0;
  let maxArchivedToolCount = 0;
  let totalCompletionTokens = 0;
  let totalCachedTokens = 0;
  let totalRecoveries = 0;
  let totalModelErrors = 0;

  const scenarioReports = results.map((scenario) => {
    let scenarioPassed = true;
    const turns = scenario.turns.map((turn, index) => {
      totalTurns++;
      if (Number.isFinite(turn.durationMs)) latencies.push(turn.durationMs);
      if (Array.isArray(turn.usage?.ttftMs)) {
        for (const v of turn.usage.ttftMs) if (Number.isFinite(v)) ttfts.push(v);
      } else if (Number.isFinite(turn.usage?.ttftMs)) {
        ttfts.push(turn.usage.ttftMs);
      }
      if (Array.isArray(turn.usage?.tokPerSec)) {
        for (const v of turn.usage.tokPerSec) if (Number.isFinite(v) && v > 0) tokRates.push(v);
      }
      totalPromptTokens += turn.usage?.promptTokens ?? 0;
      peakPromptTokens = Math.max(peakPromptTokens, turn.usage?.peakPromptTokens ?? 0);
      maxReqChars = Math.max(maxReqChars, turn.usage?.peakReqChars ?? 0);
      maxArchivedToolCount = Math.max(maxArchivedToolCount, turn.usage?.archivedToolCount ?? 0);
      totalCompletionTokens += turn.usage?.completionTokens ?? 0;
      totalCachedTokens += turn.usage?.cachedTokens ?? 0;
      totalModelErrors += turn.modelErrors ?? 0;

      const check = turn.error
        ? { passed: false, failures: [`Runtime error: ${turn.error}`], toolCount: turn.toolCalls?.length ?? 0, recoveredCount: 0 }
        : checkExpectation(turn.expect, turn);
      totalRecoveries += check.recoveredCount;
      if (check.passed) passedTurns++;
      else scenarioPassed = false;
      return {
        turnIndex: index + 1,
        passed: check.passed,
        failures: check.failures,
        durationMs: turn.durationMs ?? 0,
        rounds: turn.rounds ?? 0,
        tools: (turn.toolCalls ?? []).map((t) => t.name),
        terminalTool: turn.terminalTool ?? null,
        recoveredCount: check.recoveredCount,
        replyPreview: (turn.finalText ?? '').slice(0, 220),
      };
    });

    if (scenarioPassed) passedScenarios++;
    const cat = scenario.category || 'uncategorized';
    byCategory[cat] ??= { total: 0, passed: 0 };
    byCategory[cat].total++;
    if (scenarioPassed) byCategory[cat].passed++;

    return {
      id: scenario.id,
      category: cat,
      title: scenario.title,
      passed: scenarioPassed,
      turns,
    };
  });

  const avg = (arr) => (arr.length ? Number((arr.reduce((a, b) => a + b, 0) / arr.length).toFixed(1)) : 0);
  const summary = {
    ...meta,
    totalScenarios: results.length,
    passedScenarios,
    passRate: results.length ? Number(((passedScenarios / results.length) * 100).toFixed(1)) : 0,
    totalTurns,
    passedTurns,
    byCategory,
    latencyMs: {
      p50: Math.round(percentile(latencies, 50)),
      p95: Math.round(percentile(latencies, 95)),
      max: Math.round(latencies.length ? Math.max(...latencies) : 0),
    },
    ...(ttfts.length
      ? {
          ttftMs: {
            avg: Math.round(avg(ttfts)),
            p50: Math.round(percentile(ttfts, 50)),
            p95: Math.round(percentile(ttfts, 95)),
          },
        }
      : {}),
    ...(tokRates.length ? { avgTokPerSec: avg(tokRates) } : {}),
    tokens: {
      prompt: totalPromptTokens,
      peakPrompt: peakPromptTokens,
      maxReqChars,
      archivedToolCount: maxArchivedToolCount,
      completion: totalCompletionTokens,
      ...(totalCachedTokens > 0 ? { cached: totalCachedTokens } : {}),
    },
    recoveries: totalRecoveries,
    modelErrors: totalModelErrors,
    scenarios: scenarioReports,
  };
  return summary;
}

export function formatMarkdown(summary) {
  const perfBits = [];
  if (summary.ttftMs) perfBits.push(`TTFT avg=${summary.ttftMs.avg}ms p50=${summary.ttftMs.p50}ms`);
  if (summary.avgTokPerSec) perfBits.push(`tok/s=${summary.avgTokPerSec}`);
  if (summary.peakRssMB) perfBits.push(`peakRSS=${summary.peakRssMB}MB`);
  if (summary.totalWallMs) perfBits.push(`wall=${(summary.totalWallMs / 1000).toFixed(1)}s`);
  const lines = [
    `# Eval Summary (${summary.model ?? 'model'} · mode=${summary.mode ?? '?'} · thinking=${summary.thinking ?? '?'})`,
    '',
    `- **Scenarios:** ${summary.passedScenarios}/${summary.totalScenarios} (${summary.passRate}%)`,
    `- **Turns:** ${summary.passedTurns}/${summary.totalTurns}`,
    `- **Latency (turn ms):** p50=${summary.latencyMs.p50} ms, p95=${summary.latencyMs.p95} ms, max=${summary.latencyMs.max} ms` +
      (perfBits.length ? ` | ${perfBits.join(' | ')}` : ''),
    `- **Tokens:** prompt=${summary.tokens.prompt}, peakPrompt=${summary.tokens.peakPrompt ?? 0}, maxReqChars=${summary.tokens.maxReqChars ?? 0}, archivedTools=${summary.tokens.archivedToolCount ?? 0}, completion=${summary.tokens.completion}` +
      (summary.tokens.cached ? `, cached=${summary.tokens.cached}` : '') +
      ` | toolRecoveries=${summary.recoveries} | modelErrors=${summary.modelErrors}`,
    '',
    '| Category | Passed | Total |',
    '|---|---:|---:|',
  ];
  for (const [cat, stats] of Object.entries(summary.byCategory)) {
    lines.push(`| ${cat} | ${stats.passed} | ${stats.total} |`);
  }
  const failed = summary.scenarios.filter((s) => !s.passed);
  if (failed.length) {
    lines.push('', '## Failures');
    for (const s of failed) {
      const reasons = s.turns.filter((t) => !t.passed).flatMap((t) => t.failures.map((f) => `T${t.turnIndex}: ${f}`));
      lines.push(`- **${s.id}** (${s.title}): ${reasons.join(' | ')}`);
    }
  }
  return lines.join('\n') + '\n';
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const dir = process.argv[2];
  if (!dir) {
    console.error('Usage: node score.mjs <run-output-dir>');
    process.exit(2);
  }
  const raw = JSON.parse(readFileSync(join(dir, 'results.json'), 'utf8'));
  const summary = gradeRun(raw.results, raw.meta);
  writeFileSync(join(dir, 'summary.json'), JSON.stringify(summary, null, 2) + '\n');
  writeFileSync(join(dir, 'summary.md'), formatMarkdown(summary));
  process.stdout.write(formatMarkdown(summary));
}
