import { spawnSync } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';

const worker = resolve(__dirname, '..');
const today = '2026-12-11';
const names = ['downloads', 'checks', 'usage'] as const;
type Name = typeof names[number];
type Point = Record<string, string | number>;
type Rows = Record<Name, Record<string, unknown>[]>;
const clean = Object.fromEntries(Object.entries(process.env).filter(([key]) => !/^(CF_|CLOUDFLARE|GH_|GITHUB_|STATS_)/.test(key)));
const env = { ...clean, CF_ACCOUNT_ID: '0123456789abcdef0123456789abcdef', CF_KV_QUOTA_ID: 'fedcba9876543210fedcba9876543210' };
let sql: Record<Name, string>;
const observed: unknown[] = [];

function command(file: string, args: string[], input?: string) {
  const result = spawnSync(file, args, { cwd: worker, env, input, encoding: 'utf8', timeout: 10_000 });
  expect(result.status, result.stderr || String(result.error || '')).toBe(0);
  return result.stdout;
}

beforeAll(() => {
  const dry = command('bash', ['scripts/stats.sh', '--dry-run', '--days', '8']);
  sql = Object.fromEntries(dry.split('\n-- ').slice(1).map(part => {
    const [name, ...query] = part.trim().split('\n');
    return [name, query.join('\n')];
  })) as Record<Name, string>;
  expect(Object.keys(sql).sort()).toEqual([...names].sort());
});
afterAll(() => {
  if (process.env.STATS_SAMPLING_EVIDENCE) writeFileSync(process.env.STATS_SAMPLING_EVIDENCE, JSON.stringify({ sql, observed }, null, 2));
});

// The aggregates are executed, not inferred from SQL text. Only the clock
// expression and the API's output-format clause need adapting for SQLite.
function query(points: Partial<Record<Name, Point[]>>): Rows {
  return JSON.parse(command('python3', ['-I', '-c', `
import json, re, sqlite3, sys
p = json.load(sys.stdin)
db = sqlite3.connect(':memory:')
db.row_factory = sqlite3.Row
columns = ['timestamp INTEGER', '_sample_interval INTEGER DEFAULT 1']
columns += [f"blob{i} TEXT DEFAULT ''" for i in range(1, 10)]
columns += [f'double{i} REAL DEFAULT 0' for i in range(1, 15)]
result = {}
for name, sql in p['sql'].items():
    table = 'dshgo_' + name
    db.execute(f"CREATE TABLE {table} ({','.join(columns)})")
    for row in p['points'].get(name, []):
        db.execute(f"INSERT INTO {table} ({','.join(row)}) VALUES ({','.join('?' for _ in row)})", list(row.values()))
    sql = re.sub(r"NOW\\(\\) - INTERVAL '(\\d+)' DAY", lambda m: str(p['now'] - int(m[1]) * 86400), sql)
    sql = re.sub(r'\\s+FORMAT JSON\\s*$', '', sql)
    result[name] = [dict(row) for row in db.execute(sql)]
print(json.dumps(result))
`], JSON.stringify({ sql, points, now: Date.parse(today + 'T12:00:00Z') / 1000 })));
}

function point(blobs: string[], sample = 1, doubles: number[] = []): Point {
  return { timestamp: Date.parse(blobs[0] + 'T12:00:00Z') / 1000, _sample_interval: sample,
    ...Object.fromEntries(blobs.map((v, i) => [`blob${i + 1}`, v])),
    ...Object.fromEntries(doubles.map((v, i) => [`double${i + 1}`, v])) };
}
const usage = (day = today, sample = 1, app = '1.0.17', build = 200, turns = 3) =>
  point([day, 'install', app, 'arm64-v8a', 'maker', 'zh', 'proot', '', ''], sample, [build, 34, turns]);
const input = (sample: number) => ({
  downloads: [point([today, 'cn', '1.0.17', 'CN', ''], sample), point([today, 'cn', '1.0.17', 'CN', 'device'])],
  checks: [point([today, 'device', '1.0.17', 'arm64-v8a'], sample), point([today, 'device', '1.0.17', 'arm64-v8a'])],
  usage: [usage(today, sample, '1.0.17', 200, 7), usage()],
});

function report(rows: Rows) {
  const dir = mkdtempSync(join(tmpdir(), 'dshgo-sampling-'));
  try {
    for (const name of names) writeFileSync(join(dir, name + '.json'), JSON.stringify({ data: rows[name] }));
    const out = command('python3', ['-I', 'scripts/stats-report.py', dir, '8', today]);
    observed.push({ rows, out });
    return out;
  } finally { rmSync(dir, { recursive: true, force: true }); }
}
const squash = (s: string) => s.replace(/[ \t]+/g, ' ');
function sections(out: string) {
  const starts = ['\n下载（', '\n近似日活（', '\nApp 统计（'].map(title => out.indexOf(title));
  expect(starts.every(index => index >= 0)).toBe(true);
  return starts.map((start, i) => out.slice(start, starts[i + 1] ?? out.length));
}

describe('sampling visibility in the legacy stats report', () => {
  it('warns in each sampled section without multiplying its existing counts', () => {
    const rows = query(input(8));
    const out = report(rows);
    const text = squash(out);
    expect(text).toContain(`${today} 9 1 9 0 0 1.0.17×9`);
    expect(text).toContain(`${today} 1 9 1.0.17 100%`);
    expect(text).toContain(`${today} 1 7 0 0 0 0 0`);
    for (const part of sections(out)) expect.soft(part, JSON.stringify({ rows, out })).toContain('观察到采样');
  });

  it('does not claim sampling or completeness for sample-one, legacy, or empty rows', () => {
    const one = report(query(input(1)));
    expect(squash(one)).toContain(`${today} 2 1 2 0 0 1.0.17×2`);
    const legacy = report({ downloads: [{ day: today, device: 'd', n: '1' }], checks: [{ day: today, device: 'd', n: '1' }], usage: [{ day: today, device: 'd', build: 1, turns: 3 }] });
    const empty = report({ downloads: [], checks: [], usage: [] });
    for (const out of [one, legacy, empty]) {
      expect(out).not.toMatch(/观察到采样|未采样|无采样|完整|全量/);
    }
    expect(empty.match(/（没有数据）/g)).toHaveLength(3);
  });

  it('keeps usage sampling evidence from retention history and an older build group', () => {
    const historyRows = query({ usage: [usage('2026-11-13', 8), usage('2026-12-04'), usage()] });
    const history = report(historyRows);
    expect(historyRows.usage.map(row => row.day)).toContain('2026-11-13');
    expect(squash(history)).toContain('2026-12-04 1 3 0 0 0 0 0');
    expect(history).toContain('（还不满 7 天）');
    const buildRows = query({ usage: [usage(today, 8, '1.0.16', 100, 9), usage()] });
    const builds = report(buildRows);
    expect(buildRows.usage).toHaveLength(2);
    expect(squash(builds)).toContain(`${today} 1 9 0 0 0 0 0`);
    expect(builds).toContain('版本：1.0.17 100%');
    for (const [out, rows] of [[history, historyRows], [builds, buildRows]] as const) {
      const [downloads, checks, app] = sections(out);
      expect(downloads + checks).not.toContain('观察到采样');
      expect.soft(app, JSON.stringify({ rows, out })).toContain('观察到采样');
    }
  });
});
