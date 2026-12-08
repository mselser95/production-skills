// The rules behind test/guard.test.ts: plain functions over the TEXT of the app's files, so each one can be tried on a fixture.
// Trust model: a guard against MISTAKES by people and generators writing this app, not against a deliberate adversary (a string
// built from pieces gets past any text recogniser). ESLint (`vue/no-v-html` and the recommended presets) is the other layer; these
// rules cover what a linter does not know about this app: its layering, its configuration exposure, its style and link policy.
export type Files = Readonly<Record<string, string>>;
export type Rule = (files: Files) => string[];

const isSrc = (path: string): boolean => path.startsWith('src/') && (path.endsWith('.ts') || path.endsWith('.vue'));
const srcFiles = (files: Files): [string, string][] => Object.entries(files).filter(([p]) => isSrc(p));
/** Text without comments: line comments, block comments and HTML comments. Good enough for a recogniser (a `//` inside a string is cut too, which only hides text, never invents it). */
export const stripComments = (text: string): string => text.replace(/<!--[\s\S]*?-->/g, '').replace(/\/\*[\s\S]*?\*\//g, '').replace(/(^|[^:'"`\\])\/\/[^\n]*/g, '$1');
const lines = (text: string): string[] => text.split('\n');
const hit = (path: string, line: number, why: string): string => `${path}:${line}: ${why}`;

function scan(files: Files, pattern: RegExp, why: string, only: (path: string) => boolean = isSrc, raw = false): string[] {
  const out: string[] = [];
  for (const [path, text] of Object.entries(files)) {
    if (!only(path)) continue;
    lines(raw ? text : stripComments(text)).forEach((l, i) => {
      if (pattern.test(l)) out.push(hit(path, i + 1, why));
    });
  }
  return out;
}

/** The environment variables the app may read, BY NAME. `src/env.d.ts` declares exactly these. */
/** The one shape a bound href/src/action may take: a single call of linkTarget or appTarget, anchored at both ends (parentheses balanced to two levels inside). */
const CHECKED_BINDING = /^(?:linkTarget|appTarget)\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\)$/;

/** The ambient declaration files of the app, an EXACT list (not a glob): a third one could `declare module` over the validator. */
export const AMBIENT_FILES: readonly string[] = ['src/env.d.ts', 'src/shims.d.ts'];

export const ENV_NAMES = ['VITE_API_BASE_URL'] as const;

