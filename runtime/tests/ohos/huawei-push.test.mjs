import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { resolve } from 'node:path';
import test from 'node:test';
import vm from 'node:vm';

const ts = createRequire(resolve(process.env.OHOS_TYPESCRIPT_PREFIX, 'package.json'))('typescript');
const source = new URL('../../../app/ohos/entry/src/main/ets/plugins/HuaweiPushPlugin.ets', import.meta.url);
const { outputText } = ts.transpileModule(readFileSync(source, 'utf8'), { compilerOptions: {
  target: ts.ScriptTarget.ES2022, module: ts.ModuleKind.CommonJS,
} });

test('launch tap waits for Dart, warm tap delivers once, malformed tap is ignored', async () => {
  let channel, handler, rotation;
  const calls = [], bindings = { getBinaryMessenger: () => ({}) };
  class MethodChannel {
    constructor() { channel = this; }
    setMethodCallHandler(next) { handler = next; }
    invokeMethod(...args) { calls.push(args); }
  }
  const module = { exports: {} };
  vm.runInNewContext(outputText, { module, exports: module.exports, require(name) {
    if (name === '@ohos/flutter_ohos') return { MethodChannel };
    assert.equal(name, '@kit.PushKit');
    return { pushService: { getToken: async () => 'fixture', on(_, __, cb) { rotation = cb; }, off(_, cb) { assert.equal(cb, rotation); rotation = undefined; } } };
  } });
  const Plugin = module.exports.default;
  const want = { parameters: { dshGoHost:'a'.repeat(43), dshGoSession:'cold-session', dshGoKind:'session' } };
  Plugin.receive(want);
  const plugin = new Plugin();
  plugin.onAttachedToEngine(bindings);
  plugin.onAttachedToAbility({getAbility: () => ({})});
  const call = method => new Promise((success, reject) => handler.onMethodCall({method},{success,error: reject}));
  assert.equal((await call('listen')).get('sessionId'), 'cold-session');
  assert.equal(await call('listen'),null);
  Plugin.receive({parameters:{...want.parameters, dshGoKind:'approve'}});
  Plugin.receive({parameters:{...want.parameters, dshGoKind:'dsbot-room',dshGoSession:'room'}});
  assert.deepEqual(calls.map(([name,args]) => [name,Object.fromEntries(args)]), [['tap',{binding:want.parameters.dshGoHost,kind:'dsbot-room',sessionId:'room'}]]);
  rotation('sensitive-token');
  assert.deepEqual(calls.at(-1),['tokenChanged',null]);
  assert.equal(await call('getToken'),'fixture');
  plugin.onDetachedFromEngine(bindings);
  assert.equal(rotation,undefined);
  assert.equal(handler,null);
  assert.ok(channel);
});
