// Spec <-> flows <-> tests gate. Usage (from the app directory):
//   playwright test --list --reporter=json | node e2e/support/spec-flow-coverage.ts acceptance/account-summary.yaml e2e/flows.yaml [--probe <acceptance-coverage.sh>]
// Four checks, every one a line `FAIL ...` and exit 1:
//   (a) every flow of the spec's `flows:` block is in flows.yaml with the SAME id, title, screen and states;
//   (b) every flow of flows.yaml is in the spec;
//   (c) every flow has a tagged Playwright test in every project and every `@flow:` tag names a flow: e2e/support/flow-coverage.ts does it
//       (its tag reading is reused by running it, not copied), over the same list on stdin;
//   (d) with `--probe`, the spec passes `acceptance-coverage.sh --spec-only` (the probe is not part of this app, so the caller names it).
// Empty lists fail: a spec with no flow, a manifest with no flow.
import { spawnSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { basename, dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

export interface Flow {
  readonly id: string;
  readonly title: string;
  readonly screen: string;
  readonly states: readonly string[];
}

const KEYS = ['id', 'title', 'covers', 'screen', 'states'];

function list(raw: string): string[] | undefined {
  const m = /^\[(.*)\]$/.exec(raw.trim());
  return m === null ? undefined : (m[1] ?? '').split(',').map((s) => s.trim()).filter((s) => s !== '');
}

/** The flows of a text whose top-level `flows:` key holds `  - id:` blocks of plain scalars (the layout both files keep). */
export function parseFlows(text: string, where: string): { flows: Flow[]; problems: string[] } {
  const problems: string[] = [];
  const lines = text.split('\n');
  const start = lines.findIndex((l) => /^flows:\s*$/.test(l));
  if (start < 0) return { flows: [], problems: [`${where}: no top-level \`flows:\` block`] };
  const blocks: Record<string, string>[] = [];
  for (const line of lines.slice(start + 1)) {
    if (/^\S/.test(line)) break;
    if (/^\s*(#.*)?$/.test(line)) continue;
    const head = /^ {2}- (\w+):\s*(.*?)\s*$/.exec(line);
    const more = /^ {4}(\w+):\s*(.*?)\s*$/.exec(line);
    if (head !== null) blocks.push({ [head[1] ?? '']: head[2] ?? '' });
    else if (more !== null && blocks.length > 0) {
      const cur = blocks[blocks.length - 1] ?? {};
      if (!KEYS.includes(more[1] ?? '')) problems.push(`${where}: unknown key "${more[1]}"`);
      cur[more[1] ?? ''] = more[2] ?? '';
    } else problems.push(`${where}: a line the flows layout does not allow: ${line.trim()}`);
  }
  const flows: Flow[] = [];
  for (const b of blocks) {
    const states = list(b['states'] ?? '');
    if (b['id'] === undefined || b['title'] === undefined || b['screen'] === undefined || states === undefined) {
      problems.push(`${where}: flow ${b['id'] ?? '?'} lacks an id, title, screen or states list`);
      continue;
    }
    flows.push({ id: b['id'], title: b['title'], screen: b['screen'], states });
  }
  if (flows.length === 0) problems.push(`${where}: the flows block lists no flow`);
  // Every duplicate id, with its count, before any map is built from the list (a map would keep one and hide the rest).
  const count = new Map<string, number>();
  for (const b of blocks) if (b['id'] !== undefined) count.set(b['id'], (count.get(b['id']) ?? 0) + 1);
  for (const [id, n] of count) if (n > 1) problems.push(`${where}: flow id ${id} appears ${n} times`);
  return { flows, problems };
}

/** (a) and (b): the two flow lists are equal, id by id. */
export function compareFlows(spec: readonly Flow[], manifest: readonly Flow[]): string[] {
  const problems: string[] = [];
  const byId = (fs: readonly Flow[]) => new Map(fs.map((f) => [f.id, f] as const));
  const s = byId(spec);
  const m = byId(manifest);
  for (const [id, f] of s) {
    const g = m.get(id);
    if (g === undefined) {
      problems.push(`flow ${id} is in the spec and not in flows.yaml`);
      continue;
    }
    for (const k of ['title', 'screen'] as const) if (f[k] !== g[k]) problems.push(`flow ${id}: ${k} differs (spec "${f[k]}", flows.yaml "${g[k]}")`);
    if (f.states.join(',') !== g.states.join(',')) problems.push(`flow ${id}: states differ (spec [${f.states.join(', ')}], flows.yaml [${g.states.join(', ')}])`);
  }
  for (const id of m.keys()) if (!s.has(id)) problems.push(`flow ${id} is in flows.yaml and not in the spec`);
  return problems;
}

export interface Inputs {
  readonly specPath: string;
  readonly flowsPath: string;
  /** the `playwright test --list --reporter=json` output */
  readonly listJson: string;
  readonly probe?: string;
  /** the node executable that runs flow-coverage.ts (default: this process's) */
  readonly node?: string;
}

export function check(i: Inputs): string[] {
  const spec = parseFlows(readFileSync(i.specPath, 'utf8'), basename(i.specPath));
  const manifest = parseFlows(readFileSync(i.flowsPath, 'utf8'), basename(i.flowsPath));
  const problems = [...spec.problems, ...manifest.problems, ...compareFlows(spec.flows, manifest.flows)];
  // (c) the existing check, over flows.yaml, which (a)+(b) have just proved equal to the spec's flows.
  const here = dirname(fileURLToPath(import.meta.url));
  const cov = spawnSync(i.node ?? process.execPath, [resolve(here, 'flow-coverage.ts'), i.flowsPath], { input: i.listJson, encoding: 'utf8' });
  if (cov.error !== undefined) {
    problems.push(`flow-coverage.ts could not run: ${cov.error.message}`);
  } else if (cov.status !== 0) {
    const fails = cov.stdout.split('\n').filter((l) => l.startsWith('FAIL '));
    for (const l of fails) problems.push(l.slice(5));
    const err = cov.stderr.trim();
    if (err !== '') problems.push(`flow-coverage.ts stderr: ${err.split('\n').join(' | ').slice(0, 600)}`);
    if (fails.length === 0 && err === '') problems.push(`flow-coverage.ts exited ${cov.status} with no FAIL line: ${cov.stdout.trim().slice(0, 200)}`);
  }
  if (i.probe !== undefined) {
    const p = spawnSync('bash', [i.probe, '--spec-only', i.specPath], { encoding: 'utf8' });
    if (p.status !== 0) problems.push(`acceptance-coverage.sh --spec-only exited ${p.status}: ${(p.stdout + p.stderr).trim().split('\n').slice(-2).join(' | ')}`);
  }
  return problems;
}

if (process.argv[1] !== undefined && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const args = process.argv.slice(2);
  const at = args.indexOf('--probe');
  const probe = at >= 0 ? args[at + 1] : undefined;
  const [specPath, flowsPath] = at < 0 ? args : args.filter((_, k) => k !== at && k !== at + 1);
  if (specPath === undefined || flowsPath === undefined || (at >= 0 && probe === undefined)) {
    console.log('usage: spec-flow-coverage.ts <spec.yaml> <flows.yaml> [--probe <acceptance-coverage.sh>] < playwright-list.json');
    process.exit(2);
  }
  const problems = check({ specPath, flowsPath, listJson: readFileSync(0, 'utf8'), ...(probe === undefined ? {} : { probe }) });
  for (const p of problems) console.log(`FAIL ${p}`);
  console.log(problems.length === 0 ? 'ok: the spec, flows.yaml and the tagged tests agree' : `${problems.length} problem(s)`);
  process.exit(problems.length === 0 ? 0 : 1);
}
