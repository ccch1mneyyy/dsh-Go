// Compile the pinned upstream sources and their generated Host/Client faces.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { createRequire } from 'node:module';
import { fileURLToPath, pathToFileURL } from 'node:url';

const DSH_VERSION = '0.3.0-alpha.1';
const UPSTREAM_COMMIT = '741a7ae1a55f760398cf93ae3fd9dbd97cb07e90';
assert.equal(process.argv.length, 6, 'source, prefix, tools and output directories are required');
const [upstream, prefix, tools, output] = process.argv.slice(2).map(value => path.resolve(value));
assert.equal(execFileSync('git', ['rev-parse', 'HEAD'], { cwd: upstream, encoding: 'utf8' }).trim(),
  UPSTREAM_COMMIT, 'source checkout must name the official 0.3 release commit');
assert.equal(JSON.parse(execFileSync('git', ['show', 'HEAD:package.json'], { cwd: upstream, encoding: 'utf8' })).version, DSH_VERSION);
for (const input of [upstream, prefix, tools]) {
  const relative = path.relative(input, output);
  assert(relative !== '' && (relative === '..' || relative.startsWith('..' + path.sep) || path.isAbsolute(relative)),
    'output must be outside the read-only inputs');
}
for (const [name, version] of [
  ['typescript', '6.0.3'], ['tsdown', '0.22.2'], ['@deepseek-ai/dsh-typert-generator', DSH_VERSION],
]) {
  const manifest = JSON.parse(fs.readFileSync(path.join(tools, 'node_modules', name, 'package.json'), 'utf8'));
  assert.equal(manifest.version, version, name + ' must match the official locked build tool');
}
const require = createRequire(path.join(tools, 'package.json'));
const ts = (await import(pathToFileURL(require.resolve('typescript')))).default;
const { build } = await import(pathToFileURL(require.resolve('tsdown')));
const { WorkspaceTypertGenerator, writePackageArtifacts } = await import(pathToFileURL(require.resolve('@deepseek-ai/dsh-typert-generator')));
const { decoratorPlugin } = await import(pathToFileURL(require.resolve('@deepseek-ai/dsh-typert-generator/tsdown')));
// All generated lib files and source edits belong to a disposable checkout.
// A private repository borrows Git objects but never writes the caller's
// worktree or index. Explicit alternates also accept a sparse partial clone:
// cloning its whole reachable graph would demand unrelated asset objects.
// The Python caller owns output's parent, so its cleanup also removes this
// checkout if Node is killed before the finally block can run.
fs.mkdirSync(output, { recursive: true });
const temporary = fs.mkdtempSync(path.join(output, 'source-'));
const source = path.join(temporary, 'source');
const sourcePatch = fileURLToPath(new URL('./source.patch', import.meta.url));
async function bundle(pkg) {
  const configPath = path.join(pkg, 'tsconfig.json');
  const config = ts.readConfigFile(configPath, ts.sys.readFile);
  assert.equal(config.error, undefined, 'cannot read package TypeScript config');
  const parsed = ts.parseJsonConfigFileContent(config.config, ts.sys, pkg);
  assert.equal(parsed.errors.length, 0, 'invalid package TypeScript config');
  const program = ts.createProgram({ rootNames: parsed.fileNames,
    options: { ...parsed.options, composite: false, incremental: false } });
  // A Program preserves imported const enums; transpileModule leaves runtime
  // enum reads behind (0.3 PiAi's FiberState.ACTIVE is one real example).
  for (const input of parsed.fileNames) {
    const file = program.getSourceFile(input);
    assert(file, 'missing compiler source: ' + input);
    const result = program.emit(file, (target, data) => {
      fs.mkdirSync(path.dirname(target), { recursive: true });
      fs.writeFileSync(target, data);
    });
    assert.equal(result.emitSkipped, false, 'compiler skipped: ' + input);
    assert.equal(result.diagnostics.length, 0, 'emit diagnostics: ' + input);
  }
  // The upstream root tsdown.config.ts Host preset, restricted to this package.
  await build({ cwd: pkg, config: false, tsconfig: path.join(pkg, 'tsconfig.json'),
    entry: ['lib/types/index.js'], outDir: 'lib',
    format: ['esm'], platform: 'node', target: 'es2024', fixedExtension: false,
    dts: false, clean: false, plugins: [decoratorPlugin()] });
}

async function browser(out) {
  const installed = path.join(prefix, 'node_modules/@deepseek-ai/dsh-api-remotes');
  const pkg = path.join(source, 'packages/api/remotes');
  fs.cpSync(path.join(installed, 'lib/types'), path.join(pkg, 'lib/types'), { recursive: true });
  const input = fs.readFileSync(path.join(pkg, 'lib/types/client/index.js'), 'utf8');
  const alias = {};
  for (const [, specifier] of input.matchAll(/from '(@deepseek-ai\/[^']+\/remote)'/g)) {
    const name = specifier.slice(0, -'/remote'.length);
    const base = path.join(prefix, 'node_modules', name);
    const manifest = JSON.parse(fs.readFileSync(path.join(base, 'package.json'), 'utf8'));
    const exported = manifest.exports['./remote'];
    const relative = typeof exported === 'string' ? exported : exported.default;
    const target = path.join(source, manifest.repository.directory, relative);
    fs.mkdirSync(path.dirname(target), { recursive: true });
    fs.copyFileSync(name === '@deepseek-ai/dsh-llm'
      ? path.join(out, 'typert.remote-client.js') : path.join(base, relative), target);
    alias[specifier] = target;
  }
  const protocol = 'node_modules/@deepseek-ai/dsh-typert-protocol/lib/types/remote-info.js';
  const target = path.join(source, 'packages/typert/protocol/lib/types/remote-info.js');
  fs.mkdirSync(path.dirname(target), { recursive: true });
  for (const suffix of ['', '.map']) fs.copyFileSync(path.join(prefix, protocol + suffix), target + suffix);
  alias['@deepseek-ai/dsh-typert-protocol/remote-info'] = target;
  const preset = (await import(pathToFileURL(path.join(pkg, 'tsdown.config.ts')))).default;
  const [config] = preset({ env: { DSH_BUILD_FACE: 'client' } });
  await build({ ...config, cwd: pkg, config: false,
    inputOptions: { ...config.inputOptions, resolve: { ...config.inputOptions.resolve, alias } } });
  for (const suffix of ['', '.map']) fs.copyFileSync(path.join(pkg, 'lib/client.js' + suffix), path.join(out, 'remotes-client.js' + suffix));
}