export const RULES: Readonly<Record<string, Rule>> = {
  // Raw HTML into the page is the XSS door. ESLint refuses `v-html`; this also refuses the DOM and render-function spellings.
  'dangerous-html': (f) => scan(f, /\bv-html\b|\binnerHTML\b|\bouterHTML\b|\binsertAdjacentHTML\b|\bdocument\.write(ln)?\b|\bdomProps\b|\bsrcdoc\b|\bsetHTMLUnsafe\b|\bparseHTMLUnsafe\b|\bcreateContextualFragment\b|\bDOMParser\b|\bparseFromString\b|\[[^\]]*['"`](?:inner|outer)|['"`](?:inner|outer)?HTML['"`]|\bsetHTML\b/, 'raw HTML is never rendered: write text and elements, the template escapes text (the DOM spellings, a computed innerHTML key and a string piece of the name are refused too)'),
  'dynamic-code': (f) => scan(f, /\beval\s*\(|\bnew\s+Function\b|\bFunction\s*\(|\bsetTimeout\s*\(\s*['"`]|\bsetInterval\s*\(\s*['"`]|\bimport\s*\(/, 'no code from a string, no dynamic import: the CSP forbids eval and the bundle is one static graph'),
  'network-api': (f) => scan(f, /\bXMLHttpRequest\b|\bWebSocket\b|\bEventSource\b|\bsendBeacon\b|\bnavigator\.serviceWorker\b/, 'the only network access is the api-client, wired in src/wiring.ts'),
  'fetch-reference': (f) => {
    const out: string[] = [];
    for (const [path, text] of srcFiles(f)) {
      lines(stripComments(text)).forEach((l, i) => {
        if (!/\bfetch\b/.test(l)) return;
        if (path === 'src/wiring.ts' && /globalThis\.fetch\.bind\(globalThis\)/.test(l)) return;
        out.push(hit(path, i + 1, '`fetch` may be named only as the reference `globalThis.fetch.bind(globalThis)` in src/wiring.ts'));
      });
    }
    return out;
  },
  storage: (f) => scan(f, /\blocalStorage\b|\bsessionStorage\b|\bdocument\.cookie\b|\bindexedDB\b/, 'this slice stores nothing in the browser'),
  console: (f) => scan(f, /\bconsole\s*\./, 'no console output: an error can hold anything, and nothing here may leak it'),
  suppression: (f) => [
    ...scan(f, /@ts-ignore|@ts-nocheck|eslint-disable|eslint-enable|eslint-env/, 'a check is fixed or the rule is changed in its config, never switched off in a comment', (p) => /\.(ts|vue|js)$/.test(p) && !p.startsWith('test/support/rules') && p !== 'test/guard.test.ts', true),
    // `@ts-expect-error` is a PROOF in the one file that asserts the type system refuses what it must (typecheck fails when the directive is unused); nowhere else.
    ...scan(f, /@ts-expect-error/, 'a type error is fixed, not expected: @ts-expect-error is allowed only in test/safeTarget.types.test.ts', (p) => /\.(ts|vue|js)$/.test(p) && !p.startsWith('test/support/rules') && p !== 'test/guard.test.ts' && p !== 'test/safeTarget.types.test.ts', true),
  ],
  // A test that does not run proves nothing, and a run of zero tests is red by the runner's own default.
  'no-skip': (f) => scan(f, /\b(it|test|describe|suite)\.(skip|todo|fixme|only|skipIf|runIf|fails)\b|\b(xit|xtest|xdescribe|fit|fdescribe)\s*\(|\btest\.(slow)\b|\.skip\s*\(/, 'a test is run or deleted: no skip, todo, only, fixme or conditional run', (p) => /^(test\/[^/]*\.test\.ts|e2e\/[^/]*\.spec\.ts)$/.test(p) && p !== 'test/guard.test.ts'),
  'import-meta': (f) => {
    const out: string[] = [];
    for (const [path, text] of srcFiles(f)) {
      lines(stripComments(text)).forEach((l, i) => {
        for (const m of l.matchAll(/import\.meta\.env(\.[A-Za-z0-9_]+|\[|\b)/g)) {
          const name = (m[1] ?? '').slice(1);
          if (path === 'src/main.ts' && (ENV_NAMES as readonly string[]).includes(name)) continue;
          out.push(hit(path, i + 1, 'read a build variable only BY NAME in src/main.ts: the whole environment object, a computed key or another name is refused'));
        }
        if (/\bprocess\.env\b/.test(l)) out.push(hit(path, i + 1, '`process.env` does not exist in the browser build'));
      });
    }
    return out;
  },
  'secret-env-name': (f) => {
    const out: string[] = [];
    for (const [path, text] of Object.entries(f)) {
      if (!(path.startsWith('src/') || path === '.env.example' || path.endsWith('.config.ts'))) continue;
      lines(text).forEach((l, i) => {
        for (const m of l.matchAll(/\bVITE_[A-Z0-9_]+/g)) {
          if (/SECRET|TOKEN|PASSWORD|PASSWD|PRIVATE|CREDENTIAL|API_?KEY|KEY/.test(m[0])) out.push(hit(path, i + 1, `${m[0]}: a VITE_ variable is copied into the public bundle, never name a secret that way`));
        }
      });
    }
    return out;
  },
  'env-names': (f) => {
    const declared = [...(f['src/env.d.ts'] ?? '').matchAll(/readonly\s+(VITE_[A-Z0-9_]+)\??:/g)].map((m) => m[1]);
    return JSON.stringify(declared) === JSON.stringify(ENV_NAMES) ? [] : [`src/env.d.ts: declares ${JSON.stringify(declared)}, the guard allows ${JSON.stringify(ENV_NAMES)}`];
  },
  'bundler-config': (f) => {
    const text = stripComments(f['vite.config.ts'] ?? '');
    const out: string[] = [];
    if (/\benvPrefix\b/.test(text)) out.push('vite.config.ts: `envPrefix` widens what the bundle exposes: the default VITE_ is the whole policy');
    if (/\bdefine\s*:/.test(text)) out.push('vite.config.ts: `define` inlines arbitrary values into the bundle');
    if (/sourcemap\s*:\s*(true|'|")/.test(text)) out.push('vite.config.ts: a production source map ships the sources');
    if (/\bfeatureFlags\b|__VUE_OPTIONS_API__|__VUE_PROD_DEVTOOLS__\s*:\s*true/.test(text)) out.push('vite.config.ts: no Vue feature flag may widen the bundle');
    return out;
  },
  'inline-style': (f) => {
    const out: string[] = [];
    for (const [path, text] of Object.entries(f)) {
      if (!(isSrc(path) || path === 'index.html')) continue;
      lines(stripComments(text)).forEach((l, i) => {
        if (/(^|[\s:@])(style)\s*=|:style\b|v-bind:style|\bstyle\s*:|\.style\b|setAttribute\(\s*['"]style|\bcssText\b|\badoptedStyleSheets\b|\binsertRule\b/.test(l) && !/<style[\s>]/.test(l)) out.push(hit(path, i + 1, 'no inline style: the CSP allows stylesheets from this origin only; use a class from a stylesheet'));
        if (path === 'index.html' && /<style[\s>]|\son[a-z]+\s*=/.test(l)) out.push(hit(path, i + 1, 'no inline <style> and no event-handler attribute in the page'));
        if (path === 'index.html' && /<script(?![^>]*\bsrc=)/.test(l)) out.push(hit(path, i + 1, 'no inline <script>: the CSP forbids it'));
      });
    }
    return out;
  },
  'raw-css': (f) => {
    // Every value in the app's own CSS and in every <style> block is a design token (var(--ds-...)): no colour, length or duration literal.
    const out: string[] = [];
    for (const [path, text] of Object.entries(f)) {
      let css: string;
      if (path.endsWith('.css') && path.startsWith('src/')) css = text;
      else if (path.endsWith('.vue') && path.startsWith('src/')) css = [...text.matchAll(/<style[^>]*>([\s\S]*?)<\/style>/g)].map((m) => m[1] ?? '').join('\n');
      else continue;
      lines(css.replace(/\/\*[\s\S]*?\*\//g, (m) => m.replace(/[^\n]/g, ' '))).forEach((l, i) => {
        const bare = l.replace(/var\(--ds-[a-z0-9-]+\)/g, '');
        if (/#[0-9a-fA-F]{3,8}\b|\b(rgb|rgba|hsl|hsla|hwb|lab|lch|oklab|oklch|color-mix)\(|(^|[\s:(,])-?\d*\.?\d+(px|rem|em|vh|vw|ch|pt|ms|s)\b/.test(bare)) out.push(hit(path, i + 1, 'a raw colour, length or duration: use a design token (var(--ds-...))'));
      });
    }
    return out;
  },
  'blank-target': (f) => {
    const out: string[] = [];
    for (const [path, text] of srcFiles(f)) {
      for (const m of text.matchAll(/<(a|area|form)\b[^>]*>/g)) {
        const tag = m[0];
        if (/\btarget\s*=\s*["']?_blank/.test(tag) && !(/\brel\s*=\s*["'][^"']*\bnoopener\b/.test(tag) && /\brel\s*=\s*["'][^"']*\bnoreferrer\b/.test(tag))) out.push(`${path}: a link with target="_blank" needs rel="noopener noreferrer"`);
      }
    }
    return out;
  },
  'url-binding': (f) => {
    // A bound link or source is a URL the page will follow or load: only the in-app path builder may make one. Both quote styles, the same-name
    // shorthand (`:href` with no value) and a dynamic argument are covered; `v-bind="object"` is its own rule.
    const out: string[] = [];
    for (const [path, text] of srcFiles(f)) {
      lines(stripComments(text)).forEach((l, i) => {
        if (/javascript\s*:|data\s*:text\/html/i.test(l)) out.push(hit(path, i + 1, 'a javascript: or data: URL'));
        for (const m of l.matchAll(/(?:v-bind:|:)(href|src|action|formaction|xlink:href|srcset|poster|data|ping|manifest|codebase)(?![\w-])(?:\s*=\s*(?:"([^"]*)"|'([^']*)'))?/g)) {
          const value = (m[2] ?? m[3] ?? '').trim();
          // the WHOLE value is one call of the template helper: nothing before it, nothing after it (no ||, ??, +, template literal, ?:, cast or member access)
          if (!CHECKED_BINDING.test(value)) out.push(hit(path, i + 1, `a bound ${m[1] ?? ''} must be exactly linkTarget(x) or appTarget('/literal/{x}', { x }): nothing before or after the call (\`||\`, \`??\`, \`+\`, a template literal and a conditional all give the raw input back on a refusal)`));
        }
        if (/(?:v-bind:|:)\[/.test(l)) out.push(hit(path, i + 1, 'a dynamic attribute name (:[name]) can be href or src: name the attribute'));
      });
    }
    return out;
  },
  // A navigation sink is where the browser leaves or replaces the page. Instead of listing shapes, the guard refuses ANY reference to the names that reach
  // one (`location`, `history`, `window`, `document`, `globalThis`, `open(`, `setAttribute`, `Reflect`, an href/src/action property or key) in every file
  // except src/navigation.ts, whose wrappers take a branded SafeTarget. Two lines are exempt, exactly: wiring.ts hands over `globalThis.fetch` and main.ts
  // reads `document.getElementById('root')`. A bound href/src/action must be exactly one linkTarget(...) / appTarget(...) call (url-binding, included here).
  'navigation-sink': (f) => {
    const out: string[] = [];
    const NAMES = /\b(?:window|location|history|globalThis|document|Reflect|useRouter|navigateTo)\b|\$?\brouter\b|\.\s*location\b|\b(?:top|parent|self|opener|frames)\s*(?:\.|\[)|\bopen\s*\(|\bsetAttribute(?:NS|Node)?\b|\.\s*(?:href|src|action|formAction|srcdoc)\s*=(?!=)|\[\s*['"`](?:location|href|src|action|formAction|srcdoc|setAttribute)['"`]\s*\]|\b(?:href|src|action|formaction|srcdoc)\s*:/;
    const EXEMPT: Record<string, RegExp> = { 'src/wiring.ts': /^\s*fetch: globalThis\.fetch\.bind\(globalThis\),\s*$/, 'src/main.ts': /^const host = document\.getElementById\('root'\);\s*$/ };
    for (const [path, text] of srcFiles(f)) {
      if (path === 'src/navigation.ts') continue;
      lines(stripComments(text)).forEach((l, i) => {
        if (NAMES.test(l) && !(EXEMPT[path]?.test(l) ?? false)) out.push(hit(path, i + 1, 'a navigation sink name outside src/navigation.ts: go through navigate / openWindow / pushHistory with a SafeTarget'));
      });
      // literal URLs in a template: the dangerous schemes and the protocol-relative form, in a static attribute
      for (const m of text.matchAll(/\s(href|src|action|formaction|xlink:href|poster|srcset|data|ping)\s*=\s*(?:"([^"]*)"|'([^']*)')/g)) {
        const value = (m[2] ?? m[3] ?? '').replace(/[\u0000- ]/g, '');
        if (/^(javascript|data|vbscript|blob|file):/i.test(value) || /^[\\/]{2}/.test(value)) out.push(`${path}: a literal ${m[1] ?? ''} with a dangerous scheme or a protocol-relative target`);
      }
    }
    // The brand is minted by the validator alone, so the CLASS of ways to mint or launder a type is refused in every src file but the validator: any type assertion except
    // `as const`, an overload signature, `declare`, and any MENTION of the type SafeTarget outside the validator and the wrapper file. A .vue file never imports the wrappers.
    for (const [path, text] of srcFiles(f)) {
      if (path === 'src/safeTarget.ts') continue;
      const ambient = AMBIENT_FILES.includes(path);
      lines(stripComments(text)).forEach((l, i) => {
        const bad = (why: string): number => out.push(hit(path, i + 1, why));
        const code = /^\s*(?:import\b|export\s*\{|export\s*\*)/.test(l) ? l.replace(/\b\w+\s+as\s+\w+/g, '') : l; // `import { a as b }` renames, it does not assert
        if (/\btypeof\s+(?:safeTarget|appTarget|linkTarget|navigate|replaceWith|openWindow|pushHistory|replaceHistory)\b/.test(l)) bad('typeof on a validator or a wrapper (ReturnType<typeof safeTarget>, Parameters<typeof navigate>[0]) names the brand indirectly: call the validator inline');
        if (path !== 'src/navigation.ts' && /(?<![.\w])(?:navigate|replaceWith|openWindow|pushHistory|replaceHistory)\s*</.test(l)) bad('an explicit type argument on a wrapper: let the argument decide the type');
        if (path !== 'src/navigation.ts' && !/^\s*(?:import|export)\b/.test(l) && /(?<![.\w])(?:navigate|replaceWith|openWindow|pushHistory|replaceHistory)\b(?!\s*[(<:])/.test(l)) bad('a wrapper used as a value (a callback, an alias): call it with a checked target');
        if (!ambient && path !== 'src/navigation.ts' && /\bSafeTarget\b/.test(l)) bad('SafeTarget is named only in src/safeTarget.ts and src/navigation.ts: call safeTarget(...) / appTarget(...) / linkTarget(...) inline');
        if (/\bas\s+(?!const\b)[A-Za-z_{(\[]/.test(code)) bad('a type assertion (x as T) forges or launders a type: narrow with a check (only `as const` is allowed)');
        if (!path.endsWith('.vue') && /(?:[=(,:?]|\breturn)\s*<\s*[A-Za-z_][\w.]*(?:\[\])?\s*>\s*[\w(\[{'"`]/.test(l)) bad('a type assertion (<T>x) forges or launders a type');
        if (!ambient && /^\s*(?:export\s+)?(?:default\s+)?(?:async\s+)?function\s+\w+[^{=]*;\s*$/.test(l)) bad('an overload signature lets a body lie about its type: write one signature');
        if (!ambient && /\bdeclare\b/.test(l)) bad('declare in app code: a declared function, variable or module has no body the checker can see');
        if (path.endsWith('.vue') && /\bfrom\s+['"][^'"]*navigation\.ts['"]/.test(l)) bad('a .vue file may not import the navigation wrappers: call them from a .ts composable, where the type-aware lint pass runs');
      });
    }
    // Only the two listed ambient declaration files may exist, and no script file (.js, .mjs, .cjs) may sit under src: ESLint and the type checker would not see it as TypeScript.
    for (const path of Object.keys(f)) {
      if (path.startsWith('src/') && /\.d\.ts$/.test(path) && !AMBIENT_FILES.includes(path)) out.push(`${path}: an ambient declaration file that is not on the exact list (${AMBIENT_FILES.join(', ')})`);
      if (path.startsWith('src/') && /\.(?:js|mjs|cjs)$/.test(path)) out.push(`${path}: a script file under src: app code is TypeScript or Vue, which the lint and the type check read`);
    }
    // a meta refresh navigates from the page itself
    const html = f['index.html'];
    if (html !== undefined && /<meta\b[^>]*http-equiv\s*=\s*["']?refresh/i.test(stripComments(html))) out.push('index.html: a meta refresh navigates: never');
    for (const [path, text] of srcFiles(f)) if (path.endsWith('.vue') && /<meta\b[^>]*http-equiv\s*=\s*["']?refresh/i.test(text)) out.push(`${path}: a meta refresh navigates: never`);
    return [...out, ...(RULES['url-binding']?.(f) ?? [])];
  },
  // The wrapper file: every export is a function whose first parameter is a SafeTarget (a string parameter would reopen the sinks), or the Navigator type.
  'navigation-wrapper': (f) => {
    const text = f['src/navigation.ts'];
    if (text === undefined) return [];
    const out: string[] = [];
    for (const m of text.matchAll(/^export (function|type|const|let|class|interface|default|enum|async)\b[^\n]*/gm)) {
      const line = m[0];
      if (m[1] === 'type' && /^export type Navigator\b/.test(line)) continue;
      if (m[1] !== 'function' || !/^export function \w+<T extends SafeTarget>\(target: T & NotAny<T>/.test(line)) out.push(`src/navigation.ts: \`${line.slice(0, 60)}\`: every export is a generic function taking \`target: T & NotAny<T>\` first (or the Navigator type): a plain SafeTarget parameter would accept an any`);
    }
    if (!text.includes('type NotAny<T> = 0 extends 1 & T ? never : T;')) out.push('src/navigation.ts: the NotAny type is missing: `any` would be assignable to a SafeTarget parameter');
    if (/\b(any|unknown|string)\b\s*[,)]/.test(text.replace(/\/\*[\s\S]*?\*\//g, ''))) out.push('src/navigation.ts: a parameter typed string, any or unknown reaches a sink');
    return out;
  },
  // `v-bind="object"` can carry any attribute (href, src, style, an event) and no text rule can see inside the object: refused outside src/ui (ESLint refuses it too).
  'v-bind-object': (f) => scan(f, /\bv-bind\s*=|\bv-on\s*=|\bv-bind\s*:\s*\[/, 'v-bind="object" is refused outside src/ui: write each attribute', (p) => isSrc(p) && p.endsWith('.vue') && !p.startsWith('src/ui/')),
  // `<component :is>` renders whatever the expression names: a component, or any tag name.
  'dynamic-component': (f) => scan(f, /<component\b|\bresolveDynamicComponent\b|(?:v-bind:|:)is\s*=|\bis\s*=\s*["']vue:|\bcreateVNode\s*\(\s*[a-z]/, 'no dynamic component: write the element or import the component'),
  'dataview-slots': (f) => {
    const out: string[] = [];
    for (const [path, text] of srcFiles(f)) {
      if (!path.endsWith('.vue')) continue;
      for (const m of text.matchAll(/<DataView\b[\s\S]*?<\/DataView>/g)) {
        for (const slot of ['loading', 'empty', 'error', 'ready']) {
          if (!new RegExp(`<template\\s+(#|v-slot:)${slot}\\b`).test(m[0])) out.push(`${path}: <DataView> has no #${slot} slot: a screen must write every state`);
        }
        if (!/:is-empty=|:isEmpty=/.test(m[0])) out.push(`${path}: <DataView> has no :is-empty: say explicitly that a value can be empty or cannot (() => false)`);
      }
    }
    return out;
  },
  'remote-open': (f) => {
    const out: string[] = [];
    for (const [path, text] of srcFiles(f)) {
      if (/from\s+['"][^'"]*openRemote\.ts['"]/.test(text) && path !== 'src/DataView.vue') out.push(`${path}: only src/DataView.vue may import openRemote.ts: a screen never opens the handle`);
      if (/\bSLOT\b/.test(stripComments(text)) && !['src/remote.ts', 'src/openRemote.ts'].includes(path)) out.push(`${path}: only remote.ts and openRemote.ts name SLOT`);
      if (/\bmakeRemote\b/.test(stripComments(text)) && !['src/remote.ts', 'src/useRemote.ts'].includes(path)) out.push(`${path}: only remote.ts and useRemote.ts name makeRemote`);
    }
    return out;
  },
  'import-specifier': (f) => {
    const out: string[] = [];
    const allowed = (s: string): boolean => s.startsWith('./') || s.startsWith('../') || s === 'vue' || ['@ds-scope/api-client', '@ds-scope/format', '@ds-scope/theme/css', '@ds-scope/ui/css/Button'].includes(s);
    for (const [path, text] of srcFiles(f)) {
      for (const m of text.matchAll(/(?:\bfrom\s+|\bimport\s+)['"]([^'"]+)['"]/g)) {
        const spec = m[1] ?? '';
        if (!allowed(spec)) out.push(`${path}: import of '${spec}' is not on the allow-list (the root '@ds-scope/ui' is React: this app takes the stylesheets, '@ds-scope/ui/css/<Name>')`);
      }
    }
    return out;
  },
  'entry-imports': (f) => {
    const out: string[] = [];
    for (const [path, text] of Object.entries(f)) {
      if (!path.startsWith('test/') || path === 'test/guard.test.ts') continue;
      if (/(?:from|import)\s+['"][^'"]*(src\/main|src\/wiring)\.ts['"]/.test(text)) out.push(`${path}: a test never imports the entry file or the wiring: they touch the document and the network`);
    }
    return out;
  },
  'lint-config': (f) => {
    const text = f['eslint.config.js'] ?? '';
    const out: string[] = [];
    if (!/'vue\/no-v-html':\s*'error'/.test(text)) out.push("eslint.config.js: 'vue/no-v-html' must be set to 'error'");
    if (!/noInlineConfig:\s*true/.test(text)) out.push('eslint.config.js: noInlineConfig must be true (no rule is switched off in a comment)');
    if (!/flat\/essential/.test(text) || !/vueTsConfigs\.recommended/.test(text)) out.push('eslint.config.js: the official Vue and Vue TypeScript presets are the base');
    if (/'vue\/[a-z-]+':\s*'(off|warn)'/.test(text)) out.push('eslint.config.js: no Vue rule is turned off or demoted to a warning');
    return out;
  },
};

export type RuleName = keyof typeof RULES;
