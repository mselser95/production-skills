// provenance: candidate; ttl: 2027-06-30; subject: the source guard refuses each banned shape in src/ (a bad and a good fixture per rule) and src/ itself is clean
// @vitest-environment node
import { existsSync, readFileSync, readdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { ALLOW_LIST_RULES, APP_GLOBALS, ENV_NAMES, IMPORTABLE, RULES, checkCss, checkSource, importsEntryOrWiring } from './support/rules.ts';
import type { Rule } from './support/rules.ts';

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
  { rule: 'ambient-global', bad: ['const w = window.innerWidth;', 'const a = navigator.language;', 'history.pushState(1);', 'const t = document.title;', 'const e = process.env;', "const r = require('x');", 'const s = self;', 'top.location.href = u;', 'open(u);', 'new Image().src = u;', 'console.log(value);', 'setInterval(() => 1, 5);', 'const t = setTimeout(go, 5);', 'const id = crypto.randomUUID();'], good: ['const el = { title: 1 };\nconst t = el.title;', 'const history2 = [];', "declare module '*.css';", 'const c = new AbortController();\nconst u = undefined;', 'const f = (v: string) => v.length;', 'function g<T>(a: T[]) {\n  return a.length;\n}', 'const e = <p>Nothing.</p>;', 'const e = <p aria-live="polite">Nothing to show for this name.</p>;', 'type Row = Record<string, Readonly<Date>>;'] },
  { rule: 'ambient-global', file: 'main.tsx', bad: ['const w = window.name;'], good: ["const h = document.getElementById('root');"] },
  { rule: 'ambient-global', file: 'wiring.ts', bad: ['const t = document.title;'], good: ['const g = globalThis;'] },
  { rule: 'remote-open', bad: ["import { openRemote } from './openRemote.ts';", "import type { Remote } from './openRemote.ts';", "import { SLOT } from './remote.ts';", "import { makeRemote } from '../remote.ts';"], good: ["import type { Remote } from './remote.ts';", "import { useRemote } from '../useRemote.ts';"] },
  { rule: 'remote-open', file: 'DataView.tsx', bad: ["import { makeRemote } from './remote.ts';"], good: ["import { openRemote } from './openRemote.ts';"] },
  { rule: 'remote-open', file: 'useRemote.ts', bad: ["import { openRemote } from './openRemote.ts';"], good: ["import { makeRemote } from './remote.ts';"] },
  { rule: 'arithmetic', bad: ['const a = +amount > 0;', 'const b = amount * 1;', 'const c = amount - 0;\nconst d = a / b;', 'n++;', 'total += amount;', 'const e = a + b;', 'const f = a + 1;', 'const g = a % 2;'], good: ["const t = 'x' + label;", 'const e = <p aria-live="polite" className="x">Done</p>;', 'const e = <br />;', 'const n = -1;'] },
  { rule: 'arithmetic', file: 'useRemote.ts', bad: ['const a = r + 1;\nconst b = r + 1;'], good: ['const a = r + 1;'] },
  { rule: 'blank-target', bad: ['const e = <a href="#x" target="_blank">go</a>;', 'const e = <a href="#x" target={t}>go</a>;', 'const e = <a href="#x" target="_blank" rel="author">go</a>;'], good: ['const e = <a href="#x" target="_blank" rel="noopener noreferrer">go</a>;', 'const e = <a href="#x" target="_self">go</a>;', 'const e = <a href="#x">go</a>;'] },
  { rule: 'url-expression', bad: ['const e = <a href={url}>go</a>;', 'const e = <img src={u} />;', 'const e = <iframe src={`${base}/x`} />;', 'const e = <form action={a} />;', 'el.href = u;'], good: ['const e = <a href="#top">go</a>;', 'const e = <img src="logo.svg" />;', 'const e = <img src={"logo.svg"} />;'] },
  { rule: 'network-api', bad: ['const x = new XMLHttpRequest();', 'const s = new WebSocket(u);', 'const e = new EventSource(u);', 'n.sendBeacon(u, d);'], good: ['const socketCount = 1;'] },
  { rule: 'storage', bad: ["localStorage.setItem('a', 'b');", 'sessionStorage.clear();', 'const c = d.cookie;', 'const db = indexedDB;'], good: ['const stored = 1;'] },
  { rule: 'format-api', bad: ["const f = new Intl.NumberFormat('en');", 'const s = n.toLocaleString();', 'const s = n.toFixed(2);', 'const s = n.toPrecision(3);'], good: ['const s = formatMoney(a, c, o);'] },
  { rule: 'float-coercion', bad: ['const n = Number(balance);', 'const n = parseFloat(a);', 'const n = parseInt(a, 10);', 'const n = Math.round(a);'], good: ['const n = 1;'] },
  { rule: 'dynamic-code', bad: ["eval('1');", "const f = new Function('return 1');"], good: ['const evaluate = 1;'] },
  { rule: 'dangerous-html', bad: ['const e = <div dangerouslySetInnerHTML={{ __html: h }} />;', 'el.innerHTML = h;', 'el.insertAdjacentHTML(p, h);', 'const e = <iframe srcDoc={h} />;', 'const e = <iframe srcdoc={h} />;'], good: ['const e = <div>{text}</div>;'] },
  { rule: 'inline-style', bad: ["const e = <div style={{ margin: 0 }} />;", "el.style.margin = '0';", 'const o = { style: s };'], good: ["const e = <div className=\"web-region\" />;", 'const styled = 1;'] },
  { rule: 'raw-literal', bad: ["const c = '#ff0000';", "const w = '12px';", "const d = '200ms';", "const c = 'rgb(0, 0, 0)';", "const w = '100%';", 'const c = `#abc ${x}`;'], good: ["const s = 'web-region';", "const t = 'Loading the account.';", 'const w = `${n}px`;'] },
  { rule: 'url-literal', bad: ["const u = 'https://api.example.test/v1';", 'const u = `https://${h}/v1`;', "const u = 'http://localhost:8080/x';", "const u = 'wss://x.test';"], good: ["const u = 'http://localhost';", "const u = 'http://127.0.0.1';"] },
  { rule: 'secret-env-name', bad: ['const k = env.VITE_API_KEY;', "const k = 'VITE_CLIENT_SECRET';", 'const t = API_TOKEN;', 'const p = API_PASSWORD;'], good: ['const k = env.VITE_API_BASE_URL;', 'const monkey = 1;', "const m = 'Press the key';"] },
  { rule: 'type-assertion', bad: ['const a = b as Foo;', 'const a = <Foo>b;'.replace('<Foo>b', 'c as unknown as Foo')], good: ["const a = ['x'] as const;"] },
  { rule: 'any', bad: ['const a: any = 1;', 'type T = Array<any>;'], good: ['const company = 1;'] },
  { rule: 'default-export', bad: ['export default function A() {}', 'export default 1;'], good: ['export function A() {}'] },
  { rule: 'ts-directive', bad: ['// @ts-ignore\nconst a = 1;', '/* @ts-nocheck */', '// @ts-expect-error\nconst a: string = 1;'], good: ['// a comment about types\nconst a = 1;'] },
  { rule: 'unterminated-string', bad: ["const e = <p>Can't load</p>;"], good: ["const e = <p>Cannot load</p>;", "const s = 'it\\'s';"] },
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
    for (const f of files) {
      const text = readFileSync(join(root, 'src', f), 'utf8');
      const hits = /\.tsx?$/.test(f) ? checkSource(f, text) : /\.css$/.test(f) ? checkCss(f, text) : [];
      for (const h of hits) found.push(`${f}:${h.line} ${h.rule} ${h.text}`);
    }
    expect(found).toEqual([]);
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
    expect(Object.keys(pkg.devDependencies).filter((d) => /router|query|swr|redux|zustand|tailwind|styled|emotion|eslint|playwright|cypress/.test(d))).toEqual([]);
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
