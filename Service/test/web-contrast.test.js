import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const css = readFileSync(new URL('../public/app/assets/app.css', import.meta.url), 'utf8');

function rootTokens(source) {
  const match = source.match(/:root\{([^}]+)\}/);
  assert.ok(match, 'app.css must define :root tokens');
  const tokens = new Map();
  for (const decl of match[1].split(';')) {
    const colon = decl.indexOf(':');
    if (colon === -1) continue;
    const name = decl.slice(0, colon).trim();
    const value = decl.slice(colon + 1).trim();
    if (name.startsWith('--')) tokens.set(name, value);
  }
  return tokens;
}

function relativeLuminance(hex) {
  let clean = hex.replace('#', '');
  if (clean.length === 3) clean = clean.split('').map(c => c + c).join('');
  const channels = [0, 2, 4].map(i => {
    const v = parseInt(clean.slice(i, i + 2), 16) / 255;
    return v <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4;
  });
  return 0.2126 * channels[0] + 0.7152 * channels[1] + 0.0722 * channels[2];
}

function contrastRatio(a, b) {
  const la = relativeLuminance(a);
  const lb = relativeLuminance(b);
  return (Math.max(la, lb) + 0.05) / (Math.min(la, lb) + 0.05);
}

function resolveColor(value, tokens) {
  const varMatch = value.match(/var\((--[^,)]+)/);
  return varMatch ? tokens.get(varMatch[1]) : value;
}

function rulesForSelector(source, selector) {
  const escaped = selector.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  const pattern = new RegExp(`(?:^|[}\\s])${escaped}\\{([^}]*)\\}`, 'g');
  return [...source.matchAll(pattern)].map(m => m[1]);
}

test('semantic contrast tokens meet WCAG 2.2 AA minimums while keeping --line soft', () => {
  const tokens = rootTokens(css);
  const cream = tokens.get('--cream');
  const paper = tokens.get('--paper');
  const line = tokens.get('--line');
  const controlBorder = tokens.get('--control-border');
  const trendPrevious = tokens.get('--trend-previous');

  assert.equal(cream, '#fbf6ea');
  assert.equal(paper, '#fffdf7');
  assert.equal(line, '#e6dccb');
  assert.ok(controlBorder, '--control-border token must be defined');
  assert.ok(trendPrevious, '--trend-previous token must be defined');

  assert.ok(contrastRatio(controlBorder, cream) >= 3, '--control-border vs --cream must be >= 3:1');
  assert.ok(contrastRatio(controlBorder, paper) >= 3, '--control-border vs --paper must be >= 3:1');
  assert.ok(contrastRatio(trendPrevious, cream) >= 3, '--trend-previous vs --cream must be >= 3:1');
  assert.ok(contrastRatio(trendPrevious, paper) >= 3, '--trend-previous vs --paper must be >= 3:1');
});

test('interactive control borders use --control-border instead of --line', () => {
  const controls = [
    '.tabs button',
    '.date-picker input',
    '.health-controls input',
    '.metric-button',
    '.trend-controls select',
    '.feed-url input',
    '.feed-link-row input',
  ];

  for (const selector of controls) {
    const blocks = rulesForSelector(css, selector);
    assert.ok(blocks.length > 0, `expected rule for ${selector}`);
    const joined = blocks.join(';');
    assert.match(joined, /border:[^;]*var\(--control-border\)/, `${selector} must use var(--control-border)`);
    assert.doesNotMatch(joined, /border[^;]*var\(--line\)/, `${selector} must not use var(--line)`);
  }

  assert.doesNotMatch(css, /\.feed-api-credentials\s+\.button\{/);
});

test('previous-period trend graphics are opaque, dashed, and meet 3:1 contrast', () => {
  const blocks = rulesForSelector(css, '.trend-previous');
  assert.ok(blocks.length > 0);
  const body = blocks.join(';');
  assert.doesNotMatch(body, /opacity\s*:/);
  assert.match(body, /stroke:\s*var\(--trend-previous\)/);
  assert.match(body, /fill:\s*var\(--trend-previous\)/);

  const polyline = rulesForSelector(css, '.trend-previous polyline').join(';');
  assert.match(polyline, /stroke-dasharray:/);

  const circle = rulesForSelector(css, '.trend-previous circle').join(';');
  assert.match(circle, /fill:\s*var\(--paper\)/);
  assert.match(circle, /stroke:\s*var\(--trend-previous\)/);
});

test('completed and skipped calendar buttons avoid opacity and meet 4.5:1 text contrast on mint, lilac, and paper', () => {
  const tokens = rootTokens(css);

  const completedBase = rulesForSelector(css, '.calendar-event.event-completed').join(';');
  const skippedBase = rulesForSelector(css, '.event-skipped').join(';');

  assert.ok(completedBase.length > 0);
  assert.ok(skippedBase.length > 0);
  assert.doesNotMatch(completedBase, /opacity\s*:/);
  assert.doesNotMatch(skippedBase, /opacity\s*:/);
  assert.match(skippedBase, /border-style:\s*dashed/);
  assert.match(skippedBase, /text-decoration:\s*line-through/);
  assert.match(rulesForSelector(css, '.event-completed strong').join(';'), /text-decoration:\s*line-through/);

  const completedColor = resolveColor(completedBase.match(/(?:^|;)color:\s*([^;]+)/)[1], tokens);
  const skippedColor = resolveColor(skippedBase.match(/(?:^|;)color:\s*([^;]+)/)[1], tokens);

  const completedSurfaces = [
    ['mint', '.calendar-event.event-completed'],
    ['lilac', '.calendar-event.event-cue.event-completed'],
    ['paper', '.calendar-event.event-free.event-completed'],
  ];
  for (const [surface, selector] of completedSurfaces) {
    const bgMatch = rulesForSelector(css, selector).join(';').match(/background:\s*([^;]+)/);
    assert.ok(bgMatch, `${selector} must define an opaque background`);
    const bg = resolveColor(bgMatch[1], tokens);
    assert.ok(contrastRatio(completedColor, bg) >= 4.5, `completed ${surface} text contrast must be >= 4.5:1`);
  }

  const skippedSurfaces = [
    ['mint', '.event-skipped'],
    ['lilac', '.event-cue.event-skipped'],
    ['paper', '.event-free.event-skipped'],
  ];
  for (const [surface, selector] of skippedSurfaces) {
    const bgMatch = rulesForSelector(css, selector).join(';').match(/background:\s*([^;]+)/);
    assert.ok(bgMatch, `${selector} must define an opaque background`);
    const bg = resolveColor(bgMatch[1], tokens);
    assert.ok(contrastRatio(skippedColor, bg) >= 4.5, `skipped ${surface} text contrast must be >= 4.5:1`);
  }
});
