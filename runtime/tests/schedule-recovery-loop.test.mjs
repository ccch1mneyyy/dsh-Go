// Regression test: ScheduleRuntime.recoverOutstandingExecution() must not re-wake
// an already-attempted reminder that agent-loop returned to an idle inbox after a turn error.
// DSH_PREFIX=/path/to/patched-dsh node --test runtime/tests/schedule-recovery-loop.test.mjs
import assert from 'node:assert/strict';
import { mkdtemp, readFile, rm, symlink, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import test from 'node:test';
import { setTimeout as delay } from 'node:timers/promises';
import { pathToFileURL } from 'node:url';

assert.ok(process.env.DSH_PREFIX, 'DSH_PREFIX must name an isolated 0.3 runtime');
const prefix = resolve(process.env.DSH_PREFIX);
const load = name => import(pathToFileURL(join(prefix, 'node_modules/@deepseek-ai', name, 'lib/index.js')));
const { Context } = await load('cordis');
const { LlmAdapter, createUserMessage } = await load('dsh-llm');

const selection = { provider: 'schedule-loop-fixture', model: 'removed-model' };

class ToggleModelAdapter extends LlmAdapter {
  constructor() {
    super();
    this.broken = true;
  }
  async resolveModel(provider, id) {
    if (this.broken) {
      const error = new Error(`provider "${provider}" has no configured model "${id}"`);
      error.code = 'UNKNOWN_MODEL';
      throw error;
    }
    return { provider, id, name: id };
  }
  async *stream() {
    yield { type: 'block-start', index: 0, blockType: 'text' };
    yield { type: 'text-delta', index: 0, text: 'recovered ok' };
    yield { type: 'block-end', index: 0, block: { type: 'text', text: 'recovered ok' } };
    yield { type: 'finish', reason: { kind: 'stop' } };
  }
}

async function createHarness(t) {
  const root = await mkdtemp(join(tmpdir(), 'schedule-recovery-loop-'));
  const ctx = new Context();
  let owner;
  const warnings = [];
  ctx.logger.warn = (...args) => { warnings.push(args.map(String).join(' ')); };
  t.after(async () => {
    try { await owner?.dispose(); await ctx.fiber.dispose(); }
    finally { await rm(root, { recursive: true, force: true }); }
  });
  async function mount(name, config) {
    const mod = await load(name);
    const fork = ctx.plugin(mod.default ?? mod, config);
    await fork.await();
    return fork;
  }
  for (const name of [
    'dsh-session-data-persisted', 'dsh-session-store', 'dsh-session-projection',
    'dsh-system-prompt', 'dsh-tools', 'dsh-tool-registry-native', 'dsh-llm', 'dsh-agent', 'dsh-commands',
  ]) await mount(name);
  await mount('dsh-session-persistence-jsonl', { root: join(root, 'sessions'), compression: 'none', listConcurrency: 1 });
  await mount('dsh-attachment-local', { dshHome: root });
  ctx.provide('connection', { fetch: { register: () => () => {} } });
  await mount('dsh-client-file-upload');
  await mount('dsh-agent-default-model', selection);
  await mount('dsh-session-query', { preparedSessionCacheSize: 2 });
  await mount('dsh-storage');
  await mount('dsh-storage-json', { root: join(root, 'storage') });
  await mount('dsh-storage-domain', { backend: 'json' });
  await mount('dsh-workspace', { indexConcurrency: 1 });
  await mount('dsh-agent-loop', {});
  await mount('dsh-user-questions');
  const adapter = new ToggleModelAdapter();
  ctx.llm.registerAdapter([selection.provider], adapter);

  await symlink(join(prefix, 'node_modules'), join(root, 'node_modules'), 'dir');
  const controllerFile = join(root, 'actual-api-session-controller.mjs');
  await writeFile(
    controllerFile,
    await readFile(join(prefix, 'node_modules/@deepseek-ai/dsh-api-session-controller/lib/index.js'), 'utf8')
      + '\nexport { ApiSessionAgentController, SessionCommandController };\n',
  );
  const { ApiSessionAgentController, SessionCommandController } = await import(pathToFileURL(controllerFile));
  const provider = ctx.plugin({
    name: 'schedule-loop-controller-fixture',
    inject: ['agentDefaultModel', 'agents', 'attachments', 'fileUploads', 'llm', 'sessions', 'sessionProjections', 'sessionQuery', 'workspaceRegistry'],
    async apply(child) {
      const agents = new ApiSessionAgentController(child);
      const commands = new SessionCommandController(child, agents, root);
      await commands.initialize();
      child.provide('sessionController', {
        resolveAgent: id => agents.resolveAgent(id),
        create: request => commands.create(request),
      });
    },
  });
  await provider.await();
  await mount('dsh-schedule', { deliveryHistoryDays: 7, deliveryHistoryRecords: 20, newSessionIntervalSeconds: 60 });

  const sessionId = 'schedule-loop-session';
  owner = await ctx.agents.create({ sessionId, meta: { cwd: root }, agentOptions: selection });
  const agent = owner.agent;
  return {
    root, ctx, agent, adapter, sessionId, warnings,
    counts: () => {
      const events = agent.session.snapshotEvents();
      let turnStarts = 0, turnErrors = 0, turnCompletions = 0;
      for (const event of events) {
        if (event.type === 'turn/start') turnStarts++;
        if (event.type === 'turn/end') {
          if (event.data.reason.kind === 'error') turnErrors++;
          if (event.data.reason.kind === 'completed') turnCompletions++;
        }
      }
      return { turnStarts, turnErrors, turnCompletions, totalEvents: events.length };
    },
  };
}

test('recoverOutstandingExecution stops after one failed recovery attempt instead of looping on UNKNOWN_MODEL', { timeout: 15000 }, async (t) => {
  const h = await createHarness(t);
  const message = createUserMessage({
    content: [{ type: 'text', text: '[SCHEDULE REMINDER BATCH]\nSynthetic overdue reminder' }],
    source: { kind: 'schedule' },
  });
  // Place an unconsumed reminder in next-turn inbox as if left over before a Host restart.
  h.agent.inbox.splice('next-turn', 0, 0, [message]);
  await h.ctx.sessions.flush(h.agent.session);

  const taskId = 'schedule-loop-overdue-task';
  const pastScheduledAt = '2026-12-18T02:00:00.000Z';
  const prevDeliveredAt = '2026-12-17T02:00:00.000Z';
  const domain = await h.ctx.schedule.getDomain();
  await domain.table('tasks').put(taskId, {
    record: {
      id: taskId,
      kind: 'rrule',
      title: 'Overdue recurring task',
      prompt: 'Synthetic prompt',
      rrule: 'DTSTART;TZID=Asia/Shanghai:20261210T100000\nRRULE:FREQ=DAILY',
      scheduledAt: pastScheduledAt,
    },
    involvedSessionIds: [h.sessionId],
    status: 'active',
    createdAt: '2026-12-09T00:00:00.000Z',
    updatedAt: prevDeliveredAt,
    target: { kind: 'session', sessionId: h.sessionId },
    lastDelivery: {
      scheduledAt: '2026-12-17T02:00:00.000Z',
      deliveredAt: prevDeliveredAt,
      messageId: message.id,
      targetSessionId: h.sessionId,
    },
    deliveryHistory: {
      records: [{
        scheduledAt: '2026-12-17T02:00:00.000Z',
        deliveredAt: prevDeliveredAt,
        messageId: message.id,
        targetSessionId: h.sessionId,
        prompt: 'Synthetic prompt',
      }],
      earlierRecordsUnavailable: false,
      earlierRecordsPruned: false,
    },
  });

  // Trigger startup/recovery drive while model is broken (UNKNOWN_MODEL).
  h.ctx.schedule.runtime.requestDrive();
  await delay(600);
  await h.agent.whenIdle();

  const afterFailure = h.counts();
  assert.equal(afterFailure.turnStarts, 1, `expected exactly 1 recovery attempt, got ${JSON.stringify(afterFailure)}`);
  assert.equal(afterFailure.turnErrors, 1, `expected 1 turn error, got ${JSON.stringify(afterFailure)}`);
  assert.equal(h.agent.inbox.nextTurn.length, 1, 'unconsumed reminder remains in inbox without duplicating');
  assert.ok(
    h.warnings.some(line => line.includes('remained unconsumed in idle Session')),
    `expected unconsumed-reminder warning, got: ${JSON.stringify(h.warnings)}`,
  );

  // Fixing the model and explicitly calling schedule.run should wake the stuck reminder
  // (completion #1), then allow the overdue occurrence to deliver and advance scheduledAt (completion #2).
  h.adapter.broken = false;
  await h.ctx.schedule.run({ id: taskId });
  await delay(300);
  await h.agent.whenIdle();

  const afterManualRetry = h.counts();
  assert.equal(afterManualRetry.turnCompletions, 2, `expected stuck reminder + overdue occurrence to complete, got ${JSON.stringify(afterManualRetry)}`);
  assert.equal(h.agent.inbox.nextTurn.length, 0, 'inbox should be empty after recovery and overdue delivery');
  const updatedTask = domain.table('tasks').get(taskId);
  assert.ok(Date.parse(updatedTask.record.scheduledAt) > Date.now(), `expected scheduledAt to advance into the future, got ${updatedTask.record.scheduledAt}`);
});
