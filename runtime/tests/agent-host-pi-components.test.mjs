// Exercise the shipped discovery module as well as the fake npm installer
// tests. No real Pi, agent process, credential or network is used.
import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { promisify } from 'node:util';
import { test } from 'node:test';
import { locatePiComponents, piCommandsFound, piDetection, piInstallPlan } from '../agent-host/lib/agents/pi-components.js';

const run = promisify(execFile);
const hostUrl = new URL('../agent-host/lib/agents/hub.js', import.meta.url).href;
const bridgeUrl = new URL('../bridge/dsh-go-bridge/lib/agents/hub.js', import.meta.url).href;
const hostLoginUrl = new URL('login.js', hostUrl).href;
const bridgeLoginUrl = new URL('login.js', bridgeUrl).href;

for (const [label, hubUrl] of [['host', hostUrl], ['bridge', bridgeUrl]]) test(`${label}: vendored Pi discovery requires the CLI and ACP adapter; respects overrides and PATH`, async () => {
  const root = mkdtempSync(join(tmpdir(), 'pi components '));
  try {
    const bin = join(root, 'npm bin'), home = join(root, 'home');
    mkdirSync(bin, { recursive: true });
    mkdirSync(home, { recursive: true });
    const script = `
      const {AgentHub}=await import(${JSON.stringify(hubUrl)});
      const {writeFileSync,rmSync,mkdirSync,existsSync}=await import('node:fs');
      const {join}=await import('node:path');
      const assert=(await import('node:assert/strict')).default;
      const root=${JSON.stringify(root)}, bin=${JSON.stringify(bin)}, home=${JSON.stringify(home)};
      const marker=join(root,'unexpected-spawn');
      const executable=(dir, name)=>join(dir, process.platform==='win32'?name+'.cmd':name);
      // Scanning either phase may inspect files but must not start any agent.
      const create=(dir, name)=>{
        const file=executable(dir,name);
        const body=process.platform==='win32'?'@echo unexpected > "'+marker+'"\\r\\n':'#!/bin/sh\\nprintf unexpected > '+JSON.stringify(marker)+'\\n';
        writeFileSync(file,body,{mode:0o755});
        return file;
      };
      const fresh=()=>new AgentHub({dataRoot:join(root,'data')});
      let hub=fresh();
      const row=async mode=>(await hub.list({mode,refresh:true,only:['acp:pi']})).find(row=>row.id==='acp:pi');
      const target=async()=> (await hub.channels()).targets.find(target=>target.backend==='acp:pi');
      try {
        const before=await row('fast');
        assert.equal(before.status,'not-installed');
        assert.equal((await row('full')).installed,false);
        const cli=create(bin,'pi');
        // A fresh hub has no previous backend detection: the model-channel
        // target's independent disk fallback must not call this ready.
        await hub.dispose(); hub=fresh();
        assert.equal((await target()).installed,false);
        for (const mode of ['fast','full']) {
          const state=await row(mode);
          assert.equal(state.status,'needs-component'); assert.equal(state.cliFound,true);
          assert.equal(state.installed,false); assert.match(state.hint,/pi-acp/);
        }
        const adapter=create(bin,'pi-acp');
        assert.equal((await row('fast')).status,'checking');
        assert.equal((await row('full')).installed,true);
        assert.equal((await target()).installed,true);
        rmSync(cli);
        const adapterOnly=await row('full');
        assert.equal(adapterOnly.status,'needs-component'); assert.equal(adapterOnly.installed,false);
        assert.match(adapterOnly.hint,/Pi CLI/);
        const customCliDir=join(root,'configured base'); mkdirSync(customCliDir);
        const customCli=create(customCliDir,'other-pi');
        process.env.PI_ACP_PI_COMMAND=customCli;
        assert.equal((await row('full')).installed,true,'explicit base command is actually selected');
        create(bin,'pi');
        process.env.PI_ACP_PI_COMMAND=join(root,'absent-base');
        const invalidBase=await row('full');
        assert.equal(invalidBase.status,'broken'); assert.equal(invalidBase.installed,false);
        assert.match(invalidBase.hint,/PI_ACP_PI_COMMAND/);
        process.env.PI_ACP_PI_COMMAND='';
        assert.equal((await row('full')).status,'broken','empty configured command is not a default');
        delete process.env.PI_ACP_PI_COMMAND;
        assert.equal((await row('full')).installed,true);
        rmSync(adapter);
        const alternateDir=join(root,'adapter override'); mkdirSync(alternateDir);
        const override=create(alternateDir,'pi-acp');
        const configured=await hub.setBackendPath('acp:pi',override);
        assert.equal(configured.item.installed,true);
        assert.equal(configured.item.executablePath,override);
        const broken=await hub.setBackendPath('acp:pi',join(root,'absent-adapter'));
        assert.equal(broken.item.status,'broken'); assert.equal(broken.item.installed,false);
        const reset=await hub.setBackendPath('acp:pi',null);
        assert.equal(reset.item.status,'needs-component');
        if(process.platform!=='win32') {
          rmSync(cli);
          const outside=join(home,'.local','bin'); mkdirSync(outside,{recursive:true}); create(outside,'pi');
          create(bin,'pi-acp');
          const offPath=await row('full');
          assert.equal(offPath.installed,false); assert.equal(offPath.status,'broken');
          assert.match(offPath.hint,/outside PATH/);
        }
        assert.equal(existsSync(marker),false);
      } finally {await hub.dispose();}
    `;
    await run(process.execPath, ['--input-type=module','-e',script], {
      timeout: 30_000,
      env: {
        ...Object.fromEntries(Object.entries(process.env).filter(([key])=>!['PATH','HOME','USERPROFILE','APPDATA','LOCALAPPDATA','PI_ACP_PI_COMMAND'].includes(key.toUpperCase()))),
        PATH:bin, HOME:home, USERPROFILE:home, APPDATA:join(home,'AppData','Roaming'), LOCALAPPDATA:join(home,'AppData','Local'),
        DSH_GO_NO_HOST_ENV_PROBE:'1', DSH_HOME:join(home,'dsh'), PI_CODING_AGENT_DIR:join(home,'pi'),
      },
    });
  } finally { rmSync(root, {recursive:true,force:true}); }
});

