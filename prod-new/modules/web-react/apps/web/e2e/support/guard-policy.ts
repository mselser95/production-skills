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
export const RAW_RUNNER_SPECS: readonly string[] = ['a11y.spec.ts', 'guard-policy.spec.ts', 'overflow.spec.ts'];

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

// The accessibility scan library is taken in ONE file (a11y.ts), never by a spec: a spec that built its own scan could choose its own
// rules or exclusions. Refused in every spelling and in every spec, the support specs included (no `import type` exception either).
const SCAN = String.raw`(?:@axe-core\/[A-Za-z0-9._-]+|axe-core|axe-playwright)(?:\/[^'"\`]*)?`;
const DIRECT_SCAN = new RegExp(String.raw`(?:\bfrom\s*|\brequire\s*\(\s*|\bimport\s*\(\s*|\bimport\s+(?:type\s+)?)['"\`]${SCAN}['"\`]`, 'g');

/** Every place a file takes the scan library, in any spelling (`import type` and a side-effect import included). */
export function findDirectScanImports(source: string): Finding[] {
  const stripped = source.replace(/^[ \t]*\/\*[\s\S]*?\*\//gm, blank).replace(/^[ \t]*\/\/[^\n]*/gm, blank);
  const lines = source.split('\n');
  const found: Finding[] = [];
  for (const m of stripped.matchAll(DIRECT_SCAN)) {
    const line = stripped.slice(0, m.index).split('\n').length;
    found.push({ line, text: (lines[line - 1] ?? '').trim() });
  }
  return found;
}

/** A test may skip the handshake only when its file is in the pinned list, it is tagged `@support`, and it carries no flow tag. */
export function isExempt(file: string, tags: readonly string[]): boolean {
  return RAW_RUNNER_SPECS.includes(file) && tags.includes('@support') && !tags.some((t) => t.startsWith('@flow:'));
}

/** The labels a flow spec passes to `settled(page, '<label>')`, and every use of `settled` as code whose label is not a plain string literal (so the set would be unknowable). A mention inside a string or a comment is not a use. */
export function findSettledLabels(source: string): { labels: string[]; computed: Finding[] } {
  const noComments = source
    .replace(/\/\*[\s\S]*?\*\//g, blank)
    .replace(/(^|\s)\/\/[^\n]*/g, blank)
    .replace(/\bimport\s+(?:type\s+)?\{[^}]*\}\s*from\s*['"`][^'"`]*['"`]/g, blank);
  // The same text with the inside of every string blanked (same length, same line breaks): a word in a title is not a call.
  const noStrings = noComments.replace(/'(?:[^'\\\n]|\\.)*'|"(?:[^"\\\n]|\\.)*"|`(?:[^`\\]|\\[\s\S])*`/g, (m) => `${m.slice(0, 1)}${blank(m.slice(1, -1))}${m.slice(-1)}`);
  const literalCall = /\bsettled\s*\(\s*[A-Za-z_$][\w$.]*\s*,\s*(['"])([^'"`\\\n]*)\1\s*[,)]/y;
  const lines = source.split('\n');
  const labels: string[] = [];
  const computed: Finding[] = [];
  for (const m of noStrings.matchAll(/\bsettled\b/g)) {
    literalCall.lastIndex = m.index;
    const lit = literalCall.exec(noComments);
    if (lit?.[2] !== undefined) {
      labels.push(lit[2]);
      continue;
    }
    const line = noComments.slice(0, m.index).split('\n').length;
    computed.push({ line, text: (lines[line - 1] ?? '').trim() });
  }
  return { labels, computed };
}
