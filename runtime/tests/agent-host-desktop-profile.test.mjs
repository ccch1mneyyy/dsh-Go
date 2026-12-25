import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { desktopPatch } from '../agent-host/lib/desktop-hive.js';
import { parseDocument } from '../agent-host/lib/desktop-profile-yaml.mjs';

const id = 'dsh-go-desktop-hive';
const win = { id, name: 'C:/Desk Data/dsh/desktop-plugin/web-hive-plugin.js', config: { desktop: true, dataRoot: 'C:\\Desk Data' } };
const quote = JSON.stringify;
const canonical = entry => quote({ insert: [entry] });
const reordered = (entry, nl) => `{"insert": [\n    {"config": {"dataRoot": ${quote(entry.config.dataRoot)}, "desktop": true},\n     "name": ${quote(entry.name).replace('plugin.js', 'plugin.\\\n       js')},\n     "id": ${quote(entry.id)}}\n  ]}`.replaceAll('\n', nl);
const cli = fileURLToPath(new URL('../agent-host/bin/dsh-go-agents.js', import.meta.url));

test('the actual CLI survives a Desktop reformat and uninstalls only its entry', async t => {
  const home = await mkdtemp(join(tmpdir(), 'dsh desktop normalization '));
  t.after(() => rm(home, { recursive: true, force: true }));
  const profile = join(home, 'profiles', 'desktop'), data = join(home, 'host data');
  await mkdir(profile, { recursive: true });
  const file = join(profile, 'cordis.patch.yml');
  const run = action => execFileSync(process.execPath, [cli, 'desktop-hive', action, '--data', data],
    { env: { ...process.env, DSH_HOME: home }, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] }).trim();
  await writeFile(file, '[]\r\n');
  assert.match(run('on'), /: on$/m);
  const [entry] = JSON.parse(await readFile(file, 'utf8'))[0].insert;
  const prefix = '\uFEFF# Desktop\r\n---\r\n- id: local\r\n  value: !!js an.expression\r\n';
  const suffix = '# keep this comment\r\n- id: other\r\n';
  const normalized = prefix + '- ' + reordered(entry, '\r\n') + '\r\n' + suffix;
  await writeFile(file, normalized);
  assert.match(run('status'), /: on$/m);
  assert.match(run('on'), /: on$/m);
  assert.equal(await readFile(file, 'utf8'), normalized);
  assert.match(run('off'), /: off$/m);
  assert.equal(await readFile(file, 'utf8'), prefix + suffix);
  assert.match(run('status'), /: off$/m);
});

test('Windows path folding, map order and newline style do not change ownership', () => {
  for (const nl of ['\n', '\r\n']) {
    const text = '- ' + reordered(win, nl) + nl;
    assert.equal(desktopPatch(text, win, 'status'), true);
    assert.equal(desktopPatch(text, win, 'on'), text);
    const off = desktopPatch(text, win, 'off');
    assert.equal(off, '[]' + nl);
    assert.equal(desktopPatch(desktopPatch(off, win, 'on'), win, 'off'), off);
  }
});

for (const [label, before, after] of [
  ['first', `[${canonical(win)}, # keep,comma\n {id: a}]`, '[ # keep,comma\n {id: a}]'],
  ['middle', `[{id: a}, ${canonical(win)}, {id: c}]`, '[{id: a},  {id: c}]'],
  ['last', `[{id: a}, # keep\n ${canonical(win)}]`, '[{id: a} # keep\n ]'],
  ['sole with trailing separator', `[ ${canonical(win)} , # end\n ]`, '[   # end\n ]'],
]) {
  test('flow list removal: ' + label, () => {
    assert.equal(desktopPatch(before, win, 'status'), true);
    assert.equal(desktopPatch(before, win, 'off'), after);
    assert.equal(desktopPatch(after, win, 'status'), false);
  });
}

test('arbitrary indentation, block mappings and neighboring comments survive', () => {
  const original = '\uFEFF# own profile\r\n---\r\n  - name: other\r\n    config: !!js local.expression\r\n';
  assert.equal(desktopPatch(desktopPatch(original, win, 'on'), win, 'off'), original);
  const block = `  - insert:\n      - name: ${win.name}\n        config:\n          dataRoot: '${win.config.dataRoot}'\n          desktop: true\n        id: ${id}\n`;
  const head = '# header\n', tail = '# not ours\n  - name: other\n';
  assert.equal(desktopPatch(head + block + tail, win, 'off'), head + tail);
});