test('Windows discovery follows the pinned adapter command, not unrelated pi launchers', () => {
  const cli = { executablePath: 'C:\\Users\\Alice\\AppData\\Roaming\\npm\\pi.cmd', offPath:false, packageVersion:'1.10.0' };
  const exe = { executablePath: 'C:\\Users\\Alice\\AppData\\Roaming\\npm\\pi.exe', offPath:false, packageVersion:'0.9.0' };
  const ps = { executablePath: 'C:\\Users\\Alice\\AppData\\Roaming\\npm\\pi.ps1', offPath:false };
  const adapter = { executablePath:'C:\\Users\\Alice\\AppData\\Roaming\\npm\\pi-acp.cmd', offPath:false };
  const env = { Path:'C:\\Users\\Alice\\AppData\\Roaming\\npm', Pathext:'.EXE' };
  const module = { discoverExecutables(command, options) {
    assert.equal(options.env, env); assert.equal(options.platform,'win32');
    return command==='pi.cmd' ? [cli] : command==='pi' ? [exe,ps,cli] : [];
  }};
  const onlyCli=locatePiComponents(module,{env,platform:'win32'});
  assert.equal(onlyCli.cli,cli, 'the fixed adapter uses pi.cmd explicitly, regardless of where pi order');
  assert.equal(piDetection(onlyCli).status,'needs-component');
  assert.equal(piDetection(onlyCli).version,'1.10.0');
  assert.deepEqual(piInstallPlan(onlyCli).packages,[{name:'pi-acp',version:'0.0.36'}]);
  const noCmd=locatePiComponents({discoverExecutables:command=>command==='pi'?[exe,ps]:command==='pi-acp'?[adapter]:[]}, {env,platform:'win32'});
  assert.equal(noCmd.cli,undefined);
  assert.equal(noCmd.foundCli,exe);
  assert.equal(piCommandsFound(noCmd),false);
  assert.equal(piDetection(noCmd,{installed:true,status:'ready'}).status,'broken');
  assert.match(piInstallPlan(noCmd).blocked,/pi.cmd/);
  const configured=locatePiComponents({discoverExecutables:command=>command===exe.executablePath?[exe]:command==='pi-acp'?[adapter]:[]}, {env:{...env,pi_acp_pi_command:exe.executablePath},platform:'win32'});
  assert.equal(configured.cli,exe);
  assert.equal(piCommandsFound(configured),true);
  const collision=locatePiComponents({discoverExecutables:()=>[cli]}, {env,platform:'win32',executableOverride:cli.executablePath});
  assert.equal(piCommandsFound(collision),false,'the same launcher cannot satisfy both roles');
  assert.match(piInstallPlan(collision).blocked,/ACP adapter/);
  const both={cli,adapter};
  assert.equal(piDetection(both).status,'checking');
  assert.equal(piDetection(both,{installed:false,status:'broken',hint:'probe failed'}).installed,false);
  assert.equal(piDetection(both,{installed:true,status:'ready'}).installed,true);
});

