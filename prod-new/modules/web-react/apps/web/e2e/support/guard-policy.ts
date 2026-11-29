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

/** The source twice, same length and line breaks: `code` with the comments blanked, `bare` with the comments AND the inside of every string and template text blanked. A small scanner, not a regex: a quote inside a string or a comment marker inside a string does not confuse it. */
function lex(src: string): { code: string; bare: string } {
  const code: string[] = [];
  const bare: string[] = [];
  const mask = (c: string): string => (c === '\n' ? c : ' ');
  const open: number[] = []; // brace depth at each open `${` of a template
  let mode: 'code' | 'line' | 'block' | "'" | '"' | '`' = 'code';
  let depth = 0;
  for (let i = 0; i < src.length; i++) {
    const c = src.charAt(i);
    const n = src.charAt(i + 1);
    const both = (x: string, y: string = x): void => {
      code.push(x);
      bare.push(y);
    };
    if (mode === 'line') {
      if (c === '\n') mode = 'code';
      both(mask(c));
    } else if (mode === 'block') {
      if (c === '*' && n === '/') {
        both(' ');
        both(' ');
        i++;
        mode = 'code';
      } else both(mask(c));
    } else if (mode === 'code') {
      if (c === '/' && (n === '/' || n === '*')) {
        mode = n === '/' ? 'line' : 'block';
        both(' ');
        both(' ');
        i++;
      } else if (c === "'" || c === '"' || c === '`') {
        mode = c;
        both(c);
      } else if (c === '}' && open.length > 0 && open[open.length - 1] === depth - 1) {
        open.pop();
        depth--;
        mode = '`';
        both(c);
      } else {
        if (c === '{') depth++;
        if (c === '}') depth--;
        both(c);
      }
    } else if (c === '\\') {
      both(c, ' ');
      both(n, mask(n));
      i++;
    } else if (c === mode || (c === '\n' && mode !== '`')) {
      mode = 'code';
      both(c);
    } else if (mode === '`' && c === '$' && n === '{') {
      open.push(depth);
      depth++;
      mode = 'code';
      both(c);
      both(n);
      i++;
    } else both(c, mask(c));
  }
  return { code: code.join(''), bare: bare.join('') };
}

/**
 * The labels a flow spec passes to `settled(page, '<label>')`, the uses of `settled` as code whose label is not a plain string literal (so the set would be unknowable; a
 * template literal is one, and a line is reported once), and the imports of `settled` under another name (`settled as s`: calls through the alias would be neither collected
 * nor checked). A mention inside a string, a comment or a type position (`typeof settled`) is not a use.
 */
export function findSettledLabels(source: string): { labels: string[]; computed: Finding[]; aliased: Finding[] } {
  const { code, bare } = lex(source);
  const lines = source.split('\n');
  const at = (index: number): Finding => {
    const line = code.slice(0, index).split('\n').length;
    return { line, text: (lines[line - 1] ?? '').trim() };
  };
  const aliased: Finding[] = [];
  const hidden = bare.split('');
  for (const m of code.matchAll(/\bimport\s+(?:type\s+)?\{([^}]*)\}\s*from\s*['"`][^'"`]*['"`]/g)) {
    if (/\bsettled\s+as\b/.test(m[1] ?? '')) aliased.push(at(m.index));
    for (let k = m.index; k < m.index + m[0].length; k++) if (hidden[k] !== '\n') hidden[k] = ' ';
  }
  const literalCall = /\bsettled\s*\(\s*[A-Za-z_$][\w$.]*\s*,\s*(['"])([^'"`\\\n]*)\1\s*[,)]/y;
  const labels: string[] = [];
  const computed: Finding[] = [];
  for (const m of hidden.join('').matchAll(/\bsettled\b/g)) {
    if (/\btypeof\s*$/.test(code.slice(0, m.index))) continue;
    literalCall.lastIndex = m.index;
    const lit = literalCall.exec(code);
    if (lit?.[2] !== undefined) labels.push(lit[2]);
    else if (!computed.some((f) => f.line === at(m.index).line)) computed.push(at(m.index));
  }
  return { labels, computed, aliased };
}