try {
  execFileSync('git', ['init', '--quiet', source]);
  const objects = execFileSync('git', ['rev-parse', '--path-format=absolute', '--git-path', 'objects'], {
    cwd: upstream, encoding: 'utf8',
  }).trim();
  fs.writeFileSync(path.join(source, '.git/objects/info/alternates'), objects + '\n');
  execFileSync('git', ['config', 'remote.source.promisor', 'true'], { cwd: source });
  execFileSync('git', ['config', 'remote.source.url', upstream], { cwd: source });
  // Typert analyzes workspace-wide source declarations. Keep their real files,
  // including face configs, without materializing unrelated assets or archives.
  const tracked = execFileSync('git', ['ls-tree', '-r', '--name-only', UPSTREAM_COMMIT], {
    cwd: source, encoding: 'utf8', maxBuffer: 16 * 1024 * 1024,
  }).trimEnd().split('\n');
  const inputs = tracked.filter(name =>
    /^(?:(?:packages|vendor|apps|scripts|types)\/|[^/]+$)/.test(name)
    && /\.(?:[cm]?[jt]sx?|json|ya?ml)$/.test(name));
  const sparse = inputs.map(name => '/' + name.replace(/[\\*?\[\]]/g, '\\$&')).join('\n') + '\n';
  execFileSync('git', ['sparse-checkout', 'set', '--no-cone', '--stdin'], { cwd: source, input: sparse });
  execFileSync('git', ['checkout', '--detach', '--quiet', UPSTREAM_COMMIT], { cwd: source });
  // Tracked fixture symlinks may intentionally point outside this source set.
  // lstat confirms their Git entry without dereferencing an unrelated fixture.
  for (const name of inputs) fs.lstatSync(path.join(source, name));
  fs.symlinkSync(path.join(tools, 'node_modules'), path.join(source, 'node_modules'), 'junction');
  execFileSync('git', ['apply', '--check', sourcePatch], { cwd: source });
  for (const mode of ['pristine', 'candidate']) {
    if (mode === 'candidate') execFileSync('git', ['apply', sourcePatch], { cwd: source });
    const out = path.join(output, mode);
    fs.mkdirSync(out, { recursive: true });
    const llm = path.join(source, 'packages/llm/llm');
    // Same source-only generator options as upstream scripts/generate-typert.ts.
    const artifacts = new WorkspaceTypertGenerator(source, { checkDiagnostics: false, rejectBuildOutputs: true })
      .generate(['@deepseek-ai/dsh-llm'], ['host']);
    writePackageArtifacts(llm, artifacts);
    for (const file of ['typert.host.js', 'typert.host.d.ts', 'typert.remote-client.js', 'typert.remote-client.d.ts', 'typert.remote-client.d.ts.map']) {
      fs.copyFileSync(path.join(llm, 'lib', file), path.join(out, file));
    }
    await bundle(llm);
    fs.copyFileSync(path.join(llm, 'lib/index.js'), path.join(out, 'llm-index.js'));
    for (const [file, name] of [
      ['index.js', 'llm-types-index.js'], ['index.js.map', 'llm-types-index.js.map'],
      ['index.d.ts', 'llm-index.d.ts'], ['index.d.ts.map', 'llm-index.d.ts.map'],
      ['types.js', 'llm-types-types.js'], ['types.js.map', 'llm-types-types.js.map'],
      ['types.d.ts', 'types.d.ts'], ['types.d.ts.map', 'types.d.ts.map'],
    ]) fs.copyFileSync(path.join(llm, 'lib/types', file), path.join(out, name));
    for (const file of ['index.ts', 'types.ts']) {
      fs.copyFileSync(path.join(llm, 'src', file), path.join(out, 'llm-source-' + file));
    }
    const piai = path.join(source, 'packages/llm/llm-pi-ai');
    await bundle(piai);
    fs.copyFileSync(path.join(piai, 'lib/index.js'), path.join(out, 'piai-index.js'));
    for (const file of ['discovery.js.map', 'discovery.d.ts', 'discovery.d.ts.map']) {
      fs.copyFileSync(path.join(piai, 'lib/types', file), path.join(out, 'piai-' + file));
    }
    fs.copyFileSync(path.join(piai, 'src/discovery.ts'), path.join(out, 'piai-source-discovery.ts'));
    await browser(out);
  }
} finally {
  fs.rmSync(temporary, { recursive: true, force: true });
}
