import { readdirSync } from 'node:fs';
import { relative } from 'node:path';
import type { FullConfig, FullResult, Reporter, Suite, TestCase, TestResult } from '@playwright/test/reporter';
import { EXCEPTIONS } from './a11y-policy.ts';
import { E2E_DIR, EXCEPTION_ANNOTATION, GUARD_ANNOTATION, isExempt } from './guard-policy.ts';

// Two run-time checks, both made here because only the whole run can make them.
// 1. The handshake: every test that ran must carry the annotation the guarded `page` fixture adds just before it hands the page over (fixtures.ts), unless it is an
// exempt support spec (guard-policy.ts). A test that used the runner's own `test` under any import spelling has no annotation, so the
// run FAILS here, naming the file and line. A command line that replaces the reporters would drop this check: the config refuses that.
// 2. The end-of-run stale check: an entry of the exception table that matched no element in the WHOLE run fails the run, naming it. The
// in-run check judges an entry only in a state, width and scheme the run reaches; an entry that names one the run never reaches would
// never be judged (the table could only grow). The check is made only for a whole run: every project runs every spec file it owns and
// the grep is the default one. A run that names files, one project or a grep reaches fewer states, so it cannot judge the table.

const specFiles = (dir: string): string[] =>
  readdirSync(dir, { withFileTypes: true }).flatMap((e) => (e.name === 'node_modules' ? [] : e.isDirectory() ? specFiles(`${dir}${e.name}/`) : e.name.endsWith('.spec.ts') ? [`${dir}${e.name}`] : []));

export default class GuardReporter implements Reporter {
  private readonly bypassed: string[] = [];
  private readonly matched = new Set<string>();
  private whole = false;

  onBegin(config: FullConfig, suite: Suite): void {
    const onDisk = specFiles(E2E_DIR);
    const unfiltered = [config.grep].flat().every((g) => g.source === '.*') && config.grepInvert === null;
    const projects = suite.suites;
    this.whole =
      unfiltered &&
      projects.length === config.projects.length &&
      projects.every((p) => {
        const want = onDisk.filter((f) => p.title === 'narrow' || !f.endsWith('/a11y.spec.ts')).sort();
        const got = p.suites.map((f) => f.location?.file ?? '').sort();
        return want.length === got.length && want.every((f, i) => f === got[i]);
      });
  }

  onTestEnd(test: TestCase, result: TestResult): void {
    for (const a of result.annotations) if (a.type === EXCEPTION_ANNOTATION) this.matched.add(a.description ?? '');
    if (result.annotations.some((a) => a.type === GUARD_ANNOTATION)) return;
    const file = relative(E2E_DIR, test.location.file);
    if (isExempt(file, test.tags)) return;
    this.bypassed.push(`  ${file}:${test.location.line} [${test.parent.project()?.name ?? '?'}] ${test.title}`);
  }

  async onEnd(): Promise<{ status: FullResult['status'] } | undefined> {
    await Promise.resolve();
    let failed = false;
    if (this.bypassed.length > 0) {
      failed = true;
      console.error(`\nguard: ${this.bypassed.length} test(s) did not go through the guarded fixture. A flow test must import test from ./support/fixtures.ts AND use the page that fixture gives it (a test.extend({ page }) of your own replaces it, and browser.newContext() opens a page it cannot see; open a second page with context.newPage()):\n${this.bypassed.slice(0, 10).join('\n')}`);
    }
    const never = this.whole ? EXCEPTIONS.filter((_, i) => !this.matched.has(String(i))) : [];
    if (never.length > 0) {
      failed = true;
      console.error(`\nguard: ${never.length} exception(s) matched no element in the whole run: the state, width or scheme they name is never reached, or the problem is gone. Delete or correct the entry in e2e/support/a11y-policy.ts:\n${never.map((e) => `  ${e.rule} (${e.kind}) at ${e.selector}, states ${e.states.join('/')}${e.widths === undefined ? '' : `, widths ${e.widths.join('/')}`}${e.schemes === undefined ? '' : `, schemes ${e.schemes.join('/')}`} (${e.reason})`).join('\n')}`);
    }
    return failed ? { status: 'failed' } : undefined;
  }

  printsToStdio(): boolean {
    return false;
  }
}
