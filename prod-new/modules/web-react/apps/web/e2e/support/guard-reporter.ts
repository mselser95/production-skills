import { relative } from 'node:path';
import type { FullResult, Reporter, TestCase, TestResult } from '@playwright/test/reporter';
import { E2E_DIR, GUARD_ANNOTATION, isExempt } from './guard-policy.ts';

// The handshake, made here because only the whole run can make it: every test that ran must carry the annotation the guarded `page` fixture
// adds just before it hands the page over (fixtures.ts), unless it is an exempt support spec (guard-policy.ts). A test that used the
// runner's own `test` under any import spelling has no annotation, so the run FAILS here, naming the file and line. A command line that
// replaces the reporters would drop this check: the config refuses that. (The exception table's coordinates are NOT judged here: they are a
// static fact, checked when the config loads, by preflight.ts.)

export default class GuardReporter implements Reporter {
  private readonly bypassed: string[] = [];

  onTestEnd(test: TestCase, result: TestResult): void {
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
    return failed ? { status: 'failed' } : undefined;
  }

  printsToStdio(): boolean {
    return false;
  }
}
