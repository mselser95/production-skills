// provenance: candidate; ttl: 2027-06-30; subject: the sources of the ui package hold no raw token value, no unsafe construct, and every component directory is complete
// @vitest-environment node
import { contract, leafPaths } from '@ds-scope/theme';
import { cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { RULES, cssFindings, indexExports, isInteractive, lex, structureFindings, tsFindings, walk } from './rules.ts';
import type { Finding, Rule } from './rules.ts';

const here = dirname(fileURLToPath(import.meta.url));
const srcDir = join(here, '..', 'src');

/** Every `var(--ds-...)` the theme contract offers a component. */
function contractVars(): Set<string> {
  const out = new Set<string>();
  for (const path of leafPaths(contract)) {
    let node: unknown = contract;
    for (const key of path.split('.')) node = typeof node === 'object' && node !== null ? Reflect.get(node, key) : undefined;
    const m = typeof node === 'string' ? /^var\((--[\w-]+)\)$/.exec(node) : null;
    if (m?.[1] !== undefined) out.add(m[1]);
  }
  return out;
}
const KNOWN = contractVars();
const rulesOf = (f: Finding[]): Rule[] => [...new Set(f.map((x) => x.rule))].sort();
const ts = (src: string): Rule[] => rulesOf(tsFindings(src, 'x.tsx'));
const css = (src: string): Rule[] => rulesOf(cssFindings(src, 'x.css', KNOWN));

describe('the guard has something to guard', () => {
  it('knows the contract variables, and finds components, stylesheets and sources in src/', () => {
    expect(KNOWN.size).toBeGreaterThan(100);
    expect(KNOWN.has('--ds-color-border-focus')).toBe(true);
    const files = walk(srcDir);
    expect(files.filter((f) => f.endsWith('.css')).length).toBeGreaterThanOrEqual(1);
    expect(files.filter((f) => /\.tsx?$/.test(f) && !f.endsWith('.d.ts')).length).toBeGreaterThanOrEqual(4);
    expect(files.some((f) => f === 'components/Button/Button.tsx')).toBe(true);
  });

  it('runs in a node environment (it reads the file system)', () => {
    expect(typeof window).toBe('undefined');
  });
});

describe('every finding in src', () => {
  it('no TypeScript source has a finding', () => {
    const found: string[] = [];
    for (const f of walk(srcDir).filter((x) => /\.tsx?$/.test(x))) {
      for (const x of tsFindings(readFileSync(join(srcDir, f), 'utf8'), f)) found.push(`${x.file}:${x.line} ${x.rule} ${x.text}`);
    }
    expect(found).toEqual([]);
  });

  it('no stylesheet has a finding (raw colour, length, duration, or a variable the contract does not offer)', () => {
    const found: string[] = [];
    for (const f of walk(srcDir).filter((x) => x.endsWith('.css'))) {
      for (const x of cssFindings(readFileSync(join(srcDir, f), 'utf8'), f, KNOWN)) found.push(`${x.file}:${x.line} ${x.rule} ${x.text}`);
    }
    expect(found).toEqual([]);
  });

  it('every component directory is complete and exported, every export has a test', () => {
    expect(structureFindings(srcDir).map((x) => `${x.rule} ${x.text}`)).toEqual([]);
  });
});

interface Case {
  readonly rule: Rule;
  readonly bad: string;
  readonly good: string;
  readonly kind: 'ts' | 'css';
}
const CASES: readonly Case[] = [
  { rule: 'raw-colour', kind: 'css', bad: '.a { color: #fff; }', good: '.a { color: var(--ds-color-text-primary); background: transparent; }' },
  { rule: 'raw-colour', kind: 'css', bad: '.a { color: rgb(0 0 0); }', good: '.a { color: currentcolor; }' },
  { rule: 'raw-colour', kind: 'css', bad: '.a { border: var(--ds-border-width-thin) solid red; }', good: '.a { border: var(--ds-border-width-thin) solid var(--ds-color-border-default); }' },
  { rule: 'raw-colour', kind: 'ts', bad: "const c = '#a1b2c3';", good: "const c = 'ds-button';" },
  { rule: 'raw-length', kind: 'css', bad: '.a { padding: 12px; }', good: '.a { padding: 0; margin: 0px; border-width: 1px; width: 50%; line-height: 1.5; }' },
  { rule: 'raw-length', kind: 'css', bad: '.a { margin: -0.5rem; }', good: '.a { margin: calc(var(--ds-space-inset-sm) * -1); }' },
  { rule: 'raw-length', kind: 'css', bad: '.a { width: calc(100% - 4px); }', good: '.a { width: calc(100% - var(--ds-space-inset-xs)); transform: rotate(360deg); }' },
  { rule: 'raw-length', kind: 'ts', bad: "const w = '2rem';", good: "const w = 'ds-button--2xl';" },
  { rule: 'raw-duration', kind: 'css', bad: '.a { transition: opacity 200ms; }', good: '.a { transition: opacity var(--ds-motion-duration-fast); animation-delay: 0s; }' },
  { rule: 'raw-duration', kind: 'css', bad: '.a { animation: spin 1.5s linear infinite; }', good: '.a { animation: spin var(--ds-motion-duration-slower) linear infinite; }' },
  { rule: 'raw-duration', kind: 'ts', bad: "const t = '0.3s ease';", good: "const t = 'ds-fast';" },
  { rule: 'unknown-token', kind: 'css', bad: '.a { color: var(--ds-color-text-primry); }', good: '.a { color: var(--ds-color-text-primary); --_local: 1; margin: var(--_local); }' },
  { rule: 'dangerous-html', kind: 'ts', bad: 'const x = <p dangerouslySetInnerHTML={{ __html: y }} />;', good: '// dangerouslySetInnerHTML is refused\nconst x = <p>{y}</p>;' },
  { rule: 'dangerous-html', kind: 'ts', bad: 'el.innerHTML = y;', good: 'el.textContent = y;' },
  { rule: 'module-scope-global', kind: 'ts', bad: 'const w = window.innerWidth;', good: 'export function f() { return window.innerWidth; }\nconst g = () => document.title;\nexport const ok = typeof window === "undefined";' },
  { rule: 'module-scope-global', kind: 'ts', bad: 'export const table = { width: window.innerWidth };', good: 'export const table = { read: () => window.innerWidth };\nexport const t2 = { read() { return document.title; } };' },
  { rule: 'module-scope-global', kind: 'ts', bad: 'document.addEventListener("x", f);', good: 'export class A { m() { return document.title; } }' },
  { rule: 'default-export', kind: 'ts', bad: 'export default function A() {}', good: 'export function A() {}' },
  { rule: 'default-export', kind: 'ts', bad: 'const A = 1;\nexport { A as default };', good: 'const A = 1;\nexport { A as B };' },
  { rule: 'react-fc', kind: 'ts', bad: "import type { FC } from 'react';\nexport const A: FC = () => null;", good: 'export function A(): null { return null; }' },
  { rule: 'any', kind: 'ts', bad: 'export const f = (x: any) => x;', good: 'export const f = (x: unknown) => x;\nconst has = list.any;' },
  { rule: 'type-assertion', kind: 'ts', bad: 'const n = value as number;', good: "import { a as b } from './m.ts';\nexport { b as c };\nexport * as ns from './n.ts';\nconst k = ['a'] as const;" },
  { rule: 'non-null', kind: 'ts', bad: 'const n = map.get(k)!.size;', good: 'const n = !map.has(k) && a !== b && a != c;\nconst m = x ? !y : !z;' },
  { rule: 'ts-directive', kind: 'ts', bad: '// @ts-ignore\nconst a: number = "x";', good: '// a plain comment\nconst a = 1;' },
  { rule: 'inline-style', kind: 'ts', bad: 'const x = <p style={{ margin: 0 }} />;', good: 'const x = <p className="a" />;\nconst s = el.style;' },
  { rule: 'inline-style', kind: 'ts', bad: 'interface P { style?: object }', good: 'interface P { styled: object }' },
  { rule: 'server-directive', kind: 'ts', bad: "'use client';\nexport const a = 1;", good: "const note = 'use the client';" },
  { rule: 'server-directive', kind: 'ts', bad: "import x from 'react-server-dom-webpack/client';", good: "import { x } from 'react';" },
  { rule: 'unterminated-string', kind: 'ts', bad: "const x = <p>Don't</p>;", good: 'const x = <p>Do not</p>;' },
];

describe('each rule fires on a bad fixture and stays quiet on a good one', () => {
  it('has at least one case for every rule that works on text', () => {
    const structural: Rule[] = ['component-files', 'export-without-test', 'component-not-exported', 'css-not-imported', 'accessible-name-call'];
    const covered = new Set(CASES.map((c) => c.rule));
    expect(RULES.filter((r) => !covered.has(r) && !structural.includes(r))).toEqual([]);
    expect(RULES).toHaveLength(20);
  });

  for (const [n, c] of CASES.entries()) {
    it(`${c.rule} #${n + 1}: bad fires, good is clean`, () => {
      const run = c.kind === 'ts' ? ts : css;
      expect(run(c.bad)).toContain(c.rule);
      expect(run(c.good)).not.toContain(c.rule);
    });
  }

  it('a comment or a string cannot hide a call, and a closing JSX tag is not a regex', () => {
    expect(ts('const a = 1; /* any */ // as number\nconst s = "any as number";')).toEqual([]);
    expect(ts('const a = <div>{x}</div>;\nconst b: any = 1;')).toEqual(['any']);
    expect(ts('const t = `${a} ${b as number}`;')).toEqual(['type-assertion']);
  });

  it('lex keeps template text apart from the code in its substitutions', () => {
    const kinds = lex('const t = `a${b}c`;').tokens.map((x) => x.kind);
    expect(kinds).toEqual(['id', 'id', 'punct', 'tpl', 'id', 'tpl', 'punct']);
  });
});

describe('component interactivity detection', () => {
  it('a button, an input, an onClick prop or a role is interactive; a plain hr is not', () => {
    expect(isInteractive('export function A() { return <button type="button" />; }')).toBe(true);
    expect(isInteractive('export function A() { return <input />; }')).toBe(true);
    expect(isInteractive('export function A() { return <div onClick={f} />; }')).toBe(true);
    expect(isInteractive('export function A() { return <div role="switch" />; }')).toBe(true);
    expect(isInteractive('export function A() { return <hr className="x" />; }')).toBe(false);
  });

  it('indexExports lists value exports and skips type exports', () => {
    expect(indexExports("export { A, B } from './components/A/A.tsx';\nexport type { P } from './components/A/A.tsx';")).toEqual([
      { name: 'A', from: './components/A/A.tsx' },
      { name: 'B', from: './components/A/A.tsx' },
    ]);
  });
});

describe('component directory rules, tried on copies of src/', () => {
  const make = (): { dir: string; done: () => void } => {
    const dir = mkdtempSync(join(tmpdir(), 'ds-ui-guard-'));
    cpSync(srcDir, join(dir, 'src'), { recursive: true });
    return { dir: join(dir, 'src'), done: () => rmSync(dirname(join(dir, 'src')), { recursive: true, force: true }) };
  };
  const ghost = (dir: string, files: readonly string[]): void => {
    const d = join(dir, 'components', 'Ghost');
    mkdirSync(d, { recursive: true });
    for (const f of files) writeFileSync(join(d, `Ghost.${f}`), f === 'tsx' ? "import './Ghost.css';\nexport function Ghost() { return <hr />; }\n" : f === 'css' ? '.ds-ghost { margin: 0; }\n' : "import { expectAccessibleName } from '../../../test/support/a11y.ts';\nexpectAccessibleName;\n");
  };
  const exportGhost = (dir: string): void => {
    writeFileSync(join(dir, 'index.ts'), `${readFileSync(join(dir, 'index.ts'), 'utf8')}export { Ghost } from './components/Ghost/Ghost.tsx';\n`);
  };

  it('control: an untouched copy has no finding', () => {
    const { dir, done } = make();
    expect(structureFindings(dir)).toEqual([]);
    done();
  });

  it('a complete second component with an export is clean', () => {
    const { dir, done } = make();
    ghost(dir, ['tsx', 'css', 'test.tsx']);
    exportGhost(dir);
    expect(structureFindings(dir)).toEqual([]);
    done();
  });

  it('a component exported without a test file is a finding', () => {
    const { dir, done } = make();
    ghost(dir, ['tsx', 'css']);
    exportGhost(dir);
    expect(rulesOf(structureFindings(dir))).toEqual(['component-files', 'export-without-test']);
    done();
  });

  it('a component directory without a stylesheet, or not exported, is a finding', () => {
    const { dir, done } = make();
    ghost(dir, ['tsx', 'test.tsx']);
    expect(rulesOf(structureFindings(dir))).toEqual(['component-files', 'component-not-exported']);
    done();
  });

  it('a component that does not import its stylesheet is a finding', () => {
    const { dir, done } = make();
    ghost(dir, ['tsx', 'css', 'test.tsx']);
    exportGhost(dir);
    writeFileSync(join(dir, 'components', 'Ghost', 'Ghost.tsx'), 'export function Ghost() { return <hr />; }\n');
    expect(rulesOf(structureFindings(dir))).toEqual(['css-not-imported']);
    done();
  });

  it('an interactive component whose test never calls expectAccessibleName is a finding', () => {
    const { dir, done } = make();
    ghost(dir, ['tsx', 'css', 'test.tsx']);
    exportGhost(dir);
    writeFileSync(join(dir, 'components', 'Ghost', 'Ghost.tsx'), "import './Ghost.css';\nexport function Ghost() { return <button type=\"button\">x</button>; }\n");
    writeFileSync(join(dir, 'components', 'Ghost', 'Ghost.test.tsx'), "import { expect } from 'vitest';\nexpect(1).toBe(1);\n");
    expect(rulesOf(structureFindings(dir))).toEqual(['accessible-name-call']);
    writeFileSync(join(dir, 'components', 'Ghost', 'Ghost.test.tsx'), "import { expectAccessibleName } from '../../../test/support/a11y.ts';\nexpectAccessibleName(document.body);\n");
    expect(structureFindings(dir)).toEqual([]);
    expect(existsSync(join(dir, 'components', 'Ghost', 'Ghost.test.tsx'))).toBe(true);
    done();
  });

  it('a component name that is not PascalCase is a finding', () => {
    const { dir, done } = make();
    mkdirSync(join(dir, 'components', 'ghost'), { recursive: true });
    expect(rulesOf(structureFindings(dir))).toContain('component-files');
    done();
  });
});