test('a literal mention in comments or another plugin is not ownership', () => {
  const original = `- id: foreign\n  config: {id: ${id}} # ${id}\n`;
  assert.equal(desktopPatch(original, win, 'status'), false);
  assert.equal(desktopPatch(desktopPatch(original, win, 'on'), win, 'off'), original);
});

test('do not overwrite foreign, mixed, duplicate, referenced, or modified entries', () => {
  for (const source of [
    '[{id: dsh-go-desktop-hive}]',
    '- ' + canonical({ ...win, config: { ...win.config, dataRoot: 'D:\\Other' } }),
    '- ' + canonical({ ...win, disabled: true }),
    '- ' + quote({ insert: [win, { id: 'foreign' }] }),
    `[${canonical(win)},${canonical(win)}]`,
    `- &owned ${canonical(win)}\n- *owned\n`,
    `[{insert:[{id: ${id}, name: !!js foo, config: {desktop: true}}]}]`,
  ]) {
    for (const action of ['on', 'off']) assert.throws(() => desktopPatch(source, win, action));
  }
});

test('malformed, duplicate-key and multi-document configurations cannot be rewritten', () => {
  for (const source of ['{not: a-list}', '[{x: ', '- one: 1\n  one: 2\n', '- {x: y}\n---\n[]\n']) {
    for (const action of ['on', 'off']) assert.throws(() => desktopPatch(source, win, action));
  }
});