for (const [label, loginUrl] of [['host',hostLoginUrl],['bridge',bridgeLoginUrl]]) test(`${label}: a custom ACP override is never a Pi login CLI`,async()=>{
  const {AgentLogin}=await import(loginUrl);
  const root=mkdtempSync(join(tmpdir(),'pi-login-role-'));
  try {
    const bin=join(root,'bin'); mkdirSync(bin);
    const suffix=process.platform==='win32'?'.cmd':'';
    const adapter=join(bin,'custom-pi-adapter'+suffix);
    const windows=process.platform==='win32';
    const setup=(file, packageName)=>{
      if (windows) {
        const pkg=join(bin,'node_modules',packageName,'dist','bundle'); mkdirSync(pkg,{recursive:true});
        const entry=join(pkg,'cli.js'); writeFileSync(entry,'');
        writeFileSync(file,'@node "'+entry+'" %*\r\n');
      } else writeFileSync(file,'#!/bin/sh\nexit 0\n',{mode:0o755});
    };
    setup(adapter,'pi-acp');
    const actualEnv={PATH:bin,HOME:root,USERPROFILE:root};
    const login=new AgentLogin({resolveOverride:()=>adapter,resolveEnv:()=>actualEnv});
    assert.equal(login.installed('acp:pi'),false,'adapter alone cannot sign in');
    const cli=join(bin,'pi'+suffix); setup(cli,'@earendil-works/pi-coding-agent');
    assert.equal(login.installed('acp:pi'),true,'a distinct sibling pi remains supported');
    const collision=new AgentLogin({resolveOverride:()=>cli,resolveEnv:()=>actualEnv});
    assert.equal(collision.installed('acp:pi'),false,'the exact adapter override is not the login command');
    const alternate=join(bin,'configured-cli'+suffix); setup(alternate,'@earendil-works/pi-coding-agent');
    const overrideLogin=new AgentLogin({resolveOverride:()=>adapter,resolveEnv:()=>({...actualEnv,PI_ACP_PI_COMMAND:alternate})});
    assert.equal(overrideLogin.installed('acp:pi'),true,'login respects the explicit Pi command');
    const invalidLogin=new AgentLogin({resolveOverride:()=>adapter,resolveEnv:()=>({...actualEnv,PI_ACP_PI_COMMAND:join(root,'missing')})});
    assert.equal(invalidLogin.installed('acp:pi'),false,'broken explicit command cannot be masked by ordinary pi');
  }finally{rmSync(root,{recursive:true,force:true});}
});

// Exact review counterexamples, all synthetic: no package install or real login.
for (const [label, hubUrl] of [['host', hostUrl], ['bridge', bridgeUrl]]) test(`${label}: a fresh Pi channel honors relative PATH entries`, async () => {
  const root = mkdtempSync(join(tmpdir(), 'pi-relative-path-'));
  try {
    const bin = join(root, 'bin'); mkdirSync(bin);
    for (const name of ['pi', 'pi-acp']) writeFileSync(join(bin, process.platform === 'win32' ? name + '.cmd' : name), '', { mode: 0o755 });
    const script = `
      const {AgentHub}=await import(${JSON.stringify(hubUrl)});
      const assert=(await import('node:assert/strict')).default;
      const hub=new AgentHub({dataRoot:${JSON.stringify(join(root,'data'))}});
      try {
        const pi=(await hub.channels()).targets.find(row=>row.backend==='acp:pi');
        assert.equal(pi.installed,true,'a relative PATH is relative to the host process cwd');
      } finally {await hub.dispose()}
    `;
    await run(process.execPath, ['--input-type=module','-e',script], {
      cwd:root, timeout:30_000,
      env:{...Object.fromEntries(Object.entries(process.env).filter(([k])=>!['PATH','HOME','USERPROFILE','APPDATA','LOCALAPPDATA','PI_ACP_PI_COMMAND'].includes(k.toUpperCase()))), PATH:'bin', HOME:root, USERPROFILE:root, APPDATA:join(root,'roaming'), LOCALAPPDATA:join(root,'local'), DSH_HOME:join(root,'dsh'), DSH_GO_NO_HOST_ENV_PROBE:'1'},
    });
  } finally {rmSync(root,{recursive:true,force:true});}
});

