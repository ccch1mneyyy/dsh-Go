import { readFileSync, statSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { createHuaweiSender } from './huawei.js';
import { openSubscriptions, validBinding, validSubscription } from './subscriptions.js';

import { assistantPreview, snippet, toolLabel, workspaceLabel } from './preview.js';

export const name = 'dsh-go-huawei-push';
export const inject = ['webServer', 'connection'];
const prefix = '/dsh-go/v1/push/';
function privateFile(path) {
  if (process.platform !== 'win32' && (statSync(path).mode & 0o077)) throw new Error('PUSH_SECRET_PERMISSIONS');
  return readFileSync(path);
}
function load() {
  const sender = createHuaweiSender(JSON.parse(privateFile(process.env.DSH_GO_PUSH_ACCOUNT)));
  const keyFile = process.env.DSH_GO_PUSH_STORAGE_KEY;
  return {sender, store: openSubscriptions(join(dirname(keyFile), 'huawei-subscriptions.enc'), privateFile(keyFile))};
}

function answer(res, status, body) {
  res.writeHead(status, {'content-type': 'application/json', 'cache-control': 'no-store'});
  res.end(JSON.stringify(body));
}
export function subscriptionRoute(connection, store, register) {
  return async (req, res) => {
    const admission = connection.admit?.(req);
    if (!admission?.peer) return answer(res, admission?.rejection ?? 503, {error: 'PUSH_REFUSED'});
    if (admission.peer.principal.kind !== 'owner') return answer(res, 403, {error: 'PUSH_REFUSED'});
    if (req.method !== 'POST') return answer(res, 405, {error: 'METHOD_NOT_ALLOWED'});
    if (!store) return answer(res, 503, {error: 'PUSH_UNAVAILABLE'});
    if (req.headers['content-type']?.split(';')[0].trim() !== 'application/json') return answer(res, 415, {error: 'JSON_REQUIRED'});
    let bytes = 0, row;
    try {
      const chunks = [];
      // Drain the request after the limit without retaining its body.
      for await (const chunk of req) {
        bytes += chunk.length;
        if (bytes <= 8192) chunks.push(chunk);
      }
      if (bytes > 8192) return answer(res, 413, {error: 'PUSH_REQUEST_TOO_LARGE'});
      row = JSON.parse(Buffer.concat(chunks).toString());
    } catch { return answer(res, 400, {error: 'PUSH_INVALID'}); }
    if (!validBinding(row?.binding) || (register && !validSubscription(row))) return answer(res, 400, {error: 'PUSH_INVALID'});
    if (admission.peer.signal?.aborted) return answer(res, 401, {error: 'PUSH_REFUSED'});
    try {
      store.update(row.binding, register ? {binding: row.binding, token: row.token, kinds: [...new Set(row.kinds)]} : null);
    } catch { return answer(res, 503, {error: 'PUSH_STORAGE_UNAVAILABLE'}); }
    answer(res, 200, {ok: true});
  };
}

export function apply(ctx) {
  let service;
  try { service = load(); } catch { ctx.logger.warn('Huawei push unavailable: check the service account, storage key, and encrypted subscription file.'); }
  for (const action of ['register', 'unregister']) {
    ctx.effect(() => ctx.webServer.register({kind: 'exact', path: prefix + action,
      handler: subscriptionRoute(ctx.connection, service?.store, action === 'register')}), `Huawei push ${action}`);
  }
  if (service) observe(ctx, service);
}

export function observe(ctx, {sender, store}) {
  const life = new AbortController();
  ctx.effect(() => () => life.abort(), 'Huawei push requests');
  let botSessions = new Set();
  const replies = new WeakMap();
  const seen = new Set();
  const publish = (kind, id, key, target = 'session', workspace = '', summary = '') => {
    if (life.signal.aborted || typeof id !== 'string' || !id || id.length > 200 || seen.has(key)) return;
    seen.add(key);
    if (seen.size > 2048) seen.delete(seen.values().next().value);
    for (const row of store.list()) {
      if (!row.kinds.includes(kind)) continue;
      sender(row, {kind, target, id, workspace, summary}, life.signal).then(receipt => {
        if (receipt) ctx.logger.info(`PUSH_ACCEPTED_80000000 ${receipt}`);
      }).catch(error => {
        if (life.signal.aborted) return;
        const status = /^PUSH_REJECTED_\d{3}_(\d{8}|UNKNOWN)$/.test(error?.message) ? error.message : 'PUSH_DELIVERY_FAILED';
        ctx.logger.warn(status);
      });
    }
  };
  ctx.on('session/event', (session, event) => {
    if (session.header?.origin === 'subagent' || botSessions.has(session.id)) return;
    if (event.type === 'assistant/message') {
      replies.set(session, {turn: event.data.turn, summary: assistantPreview(event.data)});
      return;
    }
    if (event.type === 'turn/start' || event.type === 'tool/call') replies.delete(session);
    if (event.type !== 'turn/end') return;
    const reply = replies.get(session);
    replies.delete(session);
    const reason = event.data?.reason?.kind;
    const kind = reason === 'completed' ? 'done' : ['error', 'blocked', 'interrupted', 'max-tokens'].includes(reason) ? 'failed' : null;
    if (kind) publish(kind, session.id, JSON.stringify(['end', session.id, event.seq]), 'session',
      workspaceLabel(ctx, session.id, session), kind === 'done' && reply?.turn === event.data.turn ? reply?.summary : '');
  }, {global: true});
  for (const [event, kind] of [['approval/request', 'approval'], ['user-questions/request', 'question']]) {
    ctx.on(event, (request, next) => {
      const session = request.agent?.session;
      if (session && !request.signal?.aborted && !botSessions.has(session.id)) {
        const id = request.wait?.callId ?? request.callId ?? session.seq;
        const actual = request.questions?.[0]?.intent?.kind === 'approval' ? 'approval' : kind;
        const question = request.questions?.[0];
        const summary = question ? snippet(question.question) : [toolLabel(request.toolName), snippet(request.reason, 84)].filter(Boolean).join(' · ');
        publish(actual, session.id, JSON.stringify([actual, session.id, id]), 'session', workspaceLabel(ctx, session.id, session), summary);
      }
      return next(); // Never claim, answer, or delay a decision on behalf of the phone.
    }, {global: true, prepend: true});
  }
  ctx.inject(['dsBot'], botCtx => {
    const stop = new AbortController();
    botCtx.effect(() => () => { stop.abort(); botSessions = new Set(); }, 'Huawei push Bot feed');
    // This is the Host-local DS Bot service. Its Remote feed excludes desktop-only events.
    void (async () => {
      let boot;
      for await (const {event, data} of botCtx.dsBot.feed(stop.signal)) {
        if (stop.signal.aborted) break;
        if (event === 'hello' || event === 'revision') {
          if (event === 'hello') boot = data.boot;
          const state = await botCtx.dsBot.call('state', {avatars: 'ref'}, stop.signal);
          if (stop.signal.aborted) break;
          if (!state.ok) throw new Error('BOT_STATE_UNAVAILABLE');
          const next = new Set();
          for (const entity of [...state.value.bots, ...state.value.rooms]) {
            for (const id of [entity.id, entity.sessionId, ...(entity.parts ?? [])]) if (typeof id === 'string') next.add(id);
          }
          botSessions = next;
        } else if (event === 'notice' && Number.isSafeInteger(data?.seq)) {
          const target = data.roomId ? 'dsbot-room' : 'dsbot-bot';
          const kind = {message: target, group: target, done: 'done', approval: 'approval', question: 'question', view: 'question'}[data.kind];
          if (kind) {
            const botName = snippet(data.name, 40);
            const summary = data.kind === 'approval' ? toolLabel(data.text) : data.kind === 'done' && !data.text ?
              (botName ? `${botName} 已完成工作` : '') : snippet(data.text);
            const id = data.roomId || data.botId;
            const workspace = workspaceLabel(ctx, data.sessionId || id) || snippet(data.title ?? data.name, 40);
            publish(kind, id, JSON.stringify(['bot', boot, data.seq]), target, workspace, summary);
          }
        }
      }
      if (!stop.signal.aborted) ctx.logger.warn('Huawei push Bot feed ended; restart the Host plugin to resubscribe.');
    })().catch(() => { if (!stop.signal.aborted) ctx.logger.warn('Huawei push Bot feed unavailable; check DS Bot and restart the Host plugin.'); });
  });
}
