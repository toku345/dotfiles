'use strict';
// Regression check, run in CI: node --test tests/herdr-bottom-tabs.test.cjs
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '../private_dot_config/herdr-app');
const layout = JSON.parse(fs.readFileSync(path.join(root, 'layouts/bottom-tabs.json'), 'utf8'));
const modDir = path.join(root, 'mods/sheet-tabs-bottom');

const nodes = [];
(function walk(node) {
  nodes.push(node);
  for (const child of node.children ?? []) walk(child);
})(layout);
const byId = Object.fromEntries(nodes.map(n => [n.id, n]));

test('node ids are unique', () => {
  assert.equal(Object.keys(byId).length, nodes.length);
});

test('the tab row sits below the terminals, with the space theme after it', () => {
  assert.equal(byId.work.type, 'column');
  const ids = byId.work.children.map(c => c.id);
  assert.deepEqual(ids, ['work-top', 'work-body', 'tabs', 'space-theme']);
  assert.deepEqual(byId.tabs.content, { mod: 'sheet-tabs-bottom' });
  assert.deepEqual(byId['space-theme'].content, { mod: 'space-theme' });
  assert.equal(byId['space-theme'].size.px, 0);
});

test('managed mods the layout uses exist', () => {
  for (const mod of ['sheet-tabs-bottom', 'space-theme']) {
    assert.ok(fs.existsSync(path.join(root, 'mods', mod, 'main.js')), mod);
  }
  assert.ok(fs.existsSync(path.join(root, layout.preview)), layout.preview);
});

test('the mod uses its own asset paths and the node ids it resizes', () => {
  const sources = fs.readdirSync(modDir).filter(f => f.endsWith('.js')).map(f => fs.readFileSync(path.join(modDir, f), 'utf8'));
  for (const source of sources) {
    assert.doesNotMatch(source, /mods\/sheet-tabs\//);
    for (const [, id] of source.matchAll(/id: "([^"]+)"/g)) assert.ok(byId[id], `layout has no node "${id}"`);
    for (const [, id] of source.matchAll(/findNode\(root, "([^"]+)"\)/g)) assert.ok(byId[id], `layout has no node "${id}"`);
  }
});

test('files the mod loads exist', () => {
  for (const file of fs.readdirSync(modDir).filter(f => f.endsWith('.js'))) {
    const source = fs.readFileSync(path.join(modDir, file), 'utf8');
    for (const [, rel] of source.matchAll(/from "\.\/([^"]+)"/g)) assert.ok(fs.existsSync(path.join(modDir, rel)), `${file} imports ${rel}`);
    for (const [, asset] of source.matchAll(/mods\/sheet-tabs-bottom\/([^`"]+)/g)) {
      const names = asset.includes('${side}') ? ['left', 'right'].map(side => asset.replace('${side}', side)) : [asset];
      for (const name of names) assert.ok(fs.existsSync(path.join(modDir, name)), `${file} uses ${name}`);
    }
  }
});

test('option patches only name nodes in the layout', () => {
  for (const [key, option] of Object.entries(layout.options ?? {})) {
    for (const patch of Object.values(option.set ?? {})) {
      for (const id of Object.keys(patch)) assert.ok(byId[id], `${key} patches unknown node "${id}"`);
    }
  }
});

test('the derived mod carries the upstream license', () => {
  assert.match(fs.readFileSync(path.join(modDir, 'LICENSE'), 'utf8'), /Apache License\s+Version 2\.0/);
});
