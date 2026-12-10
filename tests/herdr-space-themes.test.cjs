'use strict';
// Regression check, run in CI: node --test tests/herdr-space-themes.test.cjs
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '../private_dot_config/herdr-app');
const COLORS = ['ansi1', 'ansi2', 'ansi3', 'ansi4', 'ansi5', 'ansi6'];
const TINTED = ['chrome', 'canvas', 'raised'];
const themes = Object.fromEntries(COLORS.map(c => [c, JSON.parse(fs.readFileSync(path.join(root, `themes/space-${c}.json`), 'utf8'))]));
const without = (object, keys) => Object.fromEntries(Object.entries(object).filter(([k]) => !keys.includes(k)));

test('every theme the mod can pick exists, and nothing else', () => {
  const files = fs.readdirSync(path.join(root, 'themes')).filter(f => f.startsWith('space-')).sort();
  assert.deepEqual(files, COLORS.map(c => `space-${c}.json`));
  const mod = fs.readFileSync(path.join(root, 'mods/space-theme/main.js'), 'utf8');
  for (const c of COLORS) assert.match(mod, new RegExp(`"${c}"`));
});

test('themes share one terminal palette and differ only in the tinted surfaces', () => {
  const [first, ...rest] = COLORS.map(c => themes[c]);
  assert.equal(first.ansi.length, 16);
  for (const theme of rest) {
    assert.deepEqual(without(theme, ['colors']), without(first, ['colors']));
    assert.deepEqual(without(theme.colors, TINTED), without(first.colors, TINTED));
  }
  for (const key of TINTED) assert.equal(new Set(COLORS.map(c => themes[c].colors[key])).size, COLORS.length, key);
});

test('tinted surfaces mix moss 35% toward the space color, then 25% toward black', () => {
  // moss as Herdr 0.1.20 resolves it; space colors match the space icons.
  const MOSS = { chrome: '#0e1311', canvas: '#121815', raised: '#2a302e' };
  const SPACE = { ansi1: '#d9649a', ansi2: '#3fae6a', ansi3: '#e3814f', ansi4: '#5b8def', ansi5: '#8b7cf6', ansi6: '#22a99a' };
  const channel = (hex, i) => parseInt(hex.slice(1 + 2 * i, 3 + 2 * i), 16);
  const mix = (base, ink, weight) => '#' + [0, 1, 2]
    .map(i => Math.round(channel(base, i) + (channel(ink, i) - channel(base, i)) * weight).toString(16).padStart(2, '0')).join('');
  for (const c of COLORS) {
    for (const key of TINTED) assert.equal(themes[c].colors[key], mix(mix(MOSS[key], SPACE[c], 0.35), '#000000', 0.25), `${c} ${key}`);
  }
});

test('all colors are plain hex values', () => {
  for (const theme of Object.values(themes)) {
    for (const value of [theme.background, theme.foreground, theme.selection, theme.cursor, ...theme.ansi, ...Object.values(theme.colors)]) {
      assert.match(value, /^#[0-9a-f]{6}([0-9a-f]{2})?$/);
    }
  }
});
