// provenance: candidate; ttl: 2027-06-30; subject: the sources of the ui package hold no raw token value, no unsafe construct, and every component directory is complete
// @vitest-environment node
import { contract, leafPaths } from '@ds-scope/theme';
import { cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { HAIRLINE_PROPS, KEYWORDS, UNITLESS_OK, valueFindings } from './css.ts';
import { RULES, cssFindings, indexExports, lex, structureFindings, tsFindings, tsFindingsIn, walk } from './rules.ts';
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
const ts = (src: string): Rule[] => rulesOf(tsFindings(src, 'x.tsx', KNOWN));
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
    const found = tsFindingsIn(srcDir, KNOWN).map((x) => `${x.file}:${x.line} ${x.rule} ${x.text}`);
    expect(found).toEqual([]);
  });

  it('the source scan reads .mts and .cts files too', () => {
    const dir = mkdtempSync(join(tmpdir(), 'ds-scan-'));
    try {
      writeFileSync(join(dir, 'bad.mts'), 'export const x: any = 1;\n');
      writeFileSync(join(dir, 'bad.cts'), 'export const y: any = 1;\n');
      expect(tsFindingsIn(dir).map((x) => `${x.file} ${x.rule}`).sort()).toEqual(['bad.cts any', 'bad.mts any']);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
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
  { rule: 'raw-length', kind: 'css', bad: '.a { padding: 12px; }', good: '.a { padding: 0; margin: 0px; inline-size: 1px; width: 50%; flex: 1; }' },
  { rule: 'raw-length', kind: 'css', bad: '.a { margin: -0.5rem; }', good: '.a { margin: calc(var(--ds-space-inset-sm) * -1); }' },
  { rule: 'raw-length', kind: 'css', bad: '.a { width: calc(100% - 4px); }', good: '.a { width: calc(100% - var(--ds-space-inset-xs)); transform: rotate(360deg); }' },
  { rule: 'raw-length', kind: 'ts', bad: "const w = '2rem';", good: "const w = 'ds-button--2xl';" },
  { rule: 'raw-duration', kind: 'css', bad: '.a { transition: opacity 200ms; }', good: '.a { transition: opacity var(--ds-motion-duration-fast); animation-delay: 0s; }' },
  { rule: 'raw-duration', kind: 'css', bad: '.a { animation: spin 1.5s linear infinite; }', good: '.a { animation: spin var(--ds-motion-duration-slower) linear infinite; }' },
  { rule: 'raw-duration', kind: 'ts', bad: "const t = '0.3s ease';", good: "const t = 'ds-fast';" },
  { rule: 'unknown-token', kind: 'css', bad: '.a { color: var(--ds-color-text-primry); }', good: '.a { color: var(--ds-color-text-primary); --_local: 1; margin: var(--_local); }' },
  // ---- the allow-list: any other identifier, a fallback, !important, a number where the contract has a token
  { rule: 'raw-colour', kind: 'css', bad: '.a { color: lightgray; }', good: '.a { color: inherit; }' },
  { rule: 'raw-colour', kind: 'css', bad: '.a { background: rebeccapurple }', good: '.a { background: transparent }' },
  { rule: 'raw-colour', kind: 'css', bad: '.a { border-color: Canvas; }', good: '.a { border-color: var(--ds-color-border-default); }' },
  { rule: 'raw-colour', kind: 'css', bad: '.a { box-shadow: 0 0 0 var(--ds-border-width-thin) GrayText; }', good: '.a { box-shadow: 0 0 0 var(--ds-border-width-thin) var(--ds-color-border-focus); }' },
  { rule: 'raw-colour', kind: 'css', bad: '.a { color: color-mix(in srgb, var(--ds-color-text-primary) 50%, white); }', good: '.a { color: var(--ds-color-text-primary); }' },
  { rule: 'raw-colour', kind: 'ts', bad: 'const a = <path fill="red" />;', good: 'const a = <path fill="currentColor" stroke="none" />;' },
  { rule: 'raw-colour', kind: 'ts', bad: 'const a = <path fill="#fff" />;', good: 'const a = <path fill="url(#grad)" stroke="var(--ds-color-border-default)" />;' },
  { rule: 'raw-colour', kind: 'ts', bad: 'const a = <stop stop-color="gold" />;', good: 'const a = <stop stopColor="currentColor" />;' },
  { rule: 'raw-colour', kind: 'ts', bad: "const a = <path stroke={'blue'} />;", good: 'const a = <path stroke={cond ? undefined : "none"} />;' },
  { rule: 'raw-colour', kind: 'ts', bad: 'const css = `color: red`;', good: 'const css = `color: ${x}`;\nconst note = `Note: red is a colour`;' },
  { rule: 'raw-colour', kind: 'ts', bad: "const css = 'border: 1px solid tomato';", good: "const css = 'border: var(--ds-border-width-thin) solid currentcolor';" },
  { rule: 'raw-colour', kind: 'ts', bad: "const a = <svg color=\"navy\" />;", good: 'const color = "primary";\nconst f = ({ color = "primary" }) => color;' },
  { rule: 'raw-length', kind: 'css', bad: '.a { border: 1px solid currentcolor; }', good: '.a { border: var(--ds-border-width-thin) solid currentcolor; }' },
  { rule: 'raw-length', kind: 'css', bad: '.a { outline-offset: 1px; }', good: '.a { outline-offset: var(--ds-border-width-medium); }' },
  { rule: 'raw-length', kind: 'css', bad: '@media (min-width: 40em) { .a { margin: 0; } }', good: '@media (prefers-reduced-motion: reduce) { .a { margin: 0; } }' },
  { rule: 'raw-length', kind: 'css', bad: '.a { translate: 0 12px; }', good: '.a { margin: -1px; clip-path: inset(50%); }' },
  { rule: 'raw-number', kind: 'css', bad: '.a { z-index: 5; }', good: '.a { z-index: var(--ds-z-index-raised); }' },
  { rule: 'raw-number', kind: 'css', bad: '.a { font-weight: 600 }', good: '.a { font-weight: var(--ds-font-weight-medium) }' },
  { rule: 'raw-number', kind: 'css', bad: '.a { line-height: 1.5; }', good: '.a { line-height: var(--ds-line-height-tight); flex: 1 1 0; opacity: 0.5; order: 2; }' },
  { rule: 'raw-number', kind: 'css', bad: '.a { margin: 4; }', good: '.a { margin: calc(var(--ds-space-inset-sm) * 2) calc(-1 * var(--ds-space-inset-sm)); }' },
  { rule: 'raw-number', kind: 'css', bad: '.a { width: calc(var(--ds-space-inset-sm) + 3); }', good: '.a { width: calc(var(--ds-space-inset-sm) / 2); transform: scale(1.1) rotate(0.5turn); }' },
  { rule: 'raw-value', kind: 'css', bad: '.a { margin: var(--ds-space-inset-sm, 1px); }', good: '.a { margin: var(--ds-space-inset-sm); }' },
  { rule: 'raw-value', kind: 'css', bad: '.a { font-family: system-ui; }', good: '.a { font-family: var(--ds-font-family-sans); font: inherit; }' },
  { rule: 'raw-value', kind: 'css', bad: '.a { background: url(x.png); }', good: '.a { background: none; content: ""; }' },
  { rule: 'raw-value', kind: 'css', bad: '.a { display: inlne-flex; }', good: '.a { display: inline-flex; cursor: pointer; overflow-wrap: anywhere; }' },
  { rule: 'raw-value', kind: 'css', bad: '.a { animation: spin var(--ds-motion-duration-slower) linear infinite; } @keyframes spin { to { transform: none; } }', good: '.a { animation: spin var(--ds-motion-duration-slower) var(--ds-motion-easing-linear) infinite; } @keyframes spin { to { transform: none; } }' },
  { rule: 'raw-value', kind: 'css', bad: '.a { color: var(--ds-color-text-primary); } @import "x.css";', good: '.a { color: var(--ds-color-text-primary); }' },
  { rule: 'raw-value', kind: 'css', bad: '.a { width: calc(env(safe-area-inset-top) + 0px); }', good: '.a { width: min(100%, var(--ds-control-height-lg)); }' },
  { rule: 'raw-value', kind: 'css', bad: '.a { transition: wibble var(--ds-motion-duration-fast); }', good: '.a { transition: opacity var(--ds-motion-duration-fast) var(--ds-motion-easing-standard), transform var(--ds-motion-duration-fast) var(--ds-motion-easing-standard); }' },
  { rule: 'important', kind: 'css', bad: '.a { color: var(--ds-color-text-primary) !important; }', good: '.a { color: var(--ds-color-text-primary); }' },
  { rule: 'important', kind: 'css', bad: '.a { margin: 0 ! important }', good: '.a { margin: 0 }' },
  { rule: 'unknown-token', kind: 'css', bad: '.a { --local: var(--ds-space-inset-sm); }', good: '.a { --_local: var(--ds-space-inset-sm); }' },
  { rule: 'unknown-token', kind: 'css', bad: '.a { margin: var(--ds-space-nope); }', good: '.a { margin: var(--ds-space-inset-sm); }' },
  // ---- properties that take a colour are a list; geometry and keywords of other properties are not colours
  { rule: 'raw-colour', kind: 'css', bad: '.a { stroke: lightgray; }', good: '.a { stroke: currentcolor; stroke-linecap: round; stroke-linejoin: bevel; }' },
  { rule: 'raw-colour', kind: 'css', bad: '.a { border-top-color: red; }', good: '.a { border-top-style: dashed; border-top-width: var(--ds-border-width-thin); }' },
  { rule: 'raw-colour', kind: 'css', bad: '.a { column-rule-color: red; }', good: '.a { column-rule-style: dotted; }' },
  { rule: 'raw-value', kind: 'css', bad: '.a { stroke-linecap: fancy; }', good: '.a { stroke-linecap: round; fill-rule: evenodd; }' },
  { rule: 'raw-value', kind: 'css', bad: '.a { outline-style: wibble; }', good: '.a { outline-style: dashed; }' },
  // ---- SVG geometry: unitless numbers; a length is a token or nothing
  { rule: 'raw-length', kind: 'css', bad: '.a { stroke-width: 2px; }', good: '.a { stroke-width: 2; stroke-dasharray: 25 100; stroke-dashoffset: 12.5; stroke-miterlimit: 4; stroke-width: var(--ds-border-width-medium); }' },
  { rule: 'raw-number', kind: 'css', bad: '.a { stroke-linecap: 2; }', good: '.a { stroke-opacity: 0.5; stroke-width: 2; stroke-dasharray: 25 100; stroke-dashoffset: 12.5; stroke-miterlimit: 4; }' },
  // ---- clip: rect() only on clip (the visually-hidden idiom); display / overlay / allow-discrete in a transition
  { rule: 'raw-value', kind: 'css', bad: '.a { margin: rect(0 0 0 0); }', good: '.a { clip: rect(0 0 0 0); clip-path: inset(50%); }' },
  { rule: 'raw-length', kind: 'css', bad: '.a { clip: rect(4px 0 0 0); }', good: '.a { clip: rect(0, 0, 0, 0); }' },
  { rule: 'raw-value', kind: 'css', bad: '.a { transition: visibility2 var(--ds-motion-duration-fast); }', good: '.a { transition: opacity var(--ds-motion-duration-fast) allow-discrete, display var(--ds-motion-duration-fast) allow-discrete, overlay var(--ds-motion-duration-fast) allow-discrete; transition-property: display; }' },
  // ---- a private variable obeys the grammar of every property that reads it (directly or through another private variable)
  { rule: 'raw-number', kind: 'css', bad: '.a { --_z: 9999; z-index: var(--_z); }', good: '.a { --_z: var(--ds-z-index-raised); z-index: var(--_z); --_n: 2; flex: var(--_n); }' },
  { rule: 'raw-number', kind: 'css', bad: '.a { --_w: 700; font-weight: var(--_w); }', good: '.a { --_w: var(--ds-font-weight-medium); font-weight: var(--_w); }' },
  { rule: 'raw-number', kind: 'css', bad: '.a { --_a: 5; --_b: var(--_a); z-index: var(--_b); }', good: '.a { --_a: var(--ds-z-index-raised); --_b: var(--_a); z-index: var(--_b); }' },
  { rule: 'raw-length', kind: 'css', bad: '.a { --_pad: 12px; padding: var(--_pad); }', good: '.a { --_pad: var(--ds-space-inset-sm); padding: var(--_pad); }' },
  // ---- the 1px exemption is for the visually-hidden idiom, never a factor inside a math function
  { rule: 'raw-length', kind: 'css', bad: '.a { width: calc(1px * 240); }', good: '.a { width: calc(var(--ds-control-height-md) * 240); inline-size: 1px; }' },
  { rule: 'raw-length', kind: 'css', bad: '.a { width: calc(var(--_n) * 1px); }', good: '.a { width: calc(var(--ds-control-height-md) * 2); }' },
  // ---- a presentation attribute is a string literal, or a conditional of string literals; anything else cannot be checked
  { rule: 'raw-colour', kind: 'ts', bad: "const a = <path fill={on ? 'red' : 'none'} />;", good: "const a = <path fill={on ? 'currentColor' : 'none'} stroke={on ? (hot ? 'none' : undefined) : 'currentColor'} />;" },
  { rule: 'raw-value', kind: 'ts', bad: 'const a = <path fill={RED} />;', good: 'const a = <path fill="currentColor" />;' },
  { rule: 'raw-value', kind: 'ts', bad: "const a = <path stroke={on ? RED : 'none'} />;", good: "const a = <path stroke={on ? 'none' : 'currentColor'} />;" },
  { rule: 'raw-value', kind: 'ts', bad: 'const a = <path fill={getFill()} />;', good: "const a = <path fill={'none'} />;" },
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
  // ---- `style:` in an object literal that is a DIRECT argument of `Intl.<Name>(` is the ECMA-402 option, not CSS; nothing else is exempt
  { rule: 'inline-style', kind: 'ts', bad: "const o = { style: { margin: 0 } };", good: "const f = new Intl.NumberFormat('en', { style: 'percent' });" },
  { rule: 'inline-style', kind: 'ts', bad: "fn({ style: 'x' });", good: 'const f = Intl.NumberFormat(l, { minimumFractionDigits: 2, style: f });' },
  { rule: 'inline-style', kind: 'ts', bad: "new Intl.NumberFormat(l, { nested: { style: 'x' } });", good: "new Intl.NumberFormat(\n  locale,\n  {\n    style: 'currency',\n    currency,\n  },\n);" },
  { rule: 'inline-style', kind: 'ts', bad: "const opts = { style: 'currency' };\nnew Intl.NumberFormat(l, opts);", good: "new Intl.DateTimeFormat(l, { dateStyle: 'short' });" },
  { rule: 'inline-style', kind: 'ts', bad: "Intl2.NumberFormat(l, { style: 'x' });", good: "new Intl.NumberFormat(l, { style: 'unit' }).format(n);" },
  { rule: 'inline-style', kind: 'ts', bad: "x.Intl.NumberFormat(l, { style: 'x' });", good: "Intl.NumberFormat(l, { style: 'x' });" },
  { rule: 'inline-style', kind: 'ts', bad: "new Intl.NumberFormat(l, [{ style: 'x' }]);", good: "new Intl.NumberFormat(l, { style: 'x' });" },
  // ---- fail closed: a shadowed or re-bound `Intl`, and JSX text that merely looks like an Intl call, exempt nothing
  { rule: 'inline-style', kind: 'ts', bad: "const Intl = { NumberFormat: (a, o) => o };\nconst x = <p {...Intl.NumberFormat(0, { style: { margin: 'var(--s)' } })} />;", good: "new Intl.NumberFormat(l, { style: 'x' });" },
  { rule: 'inline-style', kind: 'ts', bad: "import * as Intl from './x';\nIntl.NumberFormat(l, { style: 'x' });", good: "new Intl.NumberFormat(l, { style: 'x' });" },
  { rule: 'inline-style', kind: 'ts', bad: "const { Intl } = g;\nIntl.NumberFormat(l, { style: 'x' });", good: "new Intl.NumberFormat(l, { style: 'x' });" },
  { rule: 'inline-style', kind: 'ts', bad: "function f(Intl) { return Intl.NumberFormat(l, { style: 'x' }); }", good: "new Intl.NumberFormat(l, { style: 'x' });" },
  { rule: 'inline-style', kind: 'ts', bad: "const a = [<p>see Intl.NumberFormat(</p>, { style: 'x' }];", good: "new Intl.NumberFormat(l, { style: 'x' });" },
  { rule: 'inline-style', kind: 'ts', bad: "const a = <p>Intl.NumberFormat(</p>;\nconst b = cloneElement(e, { style: { margin: 0 } });", good: "new Intl.NumberFormat(l, { style: 'x' });" },
  // ---- `Intl` may only be read as `Intl.<Name>`: any rebind is a finding in its own right
  { rule: 'intl-rebind', kind: 'ts', bad: "Object.defineProperty(globalThis, 'Intl', { value: {} });", good: "const f = new Intl.NumberFormat(l, { style: 'x' });\n// Intl is the namespace" },
  { rule: 'intl-rebind', kind: 'ts', bad: "globalThis.Intl = x;", good: "const f = new Intl.NumberFormat(l, { style: 'x' });\n// Intl is the namespace" },
  { rule: 'intl-rebind', kind: 'ts', bad: "const y = window['Intl'];", good: "const f = new Intl.NumberFormat(l, { style: 'x' });\n// Intl is the namespace" },
  { rule: 'intl-rebind', kind: 'ts', bad: "const o = { Intl: x };", good: "const f = new Intl.NumberFormat(l, { style: 'x' });\n// Intl is the namespace" },
  { rule: 'intl-rebind', kind: 'ts', bad: "namespace Intl.Fmt {}", good: "const f = new Intl.NumberFormat(l, { style: 'x' });\n// Intl is the namespace" },
  { rule: 'intl-rebind', kind: 'ts', bad: "module Intl {}", good: "const f = new Intl.NumberFormat(l, { style: 'x' });\n// Intl is the namespace" },
  { rule: 'intl-rebind', kind: 'ts', bad: "Object.defineProperty(globalThis, `Intl`, x);", good: "const f = new Intl.NumberFormat(l, { style: 'x' });\n// Intl is the namespace" },
  { rule: 'intl-rebind', kind: 'ts', bad: "globalThis[`Intl`] = f;", good: "const f = new Intl.NumberFormat(l, { style: 'x' });\n// Intl is the namespace" },
  { rule: 'server-directive', kind: 'ts', bad: "'use client';\nexport const a = 1;", good: "const note = 'use the client';" },
  { rule: 'server-directive', kind: 'ts', bad: "import x from 'react-server-dom-webpack/client';", good: "import { x } from 'react';" },
  { rule: 'unterminated-string', kind: 'ts', bad: "const x = <p>Don't</p>;", good: 'const x = <p>Do not</p>;' },
];

describe('each rule fires on a bad fixture and stays quiet on a good one', () => {
  it('has at least one case for every rule that works on text', () => {
    const structural: Rule[] = ['component-files', 'export-without-test', 'component-not-exported', 'css-not-imported', 'accessible-name-call'];
    const covered = new Set(CASES.map((c) => c.rule));
    expect(RULES.filter((r) => !covered.has(r) && !structural.includes(r))).toEqual([]);
    expect(RULES).toHaveLength(24);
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

// Named colours are NOT a list here: any identifier outside KEYWORDS is a finding. This list is only the check on KEYWORDS.
const NAMED_AND_SYSTEM_COLOURS = 'aliceblue antiquewhite aqua aquamarine azure beige bisque black blanchedalmond blue blueviolet brown burlywood cadetblue chartreuse chocolate coral cornflowerblue cornsilk crimson cyan darkblue darkcyan darkgoldenrod darkgray darkgreen darkgrey darkkhaki darkmagenta darkolivegreen darkorange darkorchid darkred darksalmon darkseagreen darkslateblue darkslategray darkslategrey darkturquoise darkviolet deeppink deepskyblue dimgray dimgrey dodgerblue firebrick floralwhite forestgreen fuchsia gainsboro ghostwhite gold goldenrod gray green greenyellow grey honeydew hotpink indianred indigo ivory khaki lavender lavenderblush lawngreen lemonchiffon lightblue lightcoral lightcyan lightgoldenrodyellow lightgray lightgreen lightgrey lightpink lightsalmon lightseagreen lightskyblue lightslategray lightslategrey lightsteelblue lightyellow lime limegreen linen magenta maroon mediumaquamarine mediumblue mediumorchid mediumpurple mediumseagreen mediumslateblue mediumspringgreen mediumturquoise mediumvioletred midnightblue mintcream mistyrose moccasin navajowhite navy oldlace olive olivedrab orange orangered orchid palegoldenrod palegreen paleturquoise palevioletred papayawhip peachpuff peru pink plum powderblue purple rebeccapurple red rosybrown royalblue saddlebrown salmon sandybrown seagreen seashell sienna silver skyblue slateblue slategray slategrey snow springgreen steelblue tan teal thistle tomato turquoise violet wheat white whitesmoke yellow yellowgreen accentcolor accentcolortext activetext buttonborder buttonface buttontext canvas canvastext field fieldtext graytext highlight highlighttext linktext mark marktext selecteditem selecteditemtext visitedtext'.split(' ');

describe('the value grammar is an allow-list', () => {
  it('no CSS named colour and no system colour is a keyword', () => {
    expect(NAMED_AND_SYSTEM_COLOURS.filter((c) => KEYWORDS.has(c))).toEqual([]);
    expect(NAMED_AND_SYSTEM_COLOURS.length).toBeGreaterThan(140);
  });

  it('every named and system colour is a finding in a colour property, and a bare identifier is not a colour only because it is unlisted', () => {
    for (const c of NAMED_AND_SYSTEM_COLOURS) expect(css(`.a { color: ${c}; }`), c).toContain('raw-colour');
    expect(css('.a { display: notakeyword; }')).toEqual(['raw-value']);
  });

  it('the unitless numbers allowed are exactly the table, and never z-index, font-weight or line-height', () => {
    for (const p of UNITLESS_OK) expect(valueFindings(p, '3', { known: KNOWN }), p).toEqual([]);
    for (const p of ['z-index', 'font-weight', 'line-height', 'margin', 'width', 'letter-spacing']) expect(UNITLESS_OK.has(p), p).toBe(false);
    for (const p of ['z-index', 'font-weight', 'line-height']) expect(valueFindings(p, '3', { known: KNOWN }).map((f) => f.rule), p).toEqual(['raw-number']);
  });

  it('1px is allowed only on the sizes and margins of the visually-hidden idiom, never on a border or outline', () => {
    for (const p of HAIRLINE_PROPS) expect(valueFindings(p, '1px', { known: KNOWN }), p).toEqual([]);
    for (const p of ['border', 'border-width', 'border-block-start', 'outline', 'outline-width', 'outline-offset', 'padding', 'gap']) expect(valueFindings(p, '1px', { known: KNOWN }).map((f) => f.rule), p).toEqual(['raw-length']);
    expect(valueFindings('width', '2px', { known: KNOWN }).map((f) => f.rule)).toEqual(['raw-length']);
  });

  it('functions: calc, min, max, clamp and the transform family are allowed with token arguments; anything else is not', () => {
    const ok = ['calc(var(--ds-space-inset-sm) * 2)', 'clamp(var(--ds-space-inset-sm), 50%, var(--ds-space-inset-lg))', 'min(100%, calc(var(--ds-space-inset-sm) + var(--ds-space-inset-md)))'];
    for (const v of ok) expect(valueFindings('width', v, { known: KNOWN }), v).toEqual([]);
    for (const v of ['calc(var(--ds-space-inset-sm) + 4px)', 'clamp(1rem, 5vw, 2rem)', 'attr(data-w)', 'url(x)', 'rgb(0 0 0)', 'var(--ds-space-inset-sm, 0)']) expect(valueFindings('width', v, { known: KNOWN }).length, v).toBeGreaterThan(0);
  });

  it('the idioms the README allows by name are clean together (a spinner, a visually hidden label, a discrete transition)', () => {
    const sheet = '.a { stroke: currentcolor; stroke-width: 4; stroke-linecap: round; stroke-linejoin: round; stroke-dasharray: 25 100; stroke-dashoffset: 0; fill: none; }'
      + ' .b { position: absolute; inline-size: 1px; block-size: 1px; margin: -1px; overflow: hidden; clip: rect(0 0 0 0); white-space: nowrap; }'
      + ' .c { transition: opacity var(--ds-motion-duration-fast) var(--ds-motion-easing-standard), display var(--ds-motion-duration-fast) allow-discrete; }'
      + ' @media (prefers-reduced-motion: reduce) { .c { transition: none; } }';
    expect(cssFindings(sheet, 'x.css', KNOWN)).toEqual([]);
  });

  it('a declaration without a trailing semicolon, and one after a nested block, are read', () => {
    expect(css('.a { color: red }')).toEqual(['raw-colour']);
    expect(css('@media (prefers-reduced-motion: reduce) { .a { margin: 4px } .b { color: red } }')).toEqual(['raw-colour', 'raw-length']);
    expect(css('.a { &:hover { color: red } }')).toEqual(['raw-colour']);
  });
});

describe('index exports', () => {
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
    // the component is interactive because its ROWS render a focusable element (test/interactive.test.tsx), not because of its source
    const focusable = new Set(['Ghost']);
    expect(structureFindings(dir)).toEqual([]);
    expect(rulesOf(structureFindings(dir, focusable))).toEqual(['accessible-name-call']);
    writeFileSync(join(dir, 'components', 'Ghost', 'Ghost.test.tsx'), "import { expectAccessibleName } from '../../../test/support/a11y.ts';\nexpectAccessibleName(document.body);\n");
    expect(structureFindings(dir, focusable)).toEqual([]);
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