for (const [label, loginUrl] of [['host',hostLoginUrl],['bridge',bridgeLoginUrl]]) test(`${label}: extensionless Windows adapter override cannot be the selected Pi CLI`, async () => {
  const root=mkdtempSync(join(tmpdir(),'pi-win-override-'));
  try {
    const base=join(root,'agent-adapter'), adapter=base+'.cmd', adapterEntry=join(root,'adapter.js');
    const cli=join(root,'pi.cmd'), cliEntry=join(root,'pi.js');
    for (const [file,entry] of [[adapter,adapterEntry],[cli,cliEntry]]) {
      writeFileSync(entry,''); writeFileSync(file,'@node "'+entry+'" %*\r\n');
    }
    const script=`
      const {AgentLogin}=await import(${JSON.stringify(loginUrl)});
      const assert=(await import('node:assert/strict')).default;
      Object.defineProperty(process,'platform',{value:'win32'});
      const adapter=${JSON.stringify(adapter)}, base=${JSON.stringify(base)}, adapterEntry=${JSON.stringify(adapterEntry)};
      const cli=${JSON.stringify(cli)}, cliEntry=${JSON.stringify(cliEntry)};
      let selected=adapter;
      const login=new AgentLogin({resolveOverride:()=>base,resolveEnv:()=>({PATH:${JSON.stringify(root)},PI_ACP_PI_COMMAND:selected}),discoverExecutables:()=>((command,options)=>{
        const f=options.executableOverride?adapter:command;
        return f===adapter?[{executablePath:adapter,shimTarget:adapterEntry,offPath:false}]:f===cli?[{executablePath:cli,shimTarget:cliEntry,offPath:false}]:[];
      })});
      try {assert.equal(login.installed('acp:pi'),false,'alias of explicit adapter is not the base CLI');selected=cli;assert.equal(login.installed('acp:pi'),true,'separate CLI remains available');} finally {await login.dispose()}
    `;
    await run(process.execPath,['--input-type=module','-e',script],{timeout:10_000});
  }finally{rmSync(root,{recursive:true,force:true});}
});

test('Windows disk detection rejects a base CLI matching any explicit extensionless adapter launcher',()=>{
  const base='C:\\fixture\\adapter', exe=base+'.exe', cmd=base+'.cmd';
  const result=locatePiComponents({discoverExecutables:(command,opts)=> opts.executableOverride?[{executablePath:exe,offPath:false}]:command===cmd?[{executablePath:cmd,offPath:false}]:[]}, {env:{PI_ACP_PI_COMMAND:cmd},platform:'win32',cwd:'C:\\fixture',executableOverride:base});
  assert.equal(piCommandsFound(result),false);
  assert.equal(result.adapterConflict,true);
});

for (const [label, loginUrl] of [['host',hostLoginUrl],['bridge',bridgeLoginUrl]]) test(`${label}: configured executable wrapper can reach a non-executable Pi JavaScript SDK entry`, {skip:process.platform==='win32'}, async () => {
  const {AgentLogin}=await import(loginUrl);
  const root=mkdtempSync(join(tmpdir(),'pi-sdk-wrapper-'));
  try {
    const bin=join(root,'bin'), pkg=join(root,'package');mkdirSync(bin);mkdirSync(join(pkg,'dist'),{recursive:true});
    const entry=join(pkg,'dist','cli.js'), wrapper=join(bin,'configured-pi');
    writeFileSync(join(pkg,'package.json'),JSON.stringify({name:'@earendil-works/pi-coding-agent',type:'module',main:'./dist/index.js'}));
    writeFileSync(entry,'',{mode:0o644});
    writeFileSync(join(pkg,'dist','index.js'),`export const ModelRuntime={async create(){return {getProviders:()=>[{id:'fixture',name:'Fixture',auth:{apiKey:{name:'Fixture',login(){}}}}],getProviderAuthStatus:()=>({configured:false})}}};`);
    writeFileSync(wrapper,'#!/bin/sh\nexec '+JSON.stringify(process.execPath)+' '+JSON.stringify(entry)+' "$@"\n',{mode:0o755});
    const login=new AgentLogin({resolveEnv:()=>({PATH:bin,PI_ACP_PI_COMMAND:wrapper}),discoverExecutables:()=>((command)=>command===wrapper?[{executablePath:wrapper,shimTarget:entry,offPath:false}]:[])});
    try {
      assert.equal(login.installed('acp:pi'),true);
      const status=await login.auth('acp:pi','status');
      assert.equal(status.auth,'missing'); assert.deepEqual(status.providers.map(p=>p.id),['fixture'],'actual SDK loads, not just wrapper existence');
    }finally{await login.dispose();}
  }finally{rmSync(root,{recursive:true,force:true});}
});
