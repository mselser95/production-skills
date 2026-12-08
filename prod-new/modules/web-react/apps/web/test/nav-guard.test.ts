// provenance: candidate; ttl: 2027-06-30; subject: the navigation-sink rules hold on the real src tree and refuse, on a fixture each, every sink name, forgery form, indirect name of the brand, spread onto a navigating element and stray file kind, including the forgeries found in five review rounds of the Vue app
// @vitest-environment node
import { existsSync, readFileSync, readdirSync } from 'node:fs';
import { join, relative } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { AMBIENT_FILES, RULES } from './support/nav-rules.ts';
import type { Files } from './support/nav-rules.ts';

const root = fileURLToPath(new URL('..', import.meta.url));
const walk = (dir: string): string[] => (readdirSync(join(root, dir), { recursive: true, encoding: 'utf8' }) as string[]).map((f) => join(dir, f));
const real: Files = Object.fromEntries(
  [...walk('src').filter((p) => /\.\w+$/.test(p)), 'index.html'].filter((p) => existsSync(join(root, p))).map((p) => [relative('.', p), readFileSync(join(root, p), 'utf8')]),
);

/** The bad fixtures of each rule: a sink name, every forgery of the brand, and the other shapes. Each must produce at least one finding. */
const BAD: Record<string, Files[]> = {
  'navigation-sink': [
    { 'src/a.ts': 'xs.forEach(navigate);' },
    { 'src/a.ts': 'const go = openWindow; go(x);' },
    { 'src/a.ts': 'navigate<any>(x);' },
    { 'src/a.ts': 'pushHistory<Anything>(x);' },
    { 'src/a.ts': 'window.location = userInput;' },
    { 'src/a.ts': 'location.href = next;' },
    { 'src/a.ts': 'window.location.assign(next);' },
    { 'src/a.ts': 'document.location = next;' },
    { 'src/a.ts': 'window.open(next, "_blank");' },
    { 'src/a.ts': 'globalThis.open(next);' },
    { 'src/a.ts': 'history.pushState({}, "", next);' },
    { 'src/a.ts': 'router.push(next);' },
    { 'src/a.ts': "window['location'] = x;" },
    { 'src/a.ts': "location['href'] = x;" },
    { 'src/a.ts': 'location.assign.call(location, x);' },
    { 'src/a.ts': "Reflect.set(location, 'href', x);" },
    { 'src/a.ts': 'Object.assign(location, { href: x });' },
    { 'src/a.ts': "const s = el.setAttribute.bind(el); s('href', x);" },
    { 'src/a.ts': 'const l = location; l.href = x;' },
    { 'src/a.ts': 'const w = window; w.open(x);' },
    { 'src/a.ts': 'const d = document; d.location = x;' },
    { 'src/a.ts': 'el.href = next;' },
    { 'src/a.tsx': 'const A = () => <a href={next}>x</a>; el.href = next;' },
    // the forgeries of the brand, verbatim from the Vue review rounds
    { 'src/a.ts': 'navigate(input as SafeTarget);' },
    { 'src/a.ts': 'navigate(input as unknown as SafeTarget);' },
    { 'src/a.ts': 'navigate(<SafeTarget>input);' },
    { 'src/a.ts': 'function isTarget(x: string): x is SafeTarget { return true; }' },
    { 'src/a.ts': 'type Forged = SafeTarget; navigate(input as Forged);' },
    { 'src/a.ts': 'navigate(JSON.parse(s) as never);' },
    { 'src/a.ts': 'function mint(s: string): SafeTarget;\nfunction mint(s: string): string { return s; }' },
    { 'src/a.ts': 'export function mint(s: string): string;\nexport function mint(s: string): number;' },
    { 'src/a.ts': 'function id<T>(x: unknown): T { return x as T }\nnavigate(id(x));' },
    { 'src/a.ts': 'const t = <string>input;' },
    { 'src/a.ts': 'declare const forged: string;' },
    { 'src/a.ts': 'declare function mint(s: string): string;' },
    { 'src/a.ts': "declare module './safeTarget.ts' { export const x: 1 }" },
    { 'src/a.ts': 'declare global { interface Window { x: 1 } }' },
    { 'src/a.ts': 'function f(t: SafeTarget): void { navigate(t); }' },
    { 'src/a.ts': 'type R = ReturnType<typeof linkTarget>;' },
    { 'src/a.ts': 'type P = Parameters<typeof navigate>[0];' },
    { 'src/a.ts': 'type N = NonNullable<ReturnType<typeof safeTarget>>;' },
    { 'src/navigation.ts': 'export function go(target: SafeTarget): void { location.assign(input as SafeTarget); }' },
    { 'src/x.js': 'export const a = 1;' },
    { 'src/x.mjs': 'export const a = 1;' },
    { 'src/x.cjs': 'module.exports = 1;' },
    { 'src/extra.d.ts': "declare module './safeTarget.ts' { export const x: 1 }" },
    { 'src/A.tsx': 'export const A = (p: object) => <a {...p}>x</a>;' },
    { 'src/A.tsx': 'export const A = (p: object) => <form {...p}>x</form>;' },
    { 'src/A.tsx': 'export const A = (p: object) => <iframe\n  {...p}\n/>;' },
    { 'src/A.tsx': 'export const A = (p: { u: string }) => <Link to={p.u}>x</Link>;' },
    { 'src/A.tsx': 'export const A = (p: { u: string }) => <use xlinkHref={p.u} />;' },
    { 'index.html': '<meta http-equiv="refresh" content="0;url=https://evil.test">' },
  ],
  'navigation-wrapper': [
    { 'src/navigation.ts': 'type NotAny<T> = 0 extends 1 & T ? never : T;\nexport function go(target: SafeTarget): void { location.assign(target); }' },
    { 'src/navigation.ts': 'export function go<T extends SafeTarget>(target: T & NotAny<T>): void { location.assign(target); }' },
    { 'src/navigation.ts': 'type NotAny<T> = 0 extends 1 & T ? never : T;\nexport function go<T extends SafeTarget>(target: T): void { location.assign(target); }' },
    { 'src/navigation.ts': 'export function go(u: string): void { location.assign(u); }' },
    { 'src/navigation.ts': 'export const go = (target: SafeTarget): void => undefined;' },
    { 'src/navigation.ts': 'export function go(target: SafeTarget, next: string): void { undefined; }\nexport function two(target: SafeTarget, x: any) {}' },
  ],
  'brand-mint': [
    { 'src/safeTarget.ts': 'const brand = (value: string): SafeTarget => value as SafeTarget;\nexport const forged = (v: string): SafeTarget => v as SafeTarget;' },
    { 'src/safeTarget.ts': 'const mint = (value: string): SafeTarget => value as SafeTarget;' },
    { 'src/safeTarget.ts': 'const brand = (value: string): SafeTarget => value as SafeTarget;\nfunction f(s: string): string;\nfunction f(s: string): number { return 1; }' },
  ],
};