test('removing an annotated row does not erase the author’s comments', () => {
  const row = canonical(win).replace('"name":', '\n# keep the install note\n"name":');
  const block = '# head\n- # keep this too\n  ' + row.replaceAll('\n', '\n  ') + '\n- id: other\n';
  const flow = '[{id: first},' + row + ',{id: last}]';
  for (const text of [block, flow]) {
    assert.equal(desktopPatch(text, win, 'status'), true);
    const off = desktopPatch(text, win, 'off');
    assert.match(off, /# keep the install note/);
    if (text === block) assert.match(off, /# keep this too/);
    assert.equal(desktopPatch(off, win, 'status'), false);
  }
});

test('foreign anchors, aliases, tags and comma/newline variations round-trip byte for byte', () => {
  for (const original of [
    '[ # no plugins\n ]\n',
    '\uFEFF- {id: local}',
    '---\n- &local { id: local, disabled: true }\n- *local\n...\n',
    '!custom [{id: local, note: "a,b#c"}]',
    '\uFEFF---\r\n  - id: other\r\n    config: !!js ["# literal", 1]\r\n...\r\n',
  ]) {
    const on = desktopPatch(original, win, 'on');
    assert.equal(desktopPatch(on, win, 'status'), true);
    assert.equal(desktopPatch(on, win, 'off'), original);
  }
});

test('merges or aliases cannot conceal an existing id or delete referenced content', () => {
  const defaults = `- id: external\n  fields: &fields {id: ${id}}\n`;
  for (const source of [
    '%YAML 1.1\n---\n' + defaults + '- insert: [{<<: *fields, name: /plugin, config: {desktop: true}}]\n',
    '- id: external\n  op: &op ' + canonical(win) + '\n- <<: *op\n',
    defaults + '- insert: [{<<: [*fields]}]\n',
    '- &key id\n- ? *key\n  : ' + id + '\n',
    '- *missing\n', '- &loop {<<: *loop}\n',
  ]) {
    for (const action of ['on', 'off']) assert.throws(() => desktopPatch(source, win, action));
  }
  for (const safe of [
    defaults + '- insert: [{<<: *fields, id: other}]\n',
    '- id: foreign\n  data: &safe {id: foreign}\n- insert: [{<<: *safe}]\n',
  ]) assert.equal(desktopPatch(desktopPatch(safe, win, 'on'), win, 'off'), safe);
});

// A flow sequence can represent a one-pair mapping without braces. Its
// explicit-key indicator belongs to the sequence item, outside the AST range.
const explicit = entry => '? insert: [' + quote(entry) + ']';

test('flow explicit-key removal keeps every neighboring operation a map', () => {
  const row = explicit(win);
  const cases = [
    ['[' + row + ', {id: local}]', '[  {id: local}]', ['local']],
    ['[{id: first}, ' + row + ', {id: last}]', '[{id: first},   {id: last}]', ['first', 'last']],
    ['[{id: local}, ' + row + ']', '[{id: local}  ]', ['local']],
    ['[' + row + ']', '[ ]', []],
    ['[' + row + ', # trailing\n ]', '[  # trailing\n ]', []],
    ['[? # keep this note\r\n insert: [' + quote(win) + '], {id: local}]',
      '[ # keep this note\r\n  {id: local}]', ['local']],
    ['[{? insert: [' + quote(win) + ']}, {id: local}]', '[ {id: local}]', ['local']],
  ];
  for (const [before, expected, neighbors] of cases) {
    assert.equal(desktopPatch(before, win, 'status'), true);
    assert.equal(desktopPatch(before, win, 'on'), before);
    const after = desktopPatch(before, win, 'off');
    assert.equal(after, expected, before);
    const doc = parseDocument(after, { resolveKnownTags: false });
    assert.deepEqual(doc.errors, []);
    assert.deepEqual(doc.contents.items.map(m => m?.items?.[0]?.key?.value), neighbors.map(() => 'id'));
    assert.deepEqual(doc.contents.items.map(m => m?.items?.[0]?.value?.value), neighbors);
    assert.equal(desktopPatch(after, win, 'status'), false);
    assert.equal(desktopPatch(after, win, 'off'), after);
  }
});

test('actual CLI disables explicit-key rows without corrupting a synthetic profile', async t => {
  const home = await mkdtemp(join(tmpdir(), 'dsh desktop explicit keys '));
  t.after(() => rm(home, { recursive: true, force: true }));
  const profile = join(home, 'profiles', 'desktop'), data = join(home, 'host data');
  await mkdir(profile, { recursive: true });
  const file = join(profile, 'cordis.patch.yml');
  const run = action => execFileSync(process.execPath, [cli, 'desktop-hive', action, '--data', data],
    { env: { ...process.env, HOME: home, DSH_HOME: home }, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] }).trim();
  await writeFile(file, '[]\r\n');
  assert.match(run('on'), /: on$/m);
  const [entry] = JSON.parse(await readFile(file, 'utf8'))[0].insert;
  const row = explicit(entry);
  for (const [before, after] of [
    ['[' + row + ', {id: local}]\r\n', '[  {id: local}]\r\n'],
    ['[{id: local}, ' + row + ']\r\n', '[{id: local}  ]\r\n'],
    ['[? # keep\r\n insert: [' + quote(entry) + '], {id: local}]\r\n',
      '[ # keep\r\n  {id: local}]\r\n'],
  ]) {
    await writeFile(file, before);
    assert.match(run('status'), /: on$/m);
    assert.match(run('off'), /: off$/m);
    assert.equal(await readFile(file, 'utf8'), after);
    assert.match(run('status'), /: off$/m);
  }
});

test('a foreign explicit pair, opaque tag and local key keep their shapes', () => {
  const row = explicit(win);
  const prefix = '[? id: foreign, ';
  const suffix = ', {id: local, config: !!js local.expression}, ? name: "? literal"]';
  const original = prefix + row + suffix;
  const expected = prefix + ' ' + suffix.slice(1);
  const result = desktopPatch(original, win, 'off');
  assert.equal(result, expected);
  assert.equal(desktopPatch(result, win, 'status'), false);
  assert.deepEqual(parseDocument(result, { resolveKnownTags: false }).errors, []);
});

test('actual CLI warns to disable before downgrading, still supports indented profiles', async t => {
  const home = await mkdtemp(join(tmpdir(), 'dsh desktop downgrade '));
  t.after(() => rm(home, { recursive: true, force: true }));
  const profile = join(home, 'profiles', 'desktop'), data = join(home, 'host data');
  await mkdir(profile, { recursive: true });
  const file = join(profile, 'cordis.patch.yml');
  const text = '  - id: local\r\n    config: !!js local.expression\r\n';
  const run = action => spawnSync(process.execPath, [cli, 'desktop-hive', action, '--data', data],
    { env: { ...process.env, HOME: home, DSH_HOME: home }, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] });
  await writeFile(file, text);
  const on = run('on');
  assert.equal(on.status, 0);
  assert.match(on.stderr, /Before downgrading agent-host, run desktop-hive off with this version and the same data directory/);
  const status = run('status');
  assert.equal(status.status, 0);
  assert.match(status.stdout, /: on$/m);
  assert.equal(status.stderr, '');
  const off = run('off');
  assert.equal(off.status, 0);
  assert.match(off.stdout, /: off$/m);
  assert.equal(off.stderr, '');
  assert.equal(await readFile(file, 'utf8'), text);
});
