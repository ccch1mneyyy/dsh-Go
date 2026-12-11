// Exercise the maintenance CLIs through HTTP against the Worker. GitHub
// identity and R2 storage use the existing synthetic Workshop fixtures.
import { execFile, type ChildProcess } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { afterEach, beforeEach, expect, it, vi } from 'vitest';
import worker from '../src/index';
import type { PublicPreview, SubmissionMeta } from '../src/workshop-common';
import { STATE_KEY, type State, type Submission } from '../src/workshop-state';
import { makeCtx, makeEnv } from './fakes';
import { PetBucket } from './pet-market-fakes';
import { companion, metaFor, pet, png } from './workshop-fixtures';

const API = '/api/workshop/v1';
const ADMIN = `${API}/admin`;
const CURRENT = {
  category: 'original',
  title: { zh: '当前公开标题', en: 'Current public title' },
  description: 'Current public description',
} satisfies Partial<SubmissionMeta>;
const HISTORY = {
  category: 'other',
  title: { zh: '历史记录标题', en: 'Historical title' },
  description: 'Historical description',
} satisfies Partial<SubmissionMeta>;

type Entry = Pick<
  SubmissionMeta,
  'kind' | 'id' | 'version' | 'sha256' | 'title' | 'category' | 'description'
> & { preview?: PublicPreview };
type HttpRecord = {
  method: string;
  path: string;
  body: string;
  status?: number;
};
type CliResult = {
  code: number | string | null;
  signal: string | null;
  killed: boolean;
  stdout: string;
  stderr: string;
  error: string | null;
};

beforeEach(() => {
  // HTTP and child-process timers must remain real.
  vi.useFakeTimers({ toFake: ['Date'] });
  vi.setSystemTime(new Date('2026-12-11T00:00:00.000Z'));
  vi.spyOn(globalThis, 'fetch').mockImplementation(async input => {
    const url = input instanceof Request ? input.url : String(input);
    if (url !== 'https://api.github.com/user') {
      throw new Error(`Unexpected outbound request: ${url}`);
    }
    return Response.json({ id: 42, login: 'alice' });
  });
});

afterEach(() => {
  vi.restoreAllMocks();
  vi.useRealTimers();
});

function display(value?: Pick<Entry, 'title' | 'category' | 'description'>) {
  return value && {
    title: value.title,
    category: value.category,
    description: value.description,
  };
}

function rows(state: State) {
  return state.submissions.map(submission => ({
    sid: submission.submissionId,
    kind: submission.metadata.kind,
    id: submission.metadata.id,
    version: submission.metadata.version,
    sha256: submission.metadata.sha256,
    status: submission.status,
    updatedAt: submission.updatedAt,
    current: state.current.includes(submission.submissionId),
    ...display(submission.metadata),
  }));
}

function setup() {
  const bucket = new PetBucket();
  const { env } = makeEnv({ BUCKET: bucket as unknown as R2Bucket });
  const dispatch = async (request: Request) => {
    const ctx = makeCtx();
    const response = await worker.fetch(request, env, ctx.ctx);
    await ctx.settle();
    return response;
  };
  const call = async <T>(
    path: string,
    method: string,
    body: object | Uint8Array,
    status = 200,
    admin = true,
  ): Promise<T> => {
    const response = await dispatch(new Request(`https://example.org${path}`, {
      method,
      headers: {
        Authorization: 'Bearer synthetic_token',
        'X-Workshop-Account-Origin': 'https://github.com',
        ...(admin ? { 'X-Admin-Key': env.ADMIN_KEY! } : {}),
        'Content-Type': body instanceof Uint8Array ? 'application/zip' : 'application/json',
      },
      body: body instanceof Uint8Array ? body : JSON.stringify(body),
    }));
    const result = await response.json();
    expect(response.status, JSON.stringify(result)).toBe(status);
    return result as T;
  };
  const state = () =>
    JSON.parse(new TextDecoder().decode(bucket.objects.get(STATE_KEY)!.bytes)) as State;
  const entry = async (kind: 'pet' | 'companion') => {
    const response = await dispatch(new Request('https://example.org/market/workshop.json'));
    const catalog = await response.json() as {
      entries?: Entry[];
      largeEntries?: Entry[];
    };
    return {
      status: response.status,
      entry: [...(catalog.entries ?? []), ...(catalog.largeEntries ?? [])]
        .find(item => item.kind === kind && item.id === 'sample'),
    };
  };
  const tick = () => vi.setSystemTime(Date.now() + 1_000);
  const seed = async (kind: 'pet' | 'companion') => {
    const bytes = kind === 'pet' ? pet() : companion();
    const meta = metaFor(bytes, { kind, category: 'other' });
    const created = await call<{ submission: Submission }>(
      `${API}/submissions`, 'POST',
      { ...meta, requestId: 'backfill_current_fixture_0001' }, 201, false,
    );
    const a = created.submission.submissionId;
    await call(`${API}/submissions/${a}/archive`, 'PUT', bytes, 200, false);
    await call(`${ADMIN}/submissions/${a}/review`, 'POST', {
      decision: 'approve', reason: 'Approve synthetic fixture',
    });

    tick();
    const reworked = await call<{ submission: Submission }>(
      `${ADMIN}/submissions/${a}/rework`, 'POST',
      { reason: 'Republish the same release' },
    );
    const b = reworked.submission.submissionId;
    if (kind === 'companion') {
      tick();
      await call(`${ADMIN}/submissions/patch-meta`, 'POST', {
        reason: 'Set the current display metadata',
        patches: [{ submissionId: b, ...CURRENT }],
      });
    }
    tick();
    await call(`${ADMIN}/submissions/patch-meta`, 'POST', {
      reason: 'Correct the retained historical record',
      patches: [{ submissionId: a, ...HISTORY }],
    });
    tick();
    return { a, b, before: state() };
  };
  return { env, dispatch, state, entry, seed };
}

