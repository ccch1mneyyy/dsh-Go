import test from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { once } from 'node:events';
import { randomBytes, generateKeyPairSync, verify, constants } from 'node:crypto';
import { mkdtempSync, readFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { observe, subscriptionRoute } from '../../tooling/ohos/push-host/index.js';
import { openSubscriptions } from '../../tooling/ohos/push-host/subscriptions.js';
import { createHuaweiSender } from '../../tooling/ohos/push-host/huawei.js';

const row = {binding: randomBytes(32).toString('base64url'), token: 'fake-test-device', kinds: ['done']};
test('registration is owner-only, atomic, encrypted, rotatable and removable after restart', async t => {
  const path = join(mkdtempSync(join(tmpdir(), 'dsh-push-test-')), 'subscriptions.enc');
  const key = randomBytes(32);
  let store = openSubscriptions(path, key);
  const connection = {admit: req => req.headers.cookie ? {peer: {principal: {kind: req.headers.cookie}}} : {rejection:401}};
  const server = createServer((req,res) => subscriptionRoute(connection, store, req.url === '/register')(req,res));
  server.listen(0, '127.0.0.1'); await once(server, 'listening');
  t.after(() => new Promise(resolve => server.close(resolve)));
  const post = (path, body, cookie = 'owner') => fetch(`http://127.0.0.1:${server.address().port}/${path}`, {method:'POST',headers:{cookie,'content-type':'application/json'},body:JSON.stringify(body)});
  assert.equal((await post('register', row, '')).status, 401);
  assert.equal((await post('register', row, 'guest')).status, 403);
  assert.equal((await post('register', {...row,kinds:['other']})).status, 400);
  assert.equal((await post('register', {...row,token:'x'.repeat(9000)})).status, 413);
  assert.deepEqual(store.list(), []);
  assert.deepEqual(await (await post('register', row)).json(), {ok:true});
  const bytes = readFileSync(path);
  assert.equal(bytes.includes(row.token), false); assert.equal(bytes.includes(row.binding), false);
  assert.throws(() => openSubscriptions(path,randomBytes(32)), /PUSH_STORAGE_UNAVAILABLE/);
  store = openSubscriptions(path,key);
  assert.deepEqual(store.list(),[row]);
  const rotated = {...row,token:'fake-replacement',kinds:['failed']};
  assert.equal((await post('register', rotated)).status,200);
  assert.deepEqual(store.list(),[rotated]);
  for (let i=0;i<2;i++) assert.equal((await post('unregister',{binding:row.binding})).status,200);
  assert.deepEqual(openSubscriptions(path,key).list(),[]);
});

test('Huawei v3 uses verified PS256, a system alert and a typed private destination', async () => {
  const {publicKey,privateKey} = generateKeyPairSync('rsa',{modulusLength:2048});
  const account = {project_id:'10001',key_id:'demo',sub_account:'test',private_key:privateKey.export({type:'pkcs8',format:'pem'})};
  let expectedEvent;
  const sender = createHuaweiSender(account, async (url, req) => {
    assert.equal(url,'https://push-api.cloud.huawei.com/v3/10001/messages:send');
    assert.equal(req.redirect,'error'); assert.equal(req.headers['push-type'],'0');
    const [h,p,s] = req.headers.authorization.slice(7).split('.');
    assert.deepEqual(JSON.parse(Buffer.from(h,'base64url')),{alg:'PS256',typ:'JWT',kid:'demo'});
    assert.ok(req.headers.authorization.startsWith('Bearer '));
    const claims = JSON.parse(Buffer.from(p,'base64url'));
    assert.equal(claims.iss,'test');
    assert.equal(claims.aud,'https://oauth-login.cloud.huawei.com/oauth2/v3/token');
    assert.equal(claims.exp-claims.iat,3600);
    assert.ok(verify('sha256',Buffer.from(`${h}.${p}`),{key:publicKey,padding:constants.RSA_PKCS1_PSS_PADDING,saltLength:32},Buffer.from(s,'base64url')));
    const body = JSON.parse(req.body); assert.deepEqual(body.target.token,[row.token]);
    assert.equal(body.payload.notification.foregroundShow, expectedEvent !== 'dsbot-room');
    assert.equal(body.payload.notification.title, '项目一');
    assert.ok(body.payload.notification.body.endsWith(' · 测试结果'));
    assert.deepEqual(body.payload.notification.clickAction,{actionType:0,data:{dshGoHost:row.binding,dshGoKind:'dsbot-room',dshGoSession:'room-1'}});
    assert.ok(!req.body.includes('secret transcript'));
    return Response.json({code:'80300007',msg:row.token});
  });
  for (const kind of ['dsbot-room', 'done', 'approval', 'question']) {
    expectedEvent = kind;
    await assert.rejects(sender(row,{kind,target:'dsbot-room',id:'room-1',workspace:'项目一',summary:'测试结果',text:'secret transcript'},new AbortController().signal),{message:'PUSH_REJECTED_200_80300007'});
  }
});

test('Host observes session and DS Bot events independently of a phone connection, retaining decision ownership', async () => {
  const hooks = new Map(), sent = [], dispose = [];
  const notices = [
    {event:'hello', data:{boot:'boot-A'}},
    ...['message','group','approval','question','done'].map((kind,i) => ({event:'notice',data:{kind,seq:i+1,botId:'bot',...(i>0?{roomId:'room'}:{})}})),
    {event:'notice',data:{kind:'message',seq:1,botId:'bot'}},
  ];
  const ctx = {logger:{warn(){}},effect: cb => dispose.push(cb()),on:(name,fn)=>hooks.set(name,fn),inject:(deps,cb)=>cb({...ctx,dsBot:{
    async *feed(){yield* notices}, async call(){return {ok:true,value:{bots:[{id:'bot',parts:['part']}],rooms:[]}}},
  }})};
  const kinds = ['done','failed','approval','question','dsbot-bot','dsbot-room'];
  observe(ctx,{store:{list:()=>[{...row,kinds},{...row,kinds:[]}]},sender:async(_,event)=>{sent.push(event)}});
  await new Promise(resolve=>setImmediate(resolve));
  assert.deepEqual(sent.map(e=>[e.kind,e.target,e.id]),[['dsbot-bot','dsbot-bot','bot'],['dsbot-room','dsbot-room','room'],['approval','dsbot-room','room'],['question','dsbot-room','room'],['done','dsbot-room','room']]);
  sent.length=0;
  const session={id:'one',seq:9};
  for(const [seq,reason] of [[1,'completed'],[1,'completed'],[2,'error'],[3,'aborted']]) hooks.get('session/event')(session,{type:'turn/end',seq,data:{reason:{kind:reason}}});
  hooks.get('session/event')({id:'part'},{type:'turn/end',seq:99,data:{reason:{kind:'completed'}}});
  for(const event of ['user-questions/request','approval/request']) assert.equal(hooks.get(event)({agent:{session}},()=>123),123);
  assert.deepEqual(sent.map(e=>e.kind),['done','failed','question','approval']);
  dispose.forEach(fn=>fn());
});

test('session previews use the project and only final text from this turn; requests exclude secrets and command arguments', async () => {
  const sent = [], hooks = new Map();
  const session = {id:'main', header:{cwd:'/Users/alice/src/repository'}};
  const registry = {list:()=>[{title:'Release project', path:session.header.cwd, sessionIds:['main']}]};
  const ctx = {get:k=>k === 'workspaceRegistry' ? registry : undefined, logger:{warn(){}}, effect:cb=>cb(), inject(){}, on:(name,fn)=>hooks.set(name,fn)};
  observe(ctx, {store:{list:()=>[{...row,kinds:['done','approval','question']}]},sender:async (_,e)=>{sent.push(e)}});
  const emit = (type, data, seq) => hooks.get('session/event')(session,{type,data,seq});
  emit('assistant/message',{turn:1,message:{content:[{type:'reasoning',text:'hidden thoughts'},{type:'text',text:'Built the signed package.'}]}},1);
  emit('turn/end',{turn:1,reason:{kind:'completed'}},2);
  assert.deepEqual(sent[0], {kind:'done',target:'session',id:'main',workspace:'Release project',summary:'Built the signed package.'});
  emit('turn/end',{turn:2,reason:{kind:'completed'}},3);
  assert.equal(sent[1].summary,'');
  emit('assistant/message',{turn:3,message:{content:[{type:'text',text:'password: exampleSecret'}]}},4);
  emit('turn/end',{turn:3,reason:{kind:'completed'}},5);
  assert.equal(sent[2].summary,'');
  emit('assistant/message',{turn:4,message:{content:[{type:'text',text:'intermediate plan'}]}},6);
  emit('tool/call',{name:'bash'},7);
  emit('tool/result',{content:[{type:'text',text:'tool output'}]},8);
  emit('turn/end',{turn:4,reason:{kind:'completed'}},9);
  assert.equal(sent[3].summary,'');
  hooks.get('approval/request')({agent:{session},callId:'a',toolName:'bash',reason:'Validate the release',arguments:{command:'do-not-expose'}},()=>1);
  assert.equal(sent[4].summary,'运行终端命令 · Validate the release');
  registry.list = ()=>[];
  hooks.get('user-questions/request')({agent:{session},callId:'q',questions:[{question:'Which release channel?',detail:'do-not-expose',options:[]}]},()=>1);
  assert.equal(sent[5].workspace,'repository'); assert.equal(sent[5].summary,'Which release channel?');
});
