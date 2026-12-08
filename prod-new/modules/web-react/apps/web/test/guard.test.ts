// provenance: candidate; ttl: 2027-06-30; subject: the source guard refuses each banned shape in src/ (a bad and a good fixture per rule) and src/ itself is clean
// @vitest-environment node
import { existsSync, readFileSync, readdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { lex } from './support/lexer.ts';
import { ADVICE, ALLOW, ALLOWED_AMBIENT, ALLOW_LIST_RULES, APP_GLOBALS, CLIENT_VALUES, ENV_NAMES, IMPORTABLE, MIN_WHY_LENGTH, REMOTE_MAKERS, REMOTE_OPENERS, RULES, URL_HELPERS, URL_LITERALS, applyAllow, whyProblem, checkCss, checkSource, importsEntryOrWiring } from './support/rules.ts';
import type { AllowEntry, Finding, Rule } from './support/rules.ts';

/** The number of entries on ALLOW in test/support/rules.ts. Pinned HERE, a second place: an entry added without bumping this (or this bumped without an entry) is RED. */
const ALLOW_COUNT = 2;

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const rel = (p: string): string[] => (readdirSync(join(root, p), { recursive: true, encoding: 'utf8' }) as string[]).filter((f) => /\.\w+$/.test(f) && !f.includes('node_modules'));

interface Fixture {
  readonly rule: Rule;
  readonly file?: string;
  readonly bad: readonly string[];
  readonly good: readonly string[];
}
const FIXTURES: readonly Fixture[] = [
  { rule: 'import-specifier', bad: ["import x from 'lodash';", "import { y } from '@ds-scope/tokens';", "import 'left-pad';", "export { z } from 'zod';", "import { createRoot } from 'react-dom/server';"], good: ["import { useState } from 'react';", "import './app.css';", "import { A } from '../a.ts';", "import { createRoot } from 'react-dom/client';", "import '@ds-scope/theme/css';"] },
  { rule: 'dynamic-import', bad: ["const m = import('./x.ts');"], good: ["import type { A } from './a.ts';"] },
  { rule: 'endpoint-import', bad: ["import { getAccount } from '@ds-scope/api-client';", "import * as c from '@ds-scope/api-client';", "import { describeError, request } from '@ds-scope/api-client';"], good: ["import type { Account } from '@ds-scope/api-client';", "import { describeError, type ApiError } from '@ds-scope/api-client';", "import { parseBase } from '@ds-scope/api-client';"] },
  { rule: 'endpoint-import', file: 'wiring.ts', bad: [], good: ["import { getAccount } from '@ds-scope/api-client';"] },
  { rule: 'import-meta', file: 'main.tsx', bad: ['go(import.meta.env);', 'const u = import.meta.url;', 'go({ ...import.meta.env });', 'const k = Object.keys(import.meta.env);', 'const { VITE_API_BASE_URL } = import.meta.env;', "go(import.meta.env['VITE_API_BASE_URL']);", 'go(import.meta.env.VITE_OTHER);', 'const m = import.meta.env.MODE;'], good: ['go({ VITE_API_BASE_URL: import.meta.env.VITE_API_BASE_URL });'] },
  { rule: 'import-meta', file: 'config.ts', bad: ['go(import.meta.env.VITE_API_BASE_URL);', 'go(import.meta.env);'], good: [] },
  { rule: 'fetch-reference', bad: ['const r = await fetch(u);', 'const f = fetch;', "const f = g['fetch'];"], good: ['const fetcher = 1;'] },
  { rule: 'fetch-reference', file: 'wiring.ts', bad: ['const r = globalThis.fetch(u);', 'const c = { fetch: globalThis.fetch.bind(globalThis), g: globalThis.fetch.bind(globalThis) };', 'const r = await fetch(u);'], good: ['const c = { fetch: globalThis.fetch.bind(globalThis) };'] },
  { rule: 'ambient-global', bad: ['const w = window.innerWidth;', 'const a = navigator.language;', 'history.pushState(1);', 'const t = document.title;', 'const e = process.env;', "const r = require('x');", 'const s = self;', 'top.location.href = u;', 'open(u);', 'new Image().src = u;', 'console.log(value);', 'setInterval(() => 1, 5);', 'const t = setTimeout(go, 5);', 'const id = crypto.randomUUID();'], good: ['const el = { title: 1 };\nconst t = el.title;', 'const history2 = [];', "declare module '*.css';", 'const c = new AbortController();\nconst u = undefined;', 'const f = (v: string) => v.length;', 'function g<T>(a: T[]) {\n  return a.length;\n}', 'const e = <p>Nothing.</p>;', 'const e = <p aria-live="polite">Nothing to show for this name.</p>;', 'type Row = Record<string, Readonly<Date>>;', 'export enum Color { Red, Green = \'g\' }', 'export enum Level { Low = 1, High = Low }', 'function f(b: number[]) {\n  outer: for (const a of b) {\n    if (a) break outer;\n  }\n}', 'export function X() { return <p>Hello, world. Done! Next step (optional) and more; then this?</p>; }', 'export function X() { return <h2>Account \u2013 details, re-try</h2>; }', 'export function X({ name, date }: { name: string; date: string }) { return <p>{name}, updated {date}</p>; }'] },
  { rule: 'ambient-global', bad: ['export function X() { return <p>{window.name}, updated</p>; }', 'enum E { A }\nconst w = open(E.A);', 'const f = () => { outer: for (;;) { open(1); } };'], good: [] },
  { rule: 'ambient-global', file: 'main.tsx', bad: ['const w = window.name;'], good: ["const h = document.getElementById('root');"] },
  { rule: 'ambient-global', file: 'wiring.ts', bad: ['const t = document.title;'], good: ['const g = globalThis;'] },
  { rule: 'remote-open', bad: ["import { openRemote } from './openRemote.ts';", "import type { Remote } from './openRemote.ts';", "import { SLOT } from './remote.ts';", "import { makeRemote } from '../remote.ts';"], good: ["import type { Remote } from './remote.ts';", "import { useRemote } from '../useRemote.ts';"] },
  { rule: 'remote-open', file: 'DataView.tsx', bad: ["import { makeRemote } from './remote.ts';"], good: ["import { openRemote } from './openRemote.ts';"] },
  { rule: 'remote-open', file: 'useRemote.ts', bad: ["import { openRemote } from './openRemote.ts';"], good: ["import { makeRemote } from './remote.ts';"] },
  { rule: 'remote-open', file: 'screens/x/DataView.tsx', bad: ["import { openRemote } from '../../openRemote.ts';"], good: [] },
  { rule: 'remote-open', file: 'screens/useRemote.ts', bad: ["import { SLOT } from '../remote.ts';", "import { makeRemote } from '../remote.ts';"], good: ["import type { Remote } from '../remote.ts';"] },
  { rule: 'remote-open', file: 'screens/openRemote.ts', bad: ["import { SLOT } from '../remote.ts';"], good: [] },
  { rule: 'arithmetic', bad: ['const a = +amount > 0;', 'const b = amount * 1;', 'const c = amount - 0;\nconst d = a / b;', 'n++;', 'total += amount;', 'const e = a + b;', 'const f = a + 1;', 'const g = a % 2;', 'const e = <p>{a - b}</p>;', 'const e = <p>{a-b}</p>;', 'const e = <p>{a / b}</p>;', 'const e = <p>{index + 1}</p>;', 'const d = a-b;'], good: ["const t = 'x' + label;", 'const e = <p aria-live="polite" className="x">Done</p>;', 'const e = <br />;', 'const n = -1;', 'const e = <p>a - b</p>;', 'const e = <p>a - b, c + d (x * y) / z % 2 ++ -- += </p>;', 'const e = <p aria-label="a - b" data-x-y="1">go</p>;'] },
  { rule: 'blank-target', bad: ['const e = <a href="#x" target="_blank">go</a>;', 'const e = <a href="#x" target={t}>go</a>;', 'const e = <a href="#x" target="_blank" rel="author">go</a>;'], good: ['const e = <a href="#x" target="_blank" rel="noopener noreferrer">go</a>;', 'const e = <a href="#x" target="_self">go</a>;', 'const e = <a href="#x">go</a>;'] },
  { rule: 'url-expression', bad: ['const e = <a href={url}>go</a>;', 'const e = <img src={u} />;', 'const e = <iframe src={`${base}/x`} />;', 'const e = <form action={a} />;', 'el.href = u;'], good: ['const e = <a href="#top">go</a>;', 'const e = <img src="logo.svg" />;', 'const e = <img src={"logo.svg"} />;', "const e = <a href={appPath('/accounts/{id}', { id })}>go</a>;", "const e = <a href={appPath('/accounts')}>go</a>;"] },
  { rule: 'url-expression', bad: ["const e = <a href={appPath('/x', p) + evil}>go</a>;", 'const e = <a href={appPath(t, {})}>go</a>;', "const e = <a href={appPath('/x').toString()}>go</a>;", 'const e = <a href={appPath}>go</a>;', "const e = <a href={appPath('x', {})}>go</a>;", 'const e = <a href={`/accounts/${id}`}>go</a>;', "const e = <img src={logo} />;"], good: [] },
  { rule: 'network-api', bad: ['const x = new XMLHttpRequest();', 'const s = new WebSocket(u);', 'const e = new EventSource(u);', 'n.sendBeacon(u, d);'], good: ['const socketCount = 1;'] },
  { rule: 'storage', bad: ["localStorage.setItem('a', 'b');", 'sessionStorage.clear();', 'const c = d.cookie;', 'const db = indexedDB;'], good: ['const stored = 1;'] },
  { rule: 'format-api', bad: ["const f = new Intl.NumberFormat('en');", 'const s = n.toLocaleString();', 'const s = n.toFixed(2);', 'const s = n.toPrecision(3);'], good: ['const s = formatMoney(a, c, o);'] },
  { rule: 'float-coercion', bad: ['const n = Number(balance);', 'const n = parseFloat(a);', 'const n = parseInt(a, 10);', 'const n = Math.round(a);'], good: ['const n = 1;'] },
  { rule: 'dynamic-code', bad: ["eval('1');", "const f = new Function('return 1');"], good: ['const evaluate = 1;'] },
  { rule: 'dangerous-html', bad: ['const e = <div dangerouslySetInnerHTML={{ __html: h }} />;', 'el.innerHTML = h;', 'el.insertAdjacentHTML(p, h);', 'const e = <iframe srcDoc={h} />;', 'const e = <iframe srcdoc={h} />;'], good: ['const e = <div>{text}</div>;'] },
  { rule: 'inline-style', bad: ["const e = <div style={{ margin: 0 }} />;", "el.style.margin = '0';", 'const o = { style: s };'], good: ["const e = <div className=\"web-region\" />;", 'const styled = 1;'] },
  { rule: 'raw-literal', bad: ["const c = '#ff0000';", "const w = '12px';", "const d = '200ms';", "const c = 'rgb(0, 0, 0)';", "const w = '100%';", 'const c = `#abc ${x}`;'], good: ["const s = 'web-region';", "const t = 'Loading the account.';", 'const w = `${n}px`;'] },
  { rule: 'url-literal', bad: ["const u = 'https://api.example.test/v1';", 'const u = `https://${h}/v1`;', "const u = 'http://localhost:8080/x';", "const u = 'wss://x.test';"], good: ["const u = 'http://localhost';", "const u = 'http://127.0.0.1';", "const u = 'http://localhost/health';", "const u = 'HTTP://LOCALHOST/x';"] },
  { rule: 'url-literal', bad: ["const u = 'http://localhost.evil.test/x';", "const u = 'http://localhost@evil.test/x';", "const e = <a href=\"https://unlisted.example.net/help\">help</a>;"], good: [] },
  { rule: 'secret-env-name', bad: ['const k = env.VITE_API_KEY;', "const k = 'VITE_CLIENT_SECRET';", 'const t = API_TOKEN;', 'const p = API_PASSWORD;'], good: ['const k = env.VITE_API_BASE_URL;', 'const monkey = 1;', "const m = 'Press the key';"] },
  { rule: 'type-assertion', bad: ['const a = b as Foo;', 'const a = <Foo>b;'.replace('<Foo>b', 'c as unknown as Foo')], good: ["const a = ['x'] as const;"] },
  { rule: 'any', bad: ['const a: any = 1;', 'type T = Array<any>;'], good: ['const company = 1;'] },
  { rule: 'default-export', bad: ['export default function A() {}', 'export default 1;'], good: ['export function A() {}'] },
  { rule: 'ts-directive', bad: ['// @ts-ignore\nconst a = 1;', '/* @ts-nocheck */', '// @ts-expect-error\nconst a: string = 1;'], good: ['// a comment about types\nconst a = 1;'] },
  { rule: 'unterminated-jsx', bad: ['const e = <div>;\nNumber(s);', 'export function A() { return <div>hello', 'const t = `abc ${x}'], good: ['const e = <div>ok</div>;', 'type P<T> = T extends string ? <U>(u: U) => U : never;\nexport const x = 1;'] },
  { rule: 'url-expression', bad: ["const e = <a href={appPath('//evil.example/{id}', { id })}>go</a>;", "const e = <a href={appPath('/x?u=http://evil.example', {})}>go</a>;", "const e = <a href={appPath('/x\\\\evil', {})}>go</a>;"], good: ["const e = <a href={appPath('/x/{id}', { id })}>go</a>;"] },
  { rule: 'unterminated-string', bad: ["const s = 'abc;", 'const s = "abc;\nconst t = 1;', "const e = <a title='abc>go</a>;"], good: ["const e = <p>Cannot load</p>;", "const e = <p>Can't load, won't, 'quoted'</p>;", "const s = 'it\\'s';"] },
];

const rulesOf = (text: string, file = 'Screen.tsx'): Rule[] => [...new Set(checkSource(file, text).map((f) => f.rule))];

describe('every rule has a bad and a good fixture, and the fixtures bite', () => {
  it('each rule except raw-css (below) is exercised, and each exercise has at least one bad fixture', () => {
    const covered = new Set(FIXTURES.filter((f) => f.bad.length > 0).map((f) => f.rule));
    expect(RULES.filter((r) => r !== 'raw-css' && !covered.has(r))).toEqual([]);
    const goods = new Set(FIXTURES.filter((f) => f.good.length > 0).map((f) => f.rule));
    expect(RULES.filter((r) => r !== 'raw-css' && !goods.has(r))).toEqual([]);
  });

  for (const fx of FIXTURES) {
    const where = fx.file ?? 'Screen.tsx';
    for (const bad of fx.bad) {
      it(`${fx.rule} refuses in ${where}: ${bad.replace(/\n/g, ' ').slice(0, 70)}`, () => {
        expect(rulesOf(bad, where)).toContain(fx.rule);
      });
    }
    for (const good of fx.good) {
      it(`${fx.rule} accepts in ${where}: ${good.replace(/\n/g, ' ').slice(0, 70)}`, () => {
        // A one-line fixture for another rule uses free names (`el`, `h`, `a`); `ambient-global` is proven by its own fixtures
        // above and by every file of src/ below, so it is set aside here, never for its own fixtures.
        expect(checkSource(where, good).filter((f) => fx.rule === 'ambient-global' || f.rule !== 'ambient-global')).toEqual([]);
      });
    }
  }

  it('raw-css refuses a raw colour, length and duration, and accepts tokens, zero and comments', () => {
    for (const bad of ['.a { color: #fff; }', '.a { padding: 12px; }', '.a { transition: color 200ms; }', '.a { color: rgb(0 0 0); }', '.a { margin: 1.5rem; }']) expect(checkCss('a.css', bad).map((f) => f.rule)).toEqual(['raw-css']);
    for (const good of ['.a { color: var(--ds-color-text-primary); }', '.a { margin: 0; }', '/* 12px and #fff in a comment */ .a { margin-block: var(--ds-space-stack-md); }', '.a12px { margin: 0; }']) expect(checkCss('a.css', good)).toEqual([]);
  });

  it('a closing JSX tag does not swallow the rest of its line (the copied lexer reads `</p>` as a tag, not a regex)', () => {
    expect(rulesOf('const e = <p>text</p>; const w = window.name; const f = fetch;')).toEqual(expect.arrayContaining(['ambient-global', 'fetch-reference']));
  });

  it('a comment and a string that merely mention a banned name are not code', () => {
    expect(checkSource('Screen.tsx', "// we never call fetch( or Number(x) here\nconst t = 'fetch( and Intl are words here';")).toEqual([]);
  });
});

const view = (src: string, file = 'Screen.tsx'): string => lex(src, file.endsWith('.tsx')).map((t) => (t.kind === 'jsxtext' ? `[${t.raw ?? ''}]` : t.kind === 'str' ? `"${t.raw ?? ''}"` : t.text)).join(' ');

describe('the lexer tokenises JSX: children are one text token, never code', () => {
  const TABLE: readonly (readonly [string, string, string])[] = [
    ['prose with every punctuation mark', 'const e = <p>Hello, world. Done! Next step (optional) and more; then this?</p>;', 'const e = < p > [Hello, world. Done! Next step (optional) and more; then this?] < / p > ;'],
    ['an expression between prose', 'const e = <p>{name}, updated {date}</p>;', 'const e = < p > { name } [, updated ] { date } < / p > ;'],
    ['nested elements', 'const e = <ul><li>a, b</li><li>c (d)</li></ul>;', 'const e = < ul > < li > [a, b] < / li > < li > [c (d)] < / li > < / ul > ;'],
    ['an attribute string containing >', 'const e = <a title="a > b" href="#x">go, now</a>;', 'const e = < a title = "a > b" href = "#x" > [go, now] < / a > ;'],
    ['a > inside an expression', 'const e = <p>{a > b ? <b/> : null}</p>;', 'const e = < p > { a > b ? < b / > : null } < / p > ;'],
    ['a generic arrow in a .tsx', 'const id = <T,>(x: T) => x;', 'const id = < T , > ( x : T ) => x ;'],
    ['a generic with extends in a .tsx', 'const id = <T extends string>(x: T) => x;', 'const id = < T extends string > ( x : T ) => x ;'],
    ['a comparison chain in a .tsx', 'const ok = a < b && c > d;', 'const ok = a < b && c > d ;'],
    ['a comparison after a call in a .tsx', 'const ok = f(a) < g(b) ? 1 : 2;', 'const ok = f ( a ) < g ( b ) ? 1 : 2 ;'],
    ['a generic type argument in a .tsx', 'const [s] = useState<string>(x);', 'const [ s ] = useState < string > ( x ) ;'],
    ['fragments', 'const e = <><i>x, y</i>, z</>;', 'const e = < > < i > [x, y] < / i > [, z] < / > ;'],
    ['an entity', 'const e = <p>fish &amp; chips; (ok)</p>;', 'const e = < p > [fish &amp; chips; (ok)] < / p > ;'],
    ['a comment child', 'const e = <p>{/* note, here */}a, b</p>;', 'const e = < p > { } [a, b] < / p > ;'],
    ['a self-closing child between texts', 'const e = <p>one, <br />two (2)</p>;', 'const e = < p > [one, ] < br / > [two (2)] < / p > ;'],
    ['an apostrophe in text', "const e = <p>Can't, won't</p>;", 'const e = < p > [Can\'t, won\'t] < / p > ;'],
    ['a short-circuit child', 'const e = <p>{ok && <b>Yes, done</b>}</p>;', 'const e = < p > { ok && < b > [Yes, done] < / b > } < / p > ;'],
    ['an arrow returning an element', 'const e = xs.map((x) => <li key={x}>{x}, ok</li>);', 'const e = xs . map ( ( x ) => < li key = { x } > { x } [, ok] < / li > ) ;'],
    ['a return statement', 'function F() { return <p>Hi, (x)</p>; }', 'function F ( ) { return < p > [Hi, (x)] < / p > ; }'],
    ['a generic function TYPE after a colon', 'const f: <T>(x: T) => T = g;', 'const f : < T > ( x : T ) => T = g ;'],
    ['a hyphenated attribute is one name', 'const e = <p aria-live="polite" data-x-y>t, u</p>;', 'const e = < p aria-live = "polite" data-x-y > [t, u] < / p > ;'],
    ['a division in an expression is not a regex or a tag', 'const e = <p>{a / b}, x/y</p>;', 'const e = < p > { a / b } [, x/y] < / p > ;'],
  ];
  for (const [name, src, expected] of TABLE) it(name, () => expect(view(src)).toBe(expected));

  it('a template literal, a string and a balanced brace inside an expression container do not end it', () => {
    expect(view("const e = <p>{fn({ a: '}' }, `x ${'}'} y`)}, tail</p>;").endsWith('} [, tail] < / p > ;')).toBe(true);
  });
  it('in a .ts file there is no JSX: `<` is a comparison or a generic', () => {
    expect(view('const f = <T>(y: T) => y; const g = (a: number) => a < 1;', 'x.ts')).toBe('const f = < T > ( y : T ) => y ; const g = ( a : number ) => a < 1 ;');
    expect(lex('const e = <p>Hello, world</p>;', false).some((t) => t.kind === 'jsxtext')).toBe(false);
  });
  it('a JSX text token keeps the line of its first character, and the code after it the right line', () => {
    const toks = lex('const e = <p>\n  a, b\n</p>;\nconst w = 1;');
    expect(toks.find((t) => t.kind === 'jsxtext')?.line).toBe(1);
    expect(toks.find((t) => t.text === 'w')?.line).toBe(4);
    expect(checkSource('Screen.tsx', 'const e = <p>\n  a, b\n</p>;\nconst w = window.name;').filter((f) => f.rule === 'ambient-global').map((f) => f.line)).toEqual([4]);
  });
});

describe('JSX text is not code for any rule; code in an expression and attribute text still are', () => {
  it("the reviewer's four snippets raise no finding", () => {
    for (const src of [
      'export function X(){ return <p>Hello, world. Done! Next step (optional) and more; then this?</p>; }',
      'export function X(){ return <h2>Account \u2013 details, re-try</h2>; }',
      'export function X({ name, date }: { name: string; date: string }){ return <p>{name}, updated {date}</p>; }',
      "export function X({ count }: { count: string }){ return <p>{count} item{count === '1' ? '' : 's'}, (all); done!</p>; }",
    ]) expect(checkSource('Screen.tsx', src), src).toEqual([]);
  });
  it('arithmetic: `a - b` in JSX text is clean, `{a - b}` is a finding', () => {
    expect(rulesOf('const e = <p>a - b</p>;')).toEqual([]);
    expect(rulesOf('const e = <p>{a - b}</p>;')).toContain('arithmetic');
  });
  it('rules about text keep working in attributes and strings: a raw colour or size in a class string, a style attribute', () => {
    expect(rulesOf('const e = <p className="x 12px">t</p>;')).toContain('raw-literal');
    expect(rulesOf('const e = <p className="#fff">t</p>;')).toContain('raw-literal');
    expect(rulesOf('const e = <p style={{ margin: 0 }}>t</p>;')).toContain('inline-style');
    expect(rulesOf('const e = <p title="https://x.test/y">t</p>;')).toContain('url-literal');
    expect(rulesOf('const e = <p>{fn(window.name)}</p>;')).toContain('ambient-global');
  });
  it('text that merely mentions a banned name or a literal is not code (a limit: JSX text is not scanned as a literal either)', () => {
    expect(rulesOf('const e = <p>Number(x), fetch( and Intl, 12px, #fff, https://x.test</p>;')).toEqual([]);
  });
  it('a documented limit: a parameter that shadows a global hides a real use of it elsewhere in the file', () => {
    expect(rulesOf('function f(window: number) { return window; }\nconst w = window.name;')).toEqual([]);
  });
});

// Five violations after a construct the lexer once mis-read: each must still be reported.
const PLANTED = "import { openRemote } from './openRemote.ts';\nimport { z } from 'zod';\nconst n = Number(s);\nconst r = fetch('/x');\nexport default function A() {}";
const PLANTED_RULES: readonly Rule[] = ['remote-open', 'import-specifier', 'float-coercion', 'fetch-reference', 'default-export'];

describe('a generic function type is not an element; a file the guard cannot read to the end is a finding, never silence', () => {
  const TYPE_LINES = [
    'type P<T> = T extends string ? <U>(u: U) => U : never;',
    'type B = Record<string, <T>(x: T) => T>;',
    'type C = string | (<T>(x: T) => T);',
    'type D = {\n  readonly f: <T>(x: T) => T;\n}',
    'interface I {\n  f(g: <T>(x: T) => T): void;\n}',
    'const g = cond ? <U,>(u: U) => u : null;',
    'const h = [<T>(x: T) => x];',
    'type O = { <T>(x: T): T };',
    'interface Callable {\n  <T>(x: T): T;\n}',
  ];
  for (const line of TYPE_LINES) {
    it(`the five planted violations after \`${line.replace(/\s+/g, ' ').slice(0, 50)}\` are all reported`, () => {
      const found = checkSource('screens/X.tsx', `${line}\n${PLANTED}\n`);
      expect(found.map((f) => f.rule)).toEqual(expect.arrayContaining([...PLANTED_RULES]));
      expect(found.filter((f) => f.rule === 'unterminated-jsx')).toEqual([]);
    });
  }
  it('a type statement without a semicolon ends at the next statement: JSX after it is still JSX text', () => {
    expect(view('type A = <T>(x: T) => T\nconst e = <p>hi, (there)</p>;')).toContain('[hi, (there)]');
  });
  it('after a mis-opened element, code that starts a statement is read again (the planted violations are reported) and the finding names both lines', () => {
    const found = checkSource('screens/X.tsx', `const e = <div>;\n${PLANTED}\n`);
    expect(found.map((f) => f.rule)).toEqual(expect.arrayContaining([...PLANTED_RULES, 'unterminated-jsx']));
    const f = found.find((x) => x.rule === 'unterminated-jsx');
    expect(f?.line).toBe(2);
    expect(f?.text).toContain('`<` at line 1');
  });
  it('an unrecoverable construct (an element that never closes, no statement after it) is the finding `unterminated-jsx` on the line of the opening `<`', () => {
    const found = checkSource('screens/X.tsx', 'const a = 1;\nconst e = <div>;\nNumber(s);\n');
    const f = found.filter((x) => x.rule === 'unterminated-jsx');
    expect(f).toHaveLength(1);
    expect(f[0]?.line).toBe(2);
    expect(f[0]?.text).toContain('a `<` at line 2 was read as a JSX element that never closes');
    expect(f[0]?.text).toContain('everything after it was not checked');
  });
  it('a file that ends inside JSX is the finding, with the code before it still checked', () => {
    const found = checkSource('screens/X.tsx', `${PLANTED}\nexport function B() {\n  return (\n    <section>\n      <p>unfinished\n`);
    expect(found.map((f) => f.rule)).toEqual(expect.arrayContaining([...PLANTED_RULES, 'unterminated-jsx']));
    expect(found.find((f) => f.rule === 'unterminated-jsx')?.line).toBe(8);
  });
  it('an unclosed tag or an unclosed template at the end of the file is a finding too, in a .ts file as well for the template', () => {
    expect(rulesOf('const e = <div className="a"')).toContain('unterminated-jsx');
    expect(rulesOf('const t = `abc ${x} def', 'x.ts')).toContain('unterminated-jsx');
  });
  it('a closed element, a fragment and nested containers end clean', () => {
    expect(rulesOf('export const e = <><p>{a && <b>x</b>}</p></>;\n')).not.toContain('unterminated-jsx');
  });
  it('the declared limit: `const e = <b>(note)</b>` reads `<b>(` as a generic function type, so `note` is code (a false finding, never a hidden one)', () => {
    expect(rulesOf('const e = <b>(note)</b>;')).toContain('ambient-global');
  });
});

describe('the ALLOW mechanism: one list for every rule, counted, with a reason', () => {
  const LINE = 'export const cap = (n: number): number => Math.min(n, 100);';
  const entry: AllowEntry = { file: 'pager.ts', rule: 'float-coercion', text: LINE, why: 'a page size, never money' };
  const found = (): Finding[] => checkSource('pager.ts', LINE);
  it('without an entry the line is refused, and the message says what, why and both ways forward', () => {
    const f = found();
    expect(f.map((x) => x.rule)).toEqual(['float-coercion']);
    expect(f[0]?.text).toContain('Math');
    expect(f[0]?.text).toContain(ADVICE['float-coercion'].why);
    expect(f[0]?.text).toContain('<select>');
    expect(f[0]?.text).toContain('ALLOW');
    expect(f[0]?.text).toContain('ALLOW_COUNT');
    expect(applyAllow(f, []).remaining).toHaveLength(1);
  });
  it('with an entry (file, rule, exact line text, reason) the line is accepted and the entry is used', () => {
    expect(applyAllow(found(), [entry])).toEqual({ remaining: [], stale: [], unreasoned: [] });
  });
  it('an entry that matches nothing is STALE (a changed line, another file, another rule)', () => {
    for (const e of [{ ...entry, text: 'export const cap = (n: number): number => Math.min(n, 50);' }, { ...entry, file: 'other.ts' }, { ...entry, rule: 'arithmetic' as const }]) {
      const r = applyAllow(found(), [e]);
      expect(r.stale, JSON.stringify(e)).toEqual([e]);
      expect(r.remaining).toHaveLength(1);
    }
  });
  it('an entry without a reason (empty, blank or too short) is refused', () => {
    for (const why of ['', '   ', 'ok']) expect(applyAllow(found(), [{ ...entry, why }]).unreasoned).toHaveLength(1);
    expect(whyProblem('a page size, never money')).toBeNull();
  });
  it('a reason of arbitrary characters, of fewer than three words, or of placeholders is refused', () => {
    for (const why of ['xxxxxxxxxxxx', 'xxxxxxxxxxxxxxxxxxxxxxxxx', 'abcdefghij klmnopqrstuvwxyz', 'todo', 'FIXME', 'tbd', 'n/a', 'temporary', 'todo todo todo todo todo', '1234 5678 9012 3456 7890'])
      expect(applyAllow(found(), [{ ...entry, why }]).unreasoned, why).toHaveLength(1);
    expect(applyAllow(found(), [{ ...entry, why: 'a counter that is never shown' }]).unreasoned).toEqual([]);
    expect(applyAllow(found(), [entry]).unreasoned).toEqual([]);
  });
  it('one entry covers ONE line: the same text on a second line needs its own entry', () => {
    const two = checkSource('pager.ts', `${LINE}\n${LINE}`);
    expect(applyAllow(two, [entry]).remaining).toHaveLength(1);
    expect(applyAllow(two, [entry, entry])).toEqual({ remaining: [], stale: [], unreasoned: [] });
  });
  it('it works for any rule, and several findings of one rule on one line are covered by that one entry', () => {
    const l = 'const a = b * c % d;';
    const f = checkSource('x.ts', l);
    expect(f.filter((x) => x.rule === 'arithmetic')).toHaveLength(2);
    expect(applyAllow(f.filter((x) => x.rule === 'arithmetic'), [{ file: 'x.ts', rule: 'arithmetic', text: l, why: 'a modulo on a counter' }]).remaining).toEqual([]);
  });
  it('every rule has advice: why it exists and the way forward that changes the code', () => {
    for (const r of RULES) if (r !== 'raw-css') { expect(ADVICE[r].why.length, r).toBeGreaterThan(10); expect(ADVICE[r].instead.length, r).toBeGreaterThan(5); }
  });
  it('a finding message from every rule fixture carries the ALLOW and ALLOW_COUNT way forward', () => {
    for (const fx of FIXTURES) for (const bad of fx.bad) for (const f of checkSource(fx.file ?? 'Screen.tsx', bad)) if (f.rule === fx.rule) { expect(f.text).toContain('ALLOW_COUNT'); expect(f.text).toContain('Why the rule exists'); }
  });
});

describe('the guard\'s lists are exactly these (an addition shows in two places)', () => {
  it('APP_GLOBALS: exactly these names (the one pin of the list), each with a reason', () => {
    expect(Object.keys(APP_GLOBALS).sort()).toEqual(['AbortController', 'Error', 'JSON', 'Symbol', 'encodeURIComponent', 'undefined']);
    for (const [name, why] of Object.entries(APP_GLOBALS)) expect(why.trim().length, name).toBeGreaterThanOrEqual(MIN_WHY_LENGTH);
  });
  it('URL_LITERALS (origins), URL_HELPERS, IMPORTABLE, ENV_NAMES, CLIENT_VALUES, REMOTE_MAKERS, REMOTE_OPENERS and the per-file ambient names', () => {
    expect([...URL_LITERALS]).toEqual(['http://localhost', 'http://127.0.0.1']);
    for (const o of URL_LITERALS) expect(o).toMatch(/^https?:\/\/[^/?#\s]+$/);
    expect([...URL_HELPERS]).toEqual(['appPath']);
    expect([...IMPORTABLE].sort()).toEqual(['@ds-scope/api-client', '@ds-scope/format', '@ds-scope/theme', '@ds-scope/theme/css', '@ds-scope/ui', 'react', 'react-dom', 'react-dom/client']);
    expect([...ENV_NAMES]).toEqual(['VITE_API_BASE_URL']);
    expect([...CLIENT_VALUES]).toEqual(['describeError', 'parseBase']);
    expect([...REMOTE_MAKERS]).toEqual(['useRemote.ts', 'openRemote.ts']);
    expect([...REMOTE_OPENERS]).toEqual(['DataView.tsx']);
    expect(ALLOWED_AMBIENT).toEqual({ 'main.tsx': ['document'], 'wiring.ts': ['globalThis'], 'safeTarget.ts': ['decodeURIComponent'], 'navigation.ts': ['history', 'window'] });
  });
});

describe('the allow-lists', () => {
  it('the importable specifiers are exactly react, react-dom (and its client entry) and the four workspace packages', () => {
    expect([...IMPORTABLE].sort()).toEqual(['@ds-scope/api-client', '@ds-scope/format', '@ds-scope/theme', '@ds-scope/theme/css', '@ds-scope/ui', 'react', 'react-dom', 'react-dom/client']);
  });
  it('the allow-list rules are rules, and six of them are allow-lists', () => {
    expect(ALLOW_LIST_RULES.every((r) => RULES.includes(r))).toBe(true);
    expect(ALLOW_LIST_RULES).toHaveLength(6);
  });
  it('every global on the app list is really used somewhere in src/ (an entry nobody uses is a hole)', () => {
    const all = rel('src').filter((f) => /\.tsx?$/.test(f)).map((f) => readFileSync(join(root, 'src', f), 'utf8')).join('\n');
    expect(Object.keys(APP_GLOBALS).filter((g) => !new RegExp(`\\b${g}\\b`).test(all))).toEqual([]);
  });
  it('env.d.ts declares exactly the variables on ENV_NAMES, and main.tsx reads each by name', () => {
    const dts = readFileSync(join(root, 'src', 'env.d.ts'), 'utf8').replace(/\/\/.*$/gm, '');
    const declared = [...(dts.match(/interface ImportMetaEnv \{([^}]*)\}/)?.[1] ?? '').matchAll(/readonly (\w+)\??:/g)].map((m) => m[1]).sort();
    expect(declared).toEqual([...ENV_NAMES].sort());
    const main = readFileSync(join(root, 'src', 'main.tsx'), 'utf8');
    for (const n of ENV_NAMES) expect(main).toContain(`import.meta.env.${n}`);
  });
});

describe('src/ and the files around it', () => {
  it('src/ holds no finding: every .ts and .tsx file passes checkSource and every .css file passes checkCss', () => {
    const found: string[] = [];
    const files = rel('src');
    expect(files.filter((f) => /\.(ts|tsx)$/.test(f)).length).toBeGreaterThanOrEqual(10);
    const raw: Finding[] = [];
    for (const f of files) {
      const text = readFileSync(join(root, 'src', f), 'utf8');
      if (/\.tsx?$/.test(f)) raw.push(...checkSource(f, text));
      else if (/\.css$/.test(f)) raw.push(...checkCss(f, text));
    }
    const { remaining, stale, unreasoned } = applyAllow(raw, ALLOW);
    for (const h of remaining) found.push(`${h.file}:${h.line} ${h.rule} ${h.text}`);
    for (const e of stale) found.push(`STALE ALLOW entry (its line no longer produces the finding; delete it and lower ALLOW_COUNT): ${e.file} ${e.rule} ${e.text}`);
    for (const e of unreasoned) found.push(`ALLOW entry without a reason: ${e.file} ${e.rule} ${e.text}`);
    expect(found).toEqual([]);
  });

  it('ALLOW has exactly ALLOW_COUNT entries (an entry without the bump, or the bump without an entry, is RED), each with a rule, a file in src/ and a reason', () => {
    expect(ALLOW).toHaveLength(ALLOW_COUNT);
    for (const e of ALLOW) {
      expect(RULES, e.text).toContain(e.rule);
      expect(existsSync(join(root, 'src', e.file)), e.file).toBe(true);
      expect(whyProblem(e.why), `${e.file}: ${e.text}`).toBeNull();
    }
  });

  it('src/ holds only production files: no test lives beside the code', () => {
    expect(rel('src').filter((f) => /\.(test|spec)\./.test(f))).toEqual([]);
  });

  it('a test never imports the entry file or the default wiring (the seam is a fake Source), in any quote style, with or without the extension', () => {
    const bad = rel('test').filter((f) => /\.tsx?$/.test(f)).filter((f) => f !== 'guard.test.ts').filter((f) => importsEntryOrWiring(readFileSync(join(root, 'test', f), 'utf8')));
    expect(bad).toEqual([]);
  });

  it('the entry-or-wiring matcher: bad and good fixtures', () => {
    for (const bad of ['import x from "../src/wiring.ts";', "import x from '../src/wiring';", 'import { a } from `../src/main.tsx`;', "import '../src/main.tsx';", "const m = await import('../src/wiring.ts');", "import x from 'wiring';"]) expect(importsEntryOrWiring(bad), bad).toBe(true);
    for (const good of ["import x from './wiringHelper.ts';", "import { a } from '../src/App.tsx';", "const s = 'see wiring.ts';"]) expect(importsEntryOrWiring(good), good).toBe(false);
  });

  it('index.html loads one module script and nothing inline: no inline script, no style, no event attribute, no URL', () => {
    const html = readFileSync(join(root, 'index.html'), 'utf8');
    expect([...html.matchAll(/<script\b[^>]*>/g)].map((m) => m[0])).toEqual(['<script type="module" src="/src/main.tsx">']);
    expect(html).not.toMatch(/<style|\sstyle=|\son[a-z]+=|:\/\//);
    expect(html.match(/<script\b[^>]*>([\s\S]*?)<\/script>/)?.[1]).toBe('');
  });

  it('index.html declares the page language and a title (a screen reader needs the first, a tab the second)', () => {
    const html = readFileSync(join(root, 'index.html'), 'utf8');
    expect(html).toMatch(/<html\s[^>]*\blang="[a-z]{2}(-[A-Za-z]{2,})?"/);
    expect(html).toMatch(/<title>[^<]+<\/title>/);
  });

  it('vite.config.ts exposes no extra prefix, injects no constant, and builds no source map', () => {
    const cfg = readFileSync(join(root, 'vite.config.ts'), 'utf8').replace(/\/\/.*$/gm, '');
    expect(cfg).not.toMatch(/envPrefix|define\s*:|loadEnv|process\.env/);
    expect(cfg).toMatch(/sourcemap:\s*false/);
  });

  it('package.json: the dependencies are exactly the allowed set, each a catalog or workspace entry, with no data, router or style library', () => {
    const pkg = JSON.parse(readFileSync(join(root, 'package.json'), 'utf8')) as { dependencies: Record<string, string>; devDependencies: Record<string, string>; scripts: Record<string, string> };
    expect(Object.keys(pkg.dependencies).sort()).toEqual(['@ds-scope/api-client', '@ds-scope/format', '@ds-scope/theme', '@ds-scope/ui', 'react', 'react-dom']);
    for (const v of [...Object.values(pkg.dependencies), ...Object.values(pkg.devDependencies)]) expect(['catalog:', 'workspace:*']).toContain(v);
    // the one browser test runner and its one accessibility-scan integration are allowed, as devDependencies; any other e2e runner or
    // scan package, and every library class below, is not (the scan package's name carries the runner's, so it is named here, once)
    expect(Object.keys(pkg.devDependencies).filter((d) => d !== '@playwright/test' && d !== '@axe-core/playwright' && /router|query|swr|redux|zustand|tailwind|styled|emotion|eslint|playwright|cypress|puppeteer|selenium|webdriver/.test(d))).toEqual([]);
    expect(Object.keys(pkg.dependencies).filter((d) => /playwright|cypress|puppeteer|selenium|webdriver|axe|a11y|accessib|pa11y|lighthouse/.test(d))).toEqual([]);
    expect(Object.keys(pkg.devDependencies).filter((d) => /axe|a11y|accessib|pa11y|lighthouse/.test(d))).toEqual(['@axe-core/playwright']);
    expect(Object.keys(pkg.scripts).sort()).toEqual(['build', 'dev', 'e2e', 'e2e:prepare', 'flows:check', 'test', 'typecheck']);
    expect(pkg.scripts['e2e:prepare']).toBe('pnpm --filter @ds-scope/theme run build');
    expect(pkg.scripts['flows:check']).toBe('case "${FLOWS_PROBE:-}" in -*) echo "flows:check: FLOWS_PROBE must not start with a dash" >&2; exit 2;; esac; playwright test --list --reporter=json | node e2e/support/spec-flow-coverage.ts acceptance/account-summary.yaml e2e/flows.yaml ${FLOWS_PROBE:+--probe "$FLOWS_PROBE"}');
    expect(pkg.scripts['e2e']).toBe('tsc -p e2e/tsconfig.json && playwright test');
    expect(pkg.scripts['typecheck']).toBe('tsc -p tsconfig.json');
    expect(pkg.scripts['test']).toBe('vitest run');
  });

  it('every environment file in the app is an example with no secret-looking name', () => {
    const env = existsSync(join(root, '.env.example')) ? readFileSync(join(root, '.env.example'), 'utf8') : '';
    expect(env).toMatch(/^VITE_API_BASE_URL=/m);
    expect(env.replace(/^#.*$/gm, '')).not.toMatch(/KEY|SECRET|TOKEN|PASSWORD/);
    expect(readdirSync(root).filter((f) => f.startsWith('.env') && f !== '.env.example')).toEqual([]);
  });
});

describe('JSX text that reads like code, a generic arrow with a return type, and a closing tag that does not match', () => {
  const para = (line: string): string => `export const E = (\n  <p>\n    first line of text\n    ${line}\n  </p>\n);\n`;
  const jsxFindings = (src: string): Finding[] => checkSource('screens/X.tsx', src).filter((f) => f.rule === 'unterminated-jsx');
  // Lines that start with a keyword word and are ordinary UI copy: clean. The first five are the review's non-firing lines (a mutant that reduced the pattern to the bare keywords went unseen without them).
  const PROSE_CLEAN = [
    'type your name below',
    'class of service: gold',
    'import fees may apply',
    'const is a keyword',
    'export your data',
    'import contacts from a CSV file.',
    'export default settings to a file',
    'function keys (F1 to F12) work here',
    'interface language extends to French',
    'class Gold {perks}',
    'let me know: we reply in a day',
    'function of the page: shown first',
    'type, then press enter',
  ];
  for (const line of PROSE_CLEAN) {
    it(`prose on a continuation line of a multi-line <p> is clean: ${line}`, () => {
      expect(jsxFindings(para(line))).toEqual([]);
    });
  }
  // Prose that has code punctuation still fires: the message carries the workaround.
  const PROSE_FIRES = ['type A = admin, owner or guest', 'const x = 1'];
  for (const line of PROSE_FIRES) {
    it(`a line that has the shape of code fires with its own message, on the statement line, with the workaround: ${line}`, () => {
      const f = jsxFindings(para(line));
      expect(f).toHaveLength(1);
      expect(f[0]?.line).toBe(4);
      expect(f[0]?.text).toContain('this line inside JSX text looks like a statement');
      expect(f[0]?.text).toContain('an element opened at line 2 never closed');
      expect(f[0]?.text).toContain("write it as a string expression `{'…'}`");
      expect(f[0]?.text).not.toContain('was read as a JSX element that never closes and a statement starts');
    });
  }
  it('the declared limit: a `<pre>` that holds `const x = 1` on a line of its own is reported (a false finding), and the string-expression workaround is clean', () => {
    expect(jsxFindings('export const E = (\n  <pre>\n    const x = 1\n  </pre>\n);\n')).toHaveLength(1);
    expect(jsxFindings("export const E = (\n  <pre>\n    {'const x = 1'}\n  </pre>\n);\n")).toEqual([]);
  });
  it('the string-expression workaround makes each firing example clean', () => {
    expect(jsxFindings(para("{'import contacts from a CSV file.'}"))).toEqual([]);
    expect(jsxFindings(para("{'type A = admin, owner or guest'}"))).toEqual([]);
  });
  // Real statements that an element opened by mistake swallowed still fire (and the lines after it are read as code again).
  const REAL = [
    "import x from 'y';", "import { a } from 'y';", "import { a,", "import type { A } from 'y';", "import * as a from 'y';", "import 'y';", "import a, { b } from 'y';",
    'export const a = 1;', 'export const { a } = b;', 'export function f() {}', 'export default function A() {}', 'export default class A {}', 'export async function f() {}',
    'export type A = string;', 'export interface A {}', 'export enum E { A }', 'export { a };', "export * from 'y';", 'export default { a: 1 };',
    'function f(a) {', 'function f(', 'function f<T>(a: T): T {', 'async function f() {',
    'const a = 1;', 'let a: T = 1;', 'var a = 1;', 'const { a } = b;', 'const [a] = b;',
    'type A = string;', 'type A<T> = T;', 'interface A {', 'interface A extends B {', 'interface A<T> {',
    'class A {', 'class A extends B {', 'class A implements B {',
  ];
  for (const line of REAL) {
    it(`a swallowed statement still fires, and the code after it is checked: ${line}`, () => {
      const found = checkSource('screens/X.tsx', `const e = <div>;\n${line}\n${PLANTED}\n`);
      const f = found.find((x) => x.rule === 'unterminated-jsx');
      expect(f?.line).toBe(2);
      expect(f?.text).toContain('looks like a statement');
      expect(f?.text).toContain('a `<` at line 1');
      expect(found.map((x) => x.rule)).toEqual(expect.arrayContaining([...PLANTED_RULES]));
    });
  }
  // A generic arrow function WITH a return type is not an element.
  const RETURN_TYPES = [
    'export const f = useCallback(<T>(x: T): T => x, []);',
    'export const g = rows.map(<T>(r: T): JSX.Element => <li />);',
    'export const h = <T,>(x: T): Promise<void> => go(x);',
    'export const i = cond ? <U>(u: U): { a: U } => ({ a: u }) : null;',
    'export const L = <ul>{rows.map(<T>(r: T): JSX.Element => <li />)}</ul>;',
  ];
  for (const line of RETURN_TYPES) {
    it(`a generic arrow with a return type is read as code, and a violation after it is still reported: ${line}`, () => {
      const found = checkSource('screens/X.tsx', `${line}\n${PLANTED}\n`);
      expect(found.filter((f) => f.rule === 'unterminated-jsx')).toEqual([]);
      expect(found.map((f) => f.rule)).toEqual(expect.arrayContaining([...PLANTED_RULES]));
    });
  }
  it('control: an element whose text starts with a parenthesis and has a colon is still an element (the text is not code)', () => {
    const found = checkSource('screens/X.tsx', 'export const e = <b>(note): see this, and that</b>;\n');
    expect(found.filter((f) => f.rule === 'unterminated-jsx')).toEqual([]);
    expect(rulesOf('export const e = <b>(note): see this</b>;\n')).not.toContain('ambient-global');
  });
  // A closing tag must match its opening tag.
  it('a mismatched closing tag is a finding on the closing tag, naming both lines, and the code after it is still checked', () => {
    const found = checkSource('screens/X.tsx', `export const e = (\n  <div>\n    hello\n  </dv>\n);\n${PLANTED}\n`);
    const f = found.filter((x) => x.rule === 'unterminated-jsx');
    expect(f).toHaveLength(1);
    expect(f[0]?.line).toBe(4);
    expect(f[0]?.text).toContain('closing tag `</dv>` at line 4 does not match `<div>` opened at line 2');
    expect(found.map((x) => x.rule)).toEqual(expect.arrayContaining([...PLANTED_RULES]));
  });
  for (const bad of ['<Foo.Bar>x</Foo.Baz>', '<div></>', '<><b>x</b></div>', '<div><p>a</div></p>', '<ul>{xs.map((x) => <li>{x}</lj>)}</ul>']) {
    it(`a mismatch is reported: ${bad}`, () => {
      expect(jsxFindings(`export const e = ${bad};\n`).length).toBeGreaterThan(0);
    });
  }
  for (const good of ['<div>hello</div>', '<><b>y</b></>', '<Foo.Bar x="1">x</Foo.Bar>', '<a-b>x</a-b>', '<ns:tag>x</ns:tag>', '<a\n  href="/x"\n>y</a>', '<div><p>a</p><br /><Foo x={1} /><></></div>', '<div  >x</div  >', '<ul>{xs.map((x) => <li key={x}>{x}</li>)}</ul>']) {
    it(`matched tags, fragments and self-closing elements are clean: ${good.replace(/\n/g, ' ')}`, () => {
      expect(jsxFindings(`export const e = ${good};\n`)).toEqual([]);
    });
  }
});
