// Run by the config when it loads (a child process: `node e2e/support/preflight.ts`), BEFORE any server starts. Refusals, each one
// line per problem, exit 1:
//   a fixed port is not free (a listener that accepts connections but never speaks HTTP would otherwise make the runner wait out its
//   timeout: the server start-up probe never gets an answer), and
//   a spec imports the runner package directly (see guard-policy.ts), so plain `pnpm e2e` refuses it before a browser is started; and
//   a spec (any spec) imports the accessibility scan library, which only support/a11y.ts may; and
//   an entry of the accessibility exception table names a state that is not in STATES (constants.ts), a width no project has, a scheme no project
//   uses, or a combination of widths and schemes no project runs (the pair rule, validateExceptions). That last one is a static fact: it is judged here, so a plain run, `--list`, a filter and a file argument all get it.
import { readdirSync, readFileSync } from 'node:fs';
import { createServer } from 'node:net';
import { EXCEPTIONS, validateExceptions } from './a11y-policy.ts';
import { API_PORT, APP_PORT, HOST, NOKEY_PORT, PROJECT_DEFS } from './constants.ts';
import { E2E_DIR, findDirectRunnerImports, findDirectScanImports, RAW_RUNNER_SPECS } from './guard-policy.ts';

function free(port: number): Promise<boolean> {
  return new Promise((resolve) => {
    const s = createServer();
    s.once('error', () => resolve(false));
    s.listen(port, HOST, () => s.close(() => resolve(true)));
  });
}

const problems: string[] = [];
for (const port of [APP_PORT, API_PORT, NOKEY_PORT]) {
  if (!(await free(port))) problems.push(`port ${port} is in use on ${HOST}: stop what holds it, the tier needs it free`);
}

const root = E2E_DIR;
const specs = (dir: string): string[] =>
  readdirSync(dir, { withFileTypes: true }).flatMap((e) => (e.name === 'node_modules' ? [] : e.isDirectory() ? specs(`${dir}${e.name}/`) : e.name.endsWith('.spec.ts') ? [`${dir}${e.name}`] : []));
for (const file of specs(root)) {
  for (const f of findDirectScanImports(readFileSync(file, 'utf8'))) {
    problems.push(`${file.slice(root.length)}:${f.line} imports the accessibility scan library directly (${f.text}): the scan runs in the shared fixture (support/a11y.ts), a spec never builds its own`);
  }
  if (RAW_RUNNER_SPECS.includes(file.slice(root.length))) continue;
  for (const f of findDirectRunnerImports(readFileSync(file, 'utf8'))) {
    problems.push(`${file.slice(root.length)}:${f.line} imports the runner package directly (${f.text}): import test and expect from ./support/fixtures.ts`);
  }
}

problems.push(...validateExceptions(EXCEPTIONS, PROJECT_DEFS));

for (const p of problems) console.log(p);
process.exit(problems.length === 0 ? 0 : 1);
