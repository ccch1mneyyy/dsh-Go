// DSH sessions as peers (peers.js): other agents can ask them, and they get the same
// tools, registered in each session as it is created. A session that is a subagent's,
// or the companion's, is left out.
import { PEER_TOOLS } from './peer-tools.js';

const PREFIX = 'dsh/';
const keyOf = session => PREFIX + session.id;
const textOf = content => (Array.isArray(content) ? content : []).filter(part => part.type === 'text').map(part => part.text).join('');

/** `getPeers` may open the hub; `wanted()` says whether there is anybody else to talk to. */
export function mountDshPeer(ctx, { getPeers, wanted, skips = () => false }) {
  let peers;
  const agents = () => ctx.get('agents'), controller = () => ctx.get('sessionController');
  const liveAgent = key => agents()?.get(key.slice(PREFIX.length));
  const belongs = agent => agent.session.header.origin !== 'subagent' && !skips(agent);

  ctx.on('agent/created', ({ agent }) => {
    if (!belongs(agent) || !wanted()) return;
    agent.ctx.plugin({ name: 'dsh-go-peers', inject: ['tools'], apply(scope) {
      for (const { name, description, inputSchema } of PEER_TOOLS) scope.tools.register({
        name: name === 'peers' ? name : `peers_${name}`, host: 'independent', description, parameters: inputSchema,
        output: { schema: { type: 'string' }, render: (_args, value) => [{ type: 'text', text: value }] },
        isConcurrencySafe: () => false,
        execute: (args, exec) => (peers ??= getPeers()).call(keyOf(exec.agent.session), name, args, exec.signal),
      });
    } });
  });

  ctx.on('session/event', (session, event) => {
    const key = keyOf(session);
    if (!peers?.knows(key)) return;
    peers.alive(key);
    switch (event.type) {
      case 'turn/start': return peers.started(key);
      case 'user/message': return event.data.source?.kind === 'user' && event.data.source.rpcId ? peers.took(key, event.data.source.rpcId) : undefined;
      case 'assistant/message': return peers.said(key, textOf(event.data.message?.content));
      case 'tool/call': return peers.doing(key, event.data.name ?? '', event.data.arguments ?? '');
      case 'todo/write': return peers.planned(key, event.data.todos);
      case 'turn/end': {
        const { kind, error } = event.data.reason ?? {};
        return peers.ended(key, kind === 'completed' ? kind : kind === 'aborted' || kind === 'interrupted' ? 'stopped' : 'failed', error?.message ?? kind);
      }
    }
  });
  ctx.on('agent/status', ({ agent, status }) => { if (status === 'idle') peers?.rested(keyOf(agent.session)); });
  ctx.on('agent/disposed', ({ agent }) => peers?.gone(keyOf(agent.session)));

  const describe = agent => ({ key: keyOf(agent.session), agent: 'dsh', label: 'DSH', title: null, cwd: agent.session.header.cwd, busy: agent.status !== 'idle' });
  const driver = {
    owns: key => key.startsWith(PREFIX),
    agents: async () => (controller() ? [{ id: 'dsh', label: 'DSH, the DeepSeek agent of this host' }] : []),
    // A session that is not loaded is loaded by the prompt it gets.
    open: async (_agent, cwd, sessionId) => PREFIX + (sessionId ?? (await controller().create({ cwd })).sessionId),
    deliver: async (key, requestId, text) => {
      await controller().prompt({ requestId, sessionId: key.slice(PREFIX.length), mode: 'queue', content: [{ type: 'text', text }] }, AbortSignal.timeout(60_000));
      return { accepted: true };
    },
    stop: key => controller().cancel({ sessionId: key.slice(PREFIX.length) }),
    idle: key => (liveAgent(key)?.status ?? 'idle') === 'idle',
    describe: key => { const agent = liveAgent(key); return agent && describe(agent); },
    sessions: () => (agents()?.list() ?? []).filter(belongs).map(describe),
    read: key => liveAgent(key)?.session.snapshotEvents().flatMap(event => {
      if (event.type === 'user/message' && event.data.source?.kind === 'user') return [{ id: String(event.seq), who: 'asked', text: textOf(event.data.content) }];
      const text = event.type === 'assistant/message' ? textOf(event.data.message?.content) : '';
      return text ? [{ id: String(event.seq), who: 'said', text }] : [];
    }),
  };
  return { driver, use: value => { peers = value; } };
}