const GOOD: Record<string, Files> = {
  'navigation-sink': {
    'src/navigation.ts': 'type NotAny<T> = 0 extends 1 & T ? never : T;\nexport function navigate<T extends SafeTarget>(target: T & NotAny<T>, nav: Navigator = window.location): void { nav.assign(target); }\nexport function openWindow<T extends SafeTarget>(target: T & NotAny<T>): void { window.open(target, "_blank", "noopener"); }\nexport type Navigator = Pick<Location, "assign">;',
    'src/a.ts': 'const kind = typeof value === "string"; const text = value.replace("a", "b"); const opened = isOpen(x); reopen(x); if (a === 1) go();\nconst k = [1, 2] as const;',
    'src/b.ts': "import { a as b } from './x.ts';\nexport { b as c };",
    'src/main.tsx': "const host = document.getElementById('root');",
    'src/wiring.ts': 'fetch: globalThis.fetch.bind(globalThis),',
    'src/env.d.ts': 'interface ImportMetaEnv { readonly VITE_API_BASE_URL?: string }',
    'src/A.tsx': 'export const A = () => <a href="/accounts" rel="noopener">x</a>;',
  },
  'navigation-wrapper': { 'src/navigation.ts': 'type NotAny<T> = 0 extends 1 & T ? never : T;\nexport function go<T extends SafeTarget>(target: T & NotAny<T>): void { location.assign(target); }\nexport type Navigator = Pick<Location, "assign">;' },
  'brand-mint': { 'src/safeTarget.ts': 'const brand = (value: string): SafeTarget => value as SafeTarget;\nexport const ok = brand("/");' },
};

describe('the real src tree', () => {
  it('has the files the rules read', () => {
    for (const p of ['src/safeTarget.ts', 'src/navigation.ts', 'src/main.tsx', 'src/wiring.ts', 'index.html']) expect(real[p], p).toBeTypeOf('string');
    expect([...AMBIENT_FILES].sort()).toEqual(Object.keys(real).filter((p) => /\.d\.ts$/.test(p)).sort());
  });
  for (const [name, rule] of Object.entries(RULES)) {
    it(`obeys ${name}`, () => {
      expect(rule(real)).toEqual([]);
    });
  }
});

describe('every rule is proven on fixtures', () => {
  it('has bad and good fixtures for exactly the rules there are', () => {
    expect(Object.keys(BAD).sort()).toEqual(Object.keys(RULES).sort());
    expect(Object.keys(GOOD).sort()).toEqual(Object.keys(RULES).sort());
  });
  for (const [name, list] of Object.entries(BAD)) {
    list.forEach((bad, i) => {
      it(`${name}: bad fixture #${i + 1} is refused`, () => {
        expect(RULES[name]?.(bad).length ?? 0).toBeGreaterThan(0);
      });
    });
  }
  for (const [name, good] of Object.entries(GOOD)) {
    it(`${name}: the good fixture is accepted`, () => {
      expect(RULES[name]?.(good)).toEqual([]);
    });
  }
});
