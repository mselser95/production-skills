// provenance: candidate; ttl: 2027-06-30; subject: the app's own source obeys every rule of test/support/rules.ts, and every rule is proven on a bad fixture and a good one, so a rule that stopped matching would fail here
// @vitest-environment node
import { readdirSync, readFileSync, statSync } from 'node:fs';
import { join, relative } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { ENV_NAMES, RULES, stripComments } from './support/rules.ts';
import type { Files } from './support/rules.ts';

const ROOT = fileURLToPath(new URL('..', import.meta.url));
function walk(dir: string, out: string[] = []): string[] {
  for (const name of readdirSync(dir)) {
    if (['node_modules', 'dist', '.e2e-out', '.e2e-report', 'test-results', 'playwright-report'].includes(name)) continue;
    const p = join(dir, name);
    if (statSync(p).isDirectory()) walk(p, out);
    else out.push(p);
  }
  return out;
}
const real: Files = Object.fromEntries(
  walk(ROOT)
    .map((p) => relative(ROOT, p))
    .filter((p) => /^(src|test|e2e)\//.test(p) || ['index.html', 'vite.config.ts', 'vitest.config.ts', 'eslint.config.js', '.env.example', 'package.json'].includes(p))
    .filter((p) => !/\.(json|map)$/.test(p) || p === 'package.json')
    .map((p) => [p, readFileSync(join(ROOT, p), 'utf8')]),
);
const MAIN = "const c = readConfig({ VITE_API_BASE_URL: import.meta.env.VITE_API_BASE_URL });\n";
const ENV_D = 'interface ImportMetaEnv {\n  readonly VITE_API_BASE_URL?: string | undefined;\n}\n';
const GOOD_LINT = "flat/essential vueTsConfigs.recommended { linterOptions: { noInlineConfig: true }, rules: { 'vue/no-v-html': 'error' } }";

/** For each rule: a bad fixture (files that must produce a finding) and a good one (the corrected files, which must produce none). */
const FIXTURES: Record<string, { bad: Files; good: Files }> = {
  'dangerous-html': { bad: { 'src/A.vue': '<template><div v-html="x" /></template>' }, good: { 'src/A.vue': '<template><div>{{ x }}</div></template>' } },
  'dynamic-code': { bad: { 'src/a.ts': 'const f = new Function("return 1");' }, good: { 'src/a.ts': 'const f = () => 1;' } },
  'network-api': { bad: { 'src/a.ts': 'const s = new WebSocket("wss://x");' }, good: { 'src/a.ts': 'const s = 1;' } },
  'fetch-reference': { bad: { 'src/a.ts': 'await fetch("/x");' }, good: { 'src/wiring.ts': 'fetch: globalThis.fetch.bind(globalThis),' } },
  storage: { bad: { 'src/a.ts': 'localStorage.setItem("k", "v");' }, good: { 'src/a.ts': 'const k = "v";' } },
  console: { bad: { 'src/a.ts': 'console.error(e);' }, good: { 'src/a.ts': 'report(e);' } },
  'no-skip': { bad: { 'test/x.test.ts': "it.skip('a', () => {});" }, good: { 'test/x.test.ts': "it('a', () => {});" } },
  suppression: { bad: { 'src/a.ts': '// @ts-ignore\nconst a = 1;' }, good: { 'src/a.ts': 'const a = 1;' } },
  'import-meta': { bad: { 'src/main.ts': 'const e = import.meta.env;' }, good: { 'src/main.ts': MAIN } },
  'secret-env-name': { bad: { '.env.example': 'VITE_API_TOKEN=abc' }, good: { '.env.example': 'VITE_API_BASE_URL=https://x.test' } },
  'env-names': { bad: { 'src/env.d.ts': ENV_D.replace('}', '  readonly VITE_OTHER?: string;\n}') }, good: { 'src/env.d.ts': ENV_D } },
  'bundler-config': { bad: { 'vite.config.ts': "export default { envPrefix: 'APP_' };" }, good: { 'vite.config.ts': 'export default { build: { sourcemap: false } };' } },
  'inline-style': { bad: { 'src/A.vue': '<template><p :style="{ color: c }">x</p></template>' }, good: { 'src/A.vue': '<template><p class="x">x</p></template>' } },
  'raw-css': { bad: { 'src/app.css': 'p { color: #fff; }' }, good: { 'src/app.css': 'p { color: var(--ds-color-text-primary); margin: 0; }' } },
  'blank-target': { bad: { 'src/A.vue': '<template><a href="/x" target="_blank">x</a></template>' }, good: { 'src/A.vue': '<template><a href="/x" target="_blank" rel="noopener noreferrer">x</a></template>' } },
  'url-binding': { bad: { 'src/A.vue': '<template><a :href="user.url">x</a></template>' }, good: { 'src/A.vue': '<template><a :href="appTarget(\'/accounts/{id}\', { id })">x</a><a :href="linkTarget(user.url)">y</a></template>' } },
  'navigation-sink': { bad: { 'src/a.ts': 'window.location = userInput;' }, good: { 'src/navigation.ts': 'window.location.assign(target);', 'src/a.ts': 'const kind = typeof value === "string"; const text = value.replace("a", "b"); reopen(x); isOpen(x);' } },
  'navigation-wrapper': { bad: { 'src/navigation.ts': 'export function go(u: string): void { location.assign(u); }' }, good: { 'src/navigation.ts': 'type NotAny<T> = 0 extends 1 & T ? never : T;\nexport function go<T extends SafeTarget>(target: T & NotAny<T>): void { location.assign(target); }\nexport type Navigator = Pick<Location, "assign">;' } },
  'v-bind-object': { bad: { 'src/screens/A.vue': '<template><a v-bind="attrs">x</a></template>' }, good: { 'src/ui/B.vue': '<template><a v-bind="attrs">x</a></template>' } },
  'dynamic-component': { bad: { 'src/A.vue': '<template><component :is="tag" /></template>' }, good: { 'src/A.vue': '<template><DataView /></template>' } },
  'dataview-slots': {
    bad: { 'src/A.vue': '<template><DataView :remote="r" :is-empty="() => false"><template #ready="{ value }">{{ value }}</template></DataView></template>' },
    good: { 'src/A.vue': '<template><DataView :remote="r" :is-empty="() => false"><template #loading>l</template><template #empty>e</template><template #error="i">x</template><template #ready="{ value }">{{ value }}</template></DataView></template>' },
  },
  'remote-open': { bad: { 'src/screens/S.vue': "import { openRemote } from '../openRemote.ts';" }, good: { 'src/DataView.vue': "import { openRemote } from './openRemote.ts';" } },
  'import-specifier': { bad: { 'src/a.ts': "import { Button } from '@ds-scope/ui';" }, good: { 'src/a.ts': "import '@ds-scope/ui/css/Button';" } },
  'entry-imports': { bad: { 'test/x.test.ts': "import '../src/main.ts';" }, good: { 'test/x.test.ts': "import '../src/config.ts';" } },
  'lint-config': { bad: { 'eslint.config.js': "export default { rules: { 'vue/no-v-html': 'off' } };" }, good: { 'eslint.config.js': GOOD_LINT } },
};

describe('the real tree', () => {
  it('has the files the rules read', () => {
    for (const p of ['src/main.ts', 'src/wiring.ts', 'src/env.d.ts', 'src/app.css', 'index.html', 'vite.config.ts', 'eslint.config.js', '.env.example']) expect(real[p], p).toBeTypeOf('string');
  });
  for (const [name, rule] of Object.entries(RULES)) {
    it(`obeys ${name}`, () => {
      expect(rule(real)).toEqual([]);
    });
  }
});

/** More bypasses of the same rules, each of which must be refused (found by reading the rules; every one was run). */
const MORE_BAD: Record<string, Files[]> = {
  'navigation-wrapper': [
    { 'src/navigation.ts': 'type NotAny<T> = 0 extends 1 & T ? never : T;\nexport function go(target: SafeTarget): void { location.assign(target); }' },
    { 'src/navigation.ts': 'export function go<T extends SafeTarget>(target: T & NotAny<T>): void { location.assign(target); }' },
    { 'src/navigation.ts': 'type NotAny<T> = 0 extends 1 & T ? never : T;\nexport function go<T extends SafeTarget>(target: T): void { location.assign(target); }' },
  ],
  'navigation-sink': [
    { 'src/a.ts': 'xs.forEach(navigate);' },
    { 'src/a.ts': 'const go = openWindow; go(x);' },
    { 'src/a.ts': 'navigate<any>(x);' },
    { 'src/a.ts': 'pushHistory<Anything>(x);' },
    { 'src/a.ts': 'type R = ReturnType<typeof linkTarget>; const r = x as R;' },
    { 'src/a.ts': 'type P = Parameters<typeof navigate>[0];' },
    { 'src/a.ts': 'type N = NonNullable<ReturnType<typeof safeTarget>>;' },
    { 'src/x.js': 'export const a = 1;' },
    { 'src/x.mjs': 'export const a = 1;' },
    { 'src/x.cjs': 'module.exports = 1;' },
    { 'src/extra.d.ts': "declare module './safeTarget.ts' { export const x: 1 }" },
    { 'src/a.ts': 'function mint(s: string): SafeTarget;\nfunction mint(s: string): string { return s; }' },
    { 'src/a.ts': 'export function mint(s: string): string;\nexport function mint(s: string): number;' },
    { 'src/a.ts': 'function id<T>(x: unknown): T { return x as T }\nnavigate(id(x));' },
    { 'src/a.ts': 'const t = <string>input;' },
    { 'src/a.ts': 'const t = foo(<Forged>input);' },
    { 'src/a.ts': 'declare const forged: string;' },
    { 'src/a.ts': 'declare function mint(s: string): string;' },
    { 'src/a.ts': "declare module './safeTarget.ts' { export function x(): void }" },
    { 'src/a.ts': 'declare global { interface Window { x: 1 } }' },
    { 'src/a.ts': 'function f(t: SafeTarget): void { navigate(t); }' },
    { 'src/A.vue': "<script setup lang=\"ts\">\nimport { navigate } from './navigation.ts';\n</script>" },
    { 'src/A.vue': '<script setup lang="ts">const v = JSON.parse(s) as string;</script>' },
    { 'src/a.ts': 'navigate(input as SafeTarget);' },
    { 'src/a.ts': 'navigate(input as unknown as SafeTarget);' },
    { 'src/a.ts': 'navigate(<SafeTarget>input);' },
    { 'src/a.ts': 'function isTarget(x: string): x is SafeTarget { return true; }' },
    { 'src/a.ts': 'type Forged = SafeTarget; navigate(input as Forged);' },
    { 'src/a.ts': 'navigate(JSON.parse(s) as never);' },
    { 'src/a.ts': 'navigate(JSON.parse(s) as any);' },
    { 'src/navigation.ts': 'export function go(target: SafeTarget): void { location.assign(input as SafeTarget); }' },
    { 'src/A.vue': '<template><a :href="(x as SafeTarget)">x</a></template>' },
    { 'src/a.ts': 'location.href = safeTarget(x) || x;' },
    { 'src/a.ts': 'location.href = safeTarget(x) ?? x;' },
    { 'src/a.ts': "router.push(safeTarget('/') + y);" },
    { 'src/a.ts': 'location.href = `${safeTarget(a)}${b}`;' },
    { 'src/a.ts': 'location.href = cond ? safeTarget(a) : b;' },
    { 'src/a.ts': 'location.href = (safeTarget(a) as string) + b;' },
    { 'src/A.vue': '<template><a :href="safeTarget(x) || x">x</a></template>' },
    { 'src/A.vue': '<template><a :href="safeTarget(x) ?? x">x</a></template>' },
    { 'src/A.vue': '<template><a :href="linkTarget(x) ?? x">x</a></template>' },
    { 'src/A.vue': '<template><a :href="linkTarget(x) + y">x</a></template>' },
    { 'src/A.vue': '<template><a :href="`${linkTarget(a)}${b}`">x</a></template>' },
    { 'src/A.vue': '<template><a :href="cond ? linkTarget(a) : b">x</a></template>' },
    { 'src/A.vue': '<template><a :href="(linkTarget(a) as string) + b">x</a></template>' },
    { 'src/A.vue': '<template><a :href="linkTarget(a) || linkTarget(b)">x</a></template>' },
    { 'src/a.ts': "window['location'] = x;" },
    { 'src/a.ts': "location['href'] = x;" },
    { 'src/a.ts': 'location.assign.call(location, x);' },
    { 'src/a.ts': 'location.assign.apply(location, [x]);' },
    { 'src/a.ts': 'const go = location.assign.bind(location); go(x);' },
    { 'src/a.ts': "Reflect.set(location, 'href', x);" },
    { 'src/a.ts': 'Object.assign(location, { href: x });' },
    { 'src/a.ts': "const s = el.setAttribute.bind(el); s('href', x);" },
    { 'src/a.ts': 'const l = location; l.href = x;' },
    { 'src/a.ts': 'const w = window; w.open(x);' },
    { 'src/a.ts': 'const h = history; h.pushState({}, "", x);' },
    { 'src/a.ts': 'const d = document; d.location = x;' },
    { 'src/a.ts': 'globalThis.location = x;' },
    { 'src/a.ts': "h('a', { href: x })" },
    { 'index.html': '<meta http-equiv="refresh" content="0;url=https://evil.test">' },
    { 'src/a.ts': 'location.href = next;' },
    { 'src/a.ts': 'window.location.href = next;' },
    { 'src/a.ts': 'document.location = next;' },
    { 'src/a.ts': 'top.location.hash = next;' },
    { 'src/a.ts': 'window.location.assign(next);' },
    { 'src/a.ts': 'location.replace(next + "/x");' },
    { 'src/a.ts': 'window.open(next, "_blank");' },
    { 'src/a.ts': 'globalThis.open(next);' },
    { 'src/a.ts': 'history.pushState({}, "", next);' },
    { 'src/a.ts': 'router.push(next);' },
    { 'src/a.ts': 'router.replace({ path: next });' },
    { 'src/a.ts': 'router.push({ name: "x", query: q });' },
    { 'src/a.ts': 'el.href = next;' },
    { 'src/a.ts': 'form.action = next;' },
    { 'src/a.ts': "el.setAttribute('href', next);" },
    { 'src/A.vue': '<template><a href="javascript:alert(1)">x</a></template>' },
    { 'src/A.vue': '<template><a href=" JaVa\tScRiPt:alert(1)">x</a></template>' },
    { 'src/A.vue': '<template><a href="//evil.test">x</a></template>' },
    { 'src/A.vue': '<template><form action="data:text/html,x">x</form></template>' },
    { 'src/A.vue': '<template><img src="vbscript:x" /></template>' },
    { 'src/A.vue': '<template><a :href="next">x</a></template>' },
    { 'src/A.vue': "<template><a :formaction='next'>x</a></template>" },
    { 'src/A.vue': '<template><form :action="next">x</form></template>' },
  ],
  'url-binding': [
    { 'src/A.vue': "<template><a :href='user.url'>x</a></template>" },
    { 'src/A.vue': '<template><a :href>x</a></template>' },
    { 'src/A.vue': '<template><a v-bind:href="u">x</a></template>' },
    { 'src/A.vue': '<template><a :[name]="u">x</a></template>' },
    { 'src/A.vue': '<template><img :src="u" /></template>' },
  ],
  'inline-style': [{ 'src/a.ts': 'h("p", { style: s })' }, { 'src/A.vue': '<template><p v-bind="{ style: s }">x</p></template>' }, { 'src/a.ts': 'el.style.color = c' }],
  'dangerous-html': [
    { 'src/a.ts': 'el.setHTMLUnsafe(x)' },
    { 'src/a.ts': 'document.createRange().createContextualFragment(x)' },
    { 'src/a.ts': "h('div', { ['inner' + 'HTML']: x })" },
    { 'src/a.ts': "h('div', { ['inner' + 'HTML']: x })".replace('inner', 'outer') },
    { 'src/a.ts': "el['inner' + 'HTML'] = x" },
    { 'src/a.ts': 'new DOMParser().parseFromString(x, "text/html")' },
  ],
  'dynamic-component': [{ 'src/A.vue': '<template><component :is="x" /></template>' }, { 'src/a.ts': 'resolveDynamicComponent(x)' }, { 'src/A.vue': '<template><div is="vue:foo" /></template>' }],
  'v-bind-object': [{ 'src/A.vue': '<template><p v-bind="x">y</p></template>' }, { 'src/A.vue': "<template><p v-bind='x'>y</p></template>" }],
};

describe('more bypasses are refused', () => {
  for (const [name, list] of Object.entries(MORE_BAD)) {
    list.forEach((bad, i) => {
      it(`${name} #${i + 1}`, () => {
        expect(RULES[name]?.(bad).length ?? 0).toBeGreaterThan(0);
      });
    });
  }
  it('the wrapper file may hold the sinks; checked bindings and plain code pass; literal in-app, https and mailto links are fine', () => {
    const good: Files = {
      'src/navigation.ts': 'type NotAny<T> = 0 extends 1 & T ? never : T;\nexport function navigate<T extends SafeTarget>(target: T & NotAny<T>, nav: Navigator = window.location): void { nav.assign(target); }\nexport function openWindow<T extends SafeTarget>(target: T & NotAny<T>): void { window.open(target, "_blank", "noopener"); }\nexport type Navigator = Pick<Location, "assign">;',
      'src/a.ts': 'const text = value.replace("a", "b"); const opened = isOpen(x); reopen(x); if (a === 1) go();\nconst k = [1, 2] as const;\nconst gen = <T,>(x: T): T => x;',
      'src/b.ts': "import { a as b } from './x.ts';\\nexport { b as c };",
      'src/A.vue': '<template><a href="/accounts" :href="linkTarget(x)">x</a><a href="https://docs.example.test/">d</a><a href="mailto:a@b.test">m</a><a :src="appTarget(\'/a/{id}\', { id: linkTarget(y) })">z</a></template>',
    };
    expect(RULES['navigation-sink']?.(good)).toEqual([]);
    expect(RULES['navigation-wrapper']?.(good)).toEqual([]);
    expect(RULES['url-binding']?.(good)).toEqual([]);
  });
  it('an honest appTarget binding, a literal href and an event handler pass the url and style rules', () => {
    const good: Files = { 'src/A.vue': `<template><a :href="appTarget('/a/{id}', { id })" href="/x" @click="go">x</a></template>` };
    expect(RULES['url-binding']?.(good)).toEqual([]);
    expect(RULES['inline-style']?.(good)).toEqual([]);
    expect(RULES['v-bind-object']?.(good)).toEqual([]);
  });
});

describe('every rule is proven on a fixture', () => {
  it('has a fixture for every rule and no fixture for a rule that does not exist', () => {
    expect(Object.keys(FIXTURES).sort()).toEqual(Object.keys(RULES).sort());
  });
  for (const [name, { bad, good }] of Object.entries(FIXTURES)) {
    const rule = RULES[name];
    it(`${name}: the bad fixture is refused, the good one is accepted`, () => {
      expect(rule?.(bad).length ?? 0).toBeGreaterThan(0);
      expect(rule?.(good)).toEqual([]);
    });
  }
});

describe('the index page and the configuration', () => {
  it('index.html carries one Content-Security-Policy that names no unsafe source and no inline allowance', () => {
    const html = real['index.html'] ?? '';
    const metas = [...html.matchAll(/<meta\s+http-equiv="Content-Security-Policy"\s+content="([^"]*)"/g)];
    expect(metas).toHaveLength(1);
    const policy = metas[0]?.[1] ?? '';
    expect(policy).toMatch(/default-src 'none'/);
    expect(policy).toMatch(/script-src 'self'(;|$)/);
    expect(policy).toMatch(/style-src 'self'(;|$)/);
    expect(policy).not.toMatch(/unsafe-inline|unsafe-eval|unsafe-hashes|\*|data:|blob:|https?:\/\//);
    expect(policy).toContain('connect-src \'self\' __CSP_CONNECT_ORIGIN__;');
  });
  it('the manifest runs no install script, takes every version from the catalog, and names no styling or state library', () => {
    const pkg = JSON.parse(real['package.json'] ?? '{}') as { scripts: Record<string, string>; dependencies: Record<string, string>; devDependencies: Record<string, string> };
    expect(Object.keys(pkg.scripts).filter((s) => /^(pre|post)?(install|prepare|publish)/.test(s))).toEqual([]);
    for (const v of Object.values({ ...pkg.dependencies, ...pkg.devDependencies })) expect(v).toMatch(/^(catalog:(ts6)?|workspace:\*)$/);
    expect(Object.keys({ ...pkg.dependencies, ...pkg.devDependencies }).filter((n) => /^(pinia|vuex|vue-router|axios|lodash|moment|tailwind|styled|emotion|react)/.test(n))).toEqual([]);
  });
  it('.env.example declares exactly the variables the guard allows', () => {
    const names = [...(real['.env.example'] ?? '').matchAll(/^(VITE_[A-Z0-9_]+)=/gm)].map((m) => m[1]);
    expect(names).toEqual([...ENV_NAMES]);
  });
  it('stripComments hides a commented-out hit and keeps a real one', () => {
    expect(stripComments('// v-html\nreal')).not.toContain('v-html');
    expect(stripComments('real v-html')).toContain('v-html');
  });
});
