// The policy that keeps the shared fixture unavoidable, in ONE place. Three layers read it:
//   1. preflight.ts (run when the config loads): refuses a spec that imports the runner package directly, in any spelling
//   2. guard-reporter.ts (a reporter of the config): fails the run when an executed test never went through the guarded fixture
//   3. guard-policy.spec.ts: pins this list and the scanner
// A spec that needs the raw runner (it tests the tier's own helpers, not the app) must be named in RAW_RUNNER_SPECS, must be tagged
// `@support` and must carry no `@flow:` tag. A spec outside the list is NOT exempt, whatever it is tagged.

import { fileURLToPath } from 'node:url';

/** The e2e/ directory, with a trailing slash. */
export const E2E_DIR = fileURLToPath(new URL('../', import.meta.url));

/** Paths (relative to e2e/) that may use the runner's own `test`. */
export const RAW_RUNNER_SPECS: readonly string[] = ['guard-policy.spec.ts', 'overflow.spec.ts'];

/** The annotation the guarded `page` fixture adds to every test that uses it (the handshake the reporter checks). */
export const GUARD_ANNOTATION = 'guarded-fixture';

export interface Finding {
  readonly line: number;
  readonly text: string;
}

const RUNNER = String.raw`(?:@playwright\/test|playwright|playwright-core)(?:\/[^'"\`]*)?`;
// One `import type` STATEMENT by its grammar (a namespace, a default name or a braced list, which may span lines), never a lazy
// "anything up to a from": that would let an `import type` line with no semicolon swallow the next line's runner import.
const TYPE_ONLY = new RegExp(String.raw`\bimport\s+type\s+(?:\*\s+as\s+\w+|\w+|\{[^}]*\})\s*from\s*['"\`]${RUNNER}['"\`]\s*;?`, 'g');
const DIRECT = new RegExp(String.raw`(?:\bfrom\s*|\brequire\s*\(\s*|\bimport\s*\(\s*|\bimport\s+)['"\`]${RUNNER}['"\`]`, 'g');

const blank = (m: string): string => m.replace(/[^\n]/g, ' ');

/** Every place a file takes the runner package other than as `import type` (any quote style, `require(`, dynamic `import(`, side-effect `import '...'`, `export ... from`). */
export function findDirectRunnerImports(source: string): Finding[] {
  const stripped = source
    .replace(/^[ \t]*\/\*[\s\S]*?\*\//gm, blank)
    .replace(/^[ \t]*\/\/[^\n]*/gm, blank)
    .replace(TYPE_ONLY, blank);
  const lines = source.split('\n');
  const found: Finding[] = [];
  for (const m of stripped.matchAll(DIRECT)) {
    const line = stripped.slice(0, m.index).split('\n').length;
    found.push({ line, text: (lines[line - 1] ?? '').trim() });
  }
  return found;
}

/** A test may skip the handshake only when its file is in the pinned list, it is tagged `@support`, and it carries no flow tag. */
export function isExempt(file: string, tags: readonly string[]): boolean {
  return RAW_RUNNER_SPECS.includes(file) && tags.includes('@support') && !tags.some((t) => t.startsWith('@flow:'));
}
