// Flow coverage check. Usage (from the app directory):
//   playwright test --list --reporter=json | node e2e/support/flow-coverage.ts e2e/flows.yaml
// Exit 0 when every manifest id is covered in every project and every test is tagged with a known flow (or `@support`); else 1, one line per problem.
import { readFileSync } from 'node:fs';

interface Spec {
  title: string;
  tags?: string[];
  tests?: { projectName: string }[];
}
interface Suite {
  specs?: Spec[];
  suites?: Suite[];
}

function* specs(suite: Suite): Generator<Spec> {
  for (const s of suite.specs ?? []) yield s;
  for (const c of suite.suites ?? []) yield* specs(c);
}

const manifest = readFileSync(process.argv[2] ?? 'e2e/flows.yaml', 'utf8');
const ids = [...manifest.matchAll(/^ {2}- id: (\S+)\s*$/gm)].map((m) => m[1] ?? '');
const list = JSON.parse(readFileSync(0, 'utf8')) as { suites?: Suite[]; errors?: unknown[]; config?: { projects?: { name: string }[] } };
const problems: string[] = [];
if (ids.length === 0) problems.push('the manifest lists no flow');
if ((list.errors ?? []).length > 0) problems.push('the runner reported errors while listing');
const projects = (list.config?.projects ?? []).map((p) => p.name);
if (projects.length === 0) problems.push('the runner listed no project');

const covered = new Map<string, Set<string>>();
let tests = 0;
for (const suite of list.suites ?? []) {
  for (const spec of specs(suite)) {
    const flowTags = (spec.tags ?? []).filter((t) => t.startsWith('flow:')).map((t) => t.slice(5));
    const support = (spec.tags ?? []).includes('support');
    if (flowTags.length === 0 && !support) problems.push(`test without a flow tag or @support: ${spec.title}`);
    for (const f of flowTags) {
      if (!ids.includes(f)) problems.push(`test names flow "${f}" that is not in the manifest: ${spec.title}`);
      for (const t of spec.tests ?? []) {
        tests += 1;
        const set = covered.get(f) ?? new Set<string>();
        set.add(t.projectName);
        covered.set(f, set);
      }
    }
  }
}
for (const id of ids) {
  for (const p of projects) if (!covered.get(id)?.has(p)) problems.push(`flow ${id} has no test in project ${p}`);
}
for (const p of problems) console.log(`FAIL ${p}`);
console.log(problems.length === 0 ? `ok: ${ids.length} flows, each covered in ${projects.length} projects (${tests} flow tests)` : `${problems.length} problem(s)`);
process.exit(problems.length === 0 ? 0 : 1);