type Fixture = ReturnType<typeof setup> & {
  dir: string;
  requests: HttpRecord[];
  errors: string[];
  cli: (name: 'taxonomy' | 'previews', args: string[]) => Promise<CliResult>;
};

async function withWorkshop(run: (fixture: Fixture) => Promise<void>) {
  const fixture = setup();
  const dir = mkdtempSync(join(tmpdir(), 'workshop-backfill-current-'));
  const requests: HttpRecord[] = [];
  const errors: string[] = [];
  const children = new Set<ChildProcess>();
  let origin = '';
  const server = createServer(async (incoming, outgoing) => {
    try {
      const chunks: Buffer[] = [];
      for await (const chunk of incoming) chunks.push(Buffer.from(chunk));
      const bytes = Buffer.concat(chunks);
      const headers = new Headers();
      for (let i = 0; i < incoming.rawHeaders.length; i += 2) {
        headers.append(incoming.rawHeaders[i]!, incoming.rawHeaders[i + 1]!);
      }
      const method = incoming.method ?? 'GET';
      const record: HttpRecord = {
        method, path: incoming.url ?? '/', body: bytes.toString('utf8'),
      };
      requests.push(record);
      const response = await fixture.dispatch(new Request(
        new URL(record.path, origin),
        {
          method,
          headers,
          ...(method === 'GET' || method === 'HEAD' ? {} : { body: bytes }),
        },
      ));
      record.status = response.status;
      const responseBytes = Buffer.from(await response.arrayBuffer());
      outgoing.statusCode = response.status;
      response.headers.forEach((value, key) => outgoing.setHeader(key, value));
      outgoing.end(responseBytes);
    } catch (error) {
      errors.push(String(error));
      if (!outgoing.headersSent) outgoing.writeHead(500);
      outgoing.end('Workshop test bridge failed');
    }
  });
  try {
    await new Promise<void>((resolve, reject) => {
      server.once('error', reject);
      server.listen(0, '127.0.0.1', resolve);
    });
    const address = server.address();
    if (!address || typeof address === 'string') throw new Error('Missing loopback address');
    origin = `http://127.0.0.1:${address.port}`;

    const cli: Fixture['cli'] = (name, args) => new Promise(resolve => {
      const script = fileURLToPath(new URL(
        `../scripts/workshop-backfill-${name}.mjs`, import.meta.url,
      ));
      const child = execFile(
        process.execPath,
        [script, '--apply', '--origin', origin, ...args],
        {
          cwd: dir,
          env: { WORKSHOP_ADMIN_KEY: fixture.env.ADMIN_KEY! },
          encoding: 'utf8',
          timeout: 10_000,
          killSignal: 'SIGKILL',
          maxBuffer: 1024 * 1024,
        },
        (error, stdout, stderr) => {
          children.delete(child);
          resolve({
            code: error ? error.code ?? null : 0,
            signal: error?.signal ?? null,
            killed: Boolean(error?.killed),
            stdout,
            stderr,
            error: error?.message ?? null,
          });
        },
      );
      children.add(child);
    });
    await run({ ...fixture, dir, requests, errors, cli });
  } finally {
    for (const child of children) child.kill('SIGKILL');
    server.closeAllConnections();
    if (server.listening) {
      await new Promise<void>((resolve, reject) => {
        server.close(error => error ? reject(error) : resolve());
      });
    }
    rmSync(dir, { recursive: true, force: true });
  }
}

