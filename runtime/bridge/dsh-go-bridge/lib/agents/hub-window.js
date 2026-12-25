// Page positions belong to the retained feed, not backend seqs (which may
// repeat or be absent in imported history). Never split a main-thread turn.
const standing = new Set([
  'session.ready', 'session.title', 'session.cwd', 'session.status', 'model.changed', 'effort.changed',
  'mode.changed', 'context.capacity', 'context.usage', 'todo.write', 'goal.change', 'rate-limit', 'pending.changed',
]);

// Replaced, not prepended again, when the reader goes back another page.
function seedOf(entries, end) {
  const facts = new Map(), open = new Map();
  for (let i = 0; i < end; i++) {
    const [, e] = entries[i];
    // A subagent can outlive the turn and the tool call that launched it.
    if (e.type === 'subagent.start') {
      const key = `agent/${e.agentId}`;
      // Claude promotes a provisional call id to a task id on the same lane.
      const provisional = e.parentCallId == null ? key : `agent/${e.parentCallId}`;
      const lane = open.get(key) ?? open.get(provisional) ?? [];
      if (provisional !== key) open.delete(provisional);
      lane.push(i);
      open.set(key, lane);
    }
    if (e.type === 'subagent.progress') open.get(`agent/${e.agentId}`)?.push(i);
    if (e.type === 'subagent.end') open.delete(`agent/${e.agentId}`);
    if (e.parentCallId != null) continue;
    if (e.type === 'session.reset') {
      open.clear();
      for (const key of ['context.usage', 'todo.write', 'goal.change', 'pending.changed']) facts.delete(key);
    }
    if (standing.has(e.type)) facts.set(e.type, i);
    switch (e.type) {
      case 'permission.request': case 'question.request': open.set(`ask/${e.request.requestId}`, [i]); break;
      case 'permission.settled': case 'question.settled': open.delete(`ask/${e.requestId}`); break;
      case 'tool.call': open.set(`tool/${e.callId}`, [i]); break;
      case 'tool.output': open.get(`tool/${e.callId}`)?.push(i); break;
      case 'tool.result': open.delete(`tool/${e.callId}`); break;
      case 'task.start': open.set(`task/${e.taskId}`, [i]); break;
      case 'task.update': case 'task.output': open.get(`task/${e.taskId}`)?.push(i); break;
      case 'task.end': open.delete(`task/${e.taskId}`); break;
      case 'tasks.snapshot': {
        const live = new Set(e.taskIds);
        for (const key of open.keys()) if (key.startsWith('task/') && !live.has(key.slice(5))) open.delete(key);
        break;
      }
    }
  }
  return [...facts.values(), ...[...open.values()].flat()].sort((a, b) => a - b).map(i => entries[i][1]);
}

export function sessionPage(feed, before = feed.head + 1) {
  const entries = [], starts = [];
  let inTurn = false;
  for (const entry of feed.entries.values()) {
    const [pos, e] = entry;
    if (pos >= before) break;
    if (e.type.startsWith('host.')) continue;
    if (e.parentCallId == null) {
      if (e.type === 'turn.start') {
        starts.push(entries.length);
        inTurn = true;
      } else if (e.type === 'turn.end' || e.type === 'session.reset') {
        inTurn = false;
      } else if (!inTurn && (e.type === 'user.message' || e.type === 'assistant.message' || e.type === 'agent.message')) {
        starts.push(entries.length);
      }
    }
    entries.push(entry);
  }
  const start = starts.length > 30 ? starts.at(-30) : 0;
  return {
    ...(start ? { window: { epoch: feed.epoch, before: entries[start][0], seed: seedOf(entries, start) } } : {}),
    events: entries.slice(start).map(([, event]) => event),
  };
}