it('taxonomy backfill updates the current row after a later historical edit', async () => {
  await withWorkshop(async fixture => {
    const { a, b, before } = await fixture.seed('pet');
    const manifest = join(fixture.dir, 'taxonomy.json');
    writeFileSync(manifest, JSON.stringify({
      schema: 1,
      reason: 'Classify the current synthetic pet',
      items: [{ kind: 'pet', id: 'sample', category: 'animal' }],
    }));

    const cli = await fixture.cli('taxonomy', ['--manifest', manifest]);
    const catalog = await fixture.entry('pet');
    const after = fixture.state();
    const posts = fixture.requests.filter(request => request.method === 'POST');
    const witness = JSON.stringify({
      scenario: 'taxonomy', a, b, cli,
      requests: fixture.requests, errors: fixture.errors,
      catalog, before: rows(before), after: rows(after),
    }, null, 2);
    console.log(witness);

    expect(fixture.errors, witness).toEqual([]);
    expect({ code: cli.code, signal: cli.signal, killed: cli.killed }, witness)
      .toEqual({ code: 0, signal: null, killed: false });
    expect(cli.stdout, witness).toContain('updated 1 submissions');
    expect(before.current, witness).toEqual([b]);
    expect(before.submissions.find(s => s.submissionId === a)!.updatedAt >
      before.submissions.find(s => s.submissionId === b)!.updatedAt, witness).toBe(true);
    expect(posts, witness).toHaveLength(1);
    expect(after.current, witness).toEqual([b]);
    const payload = JSON.parse(posts[0]!.body);
    expect({
      path: posts[0]!.path,
      status: posts[0]!.status,
      patched: payload.patches.map((patch: { submissionId: string }) => patch.submissionId),
      catalogStatus: catalog.status,
      publicCategory: catalog.entry?.category,
      currentCategory: after.submissions.find(s => s.submissionId === b)?.metadata.category,
      historicalCategory: after.submissions.find(s => s.submissionId === a)?.metadata.category,
    }, witness).toEqual({
      path: `${ADMIN}/submissions/patch-meta`,
      status: 200,
      patched: [b],
      catalogStatus: 200,
      publicCategory: 'animal',
      currentCategory: 'animal',
      historicalCategory: 'other',
    });
  });
}, 30_000);

it.each([
  { name: 'automatic preview backfill preserves current metadata', explicit: false },
  { name: 'explicit preview --sid retains the selected historical source', explicit: true },
])('$name', async ({ explicit }) => {
  await withWorkshop(async fixture => {
    const { a, b, before } = await fixture.seed('companion');
    const image = png();
    const path = join(fixture.dir, 'preview.png');
    writeFileSync(path, image);
    const cli = await fixture.cli('previews', [
      '--item', `sample=${path}`,
      ...(explicit ? ['--sid', `sample=${a}`] : []),
    ]);
    const catalog = await fixture.entry('companion');
    const after = fixture.state();
    const posts = fixture.requests.filter(request => request.method === 'POST');
    const expectedSid = explicit ? a : b;
    const expectedSource = before.submissions.find(s => s.submissionId === expectedSid)!;
    const currentAfter = after.submissions.find(s => s.submissionId === after.current[0]);
    const picture = catalog.entry?.preview
      ? await fixture.dispatch(new Request(
        `https://example.org${catalog.entry.preview.path}`,
      ))
      : undefined;
    const pictureBytes = picture ? Buffer.from(await picture.arrayBuffer()) : undefined;
    const witness = JSON.stringify({
      scenario: explicit ? 'preview-explicit' : 'preview-automatic',
      a, b, expectedSid, cli,
      requests: fixture.requests, errors: fixture.errors,
      catalog, before: rows(before), after: rows(after),
      picture: picture && {
        status: picture.status,
        bytes: pictureBytes?.toString('base64'),
      },
    }, null, 2);
    console.log(witness);

    expect(fixture.errors, witness).toEqual([]);
    expect({ code: cli.code, signal: cli.signal, killed: cli.killed }, witness)
      .toEqual({ code: 0, signal: null, killed: false });
    expect(cli.stdout, witness).toContain('[apply] companion/sample reworked');
    expect(before.current, witness).toEqual([b]);
    expect(before.submissions.find(s => s.submissionId === b)?.preview, witness)
      .toBeUndefined();
    expect(before.submissions.find(s => s.submissionId === a)!.updatedAt >
      before.submissions.find(s => s.submissionId === b)!.updatedAt, witness).toBe(true);
    expect(posts, witness).toHaveLength(1);
    expect(after.current, witness).toHaveLength(1);
    expect(after.current[0], witness).not.toBe(a);
    expect(after.current[0], witness).not.toBe(b);
    expect({
      path: posts[0]!.path,
      status: posts[0]!.status,
      catalogStatus: catalog.status,
      publicDisplay: display(catalog.entry),
      currentDisplay: display(currentAfter?.metadata),
    }, witness).toEqual({
      path: `${ADMIN}/submissions/${expectedSid}/rework`,
      status: 200,
      catalogStatus: 200,
      publicDisplay: display(expectedSource.metadata),
      currentDisplay: display(expectedSource.metadata),
    });
    expect(catalog.entry?.preview, witness).toBeDefined();
    expect(picture?.status, witness).toBe(200);
    expect(pictureBytes, witness).toEqual(image);
  });
}, 30_000);
