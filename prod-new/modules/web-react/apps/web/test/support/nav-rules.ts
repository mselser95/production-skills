// The navigation-sink rules of the React app, as plain functions over the TEXT of src files so each can be tried on a fixture. They sit BESIDE the lexer-based rules of
// rules.ts (which already cover type assertions, URL attributes, target=_blank, raw HTML and free globals) and add what those do not: the sink NAMES outside one wrapper file,
// overloads and `declare`, any mention of the SafeTarget brand outside the validator and the wrapper, indirect names of the brand (`typeof` queries), spread props onto elements
// that navigate, and the file kinds allowed under src. The same model as the Vue app: the syntactic rules are the boundary; the brand catches honest mistakes; review stops
// someone who edits the validator or this configuration.
export type Files = Readonly<Record<string, string>>;
export type Rule = (files: Files) => string[];

/** The ambient declaration files of the app, an EXACT list (not a glob): a third one could `declare module` over the validator. */
export const AMBIENT_FILES: readonly string[] = ['src/css.d.ts', 'src/env.d.ts'];

const isCode = (path: string): boolean => path.startsWith('src/') && /\.tsx?$/.test(path);
const stripComments = (text: string): string => text.replace(/\/\*[\s\S]*?\*\//g, (m) => m.replace(/[^\n]/g, ' ')).replace(/(^|[^:'"`\\])\/\/[^\n]*/g, '$1');
const lines = (text: string): string[] => text.split('\n');
const hit = (path: string, line: number, why: string): string => `${path}:${line}: ${why}`;

const NAMES = /\b(?:window|location|history|globalThis|document|Reflect|useNavigate|useRouter|navigateTo)\b|\$?\brouter\b|\.\s*location\b|\b(?:top|parent|self|opener|frames)\s*(?:\.|\[)|\bopen\s*\(|\bsetAttribute(?:NS|Node)?\b|\.\s*(?:href|src|action|formAction|srcdoc|srcDoc)\s*=(?!=)|\[\s*['"`](?:location|href|src|action|formAction|srcdoc|setAttribute)['"`]\s*\]/;
const EXEMPT: Record<string, RegExp> = { 'src/wiring.ts': /^\s*fetch: globalThis\.fetch\.bind\(globalThis\),\s*$/, 'src/main.tsx': /^const host = document\.getElementById\('root'\);\s*$/ };
const SINK_TYPE_QUERY = /\btypeof\s+(?:safeTarget|appTarget|linkTarget|navigate|replaceWith|openWindow|pushHistory|replaceHistory)\b/;
/** Intrinsic elements that load or navigate: a spread of props from outside could carry href, src, action or formAction onto them. */
const SPREAD_ON = /<(?:a|area|form|iframe|embed|object|button|input|img|video|audio|source|track|link|base)\b[^<>]*\{\s*\.\.\./;

export const RULES: Readonly<Record<string, Rule>> = {
  'navigation-sink': (f) => {
    const out: string[] = [];
    for (const [path, text] of Object.entries(f)) {
      if (!path.startsWith('src/')) continue;
      if (/\.(?:js|mjs|cjs)$/.test(path)) out.push(`${path}: a script file under src: app code is TypeScript, which the lint and the type check read`);
      if (/\.d\.ts$/.test(path) && !AMBIENT_FILES.includes(path)) out.push(`${path}: an ambient declaration file that is not on the exact list (${AMBIENT_FILES.join(', ')})`);
    }
    for (const [path, text] of Object.entries(f)) {
      if (!isCode(path) || path === 'src/safeTarget.ts') continue;
      const ambient = AMBIENT_FILES.includes(path);
      const code = stripComments(text);
      lines(code).forEach((l, i) => {
        const bad = (why: string): number => out.push(hit(path, i + 1, why));
        if (path !== 'src/navigation.ts' && NAMES.test(l) && !(EXEMPT[path]?.test(l) ?? false)) bad('a navigation sink name outside src/navigation.ts: go through navigate / openWindow / pushHistory with a SafeTarget');
        if (SINK_TYPE_QUERY.test(l)) bad('typeof on a validator or a wrapper (ReturnType<typeof safeTarget>, Parameters<typeof navigate>[0]) names the brand indirectly: call the validator inline');
        if (path !== 'src/navigation.ts' && /(?<![.\w])(?:navigate|replaceWith|openWindow|pushHistory|replaceHistory)\s*</.test(l)) bad('an explicit type argument on a wrapper: let the argument decide the type');
        if (path !== 'src/navigation.ts' && !/^\s*(?:import|export)\b/.test(l) && /(?<![.\w])(?:navigate|replaceWith|openWindow|pushHistory|replaceHistory)\b(?!\s*[(<:])/.test(l)) bad('a wrapper used as a value (a callback, an alias): call it with a checked target');
        if (!ambient && path !== 'src/navigation.ts' && /\bSafeTarget\b/.test(l)) bad('SafeTarget is named only in src/safeTarget.ts and src/navigation.ts: call safeTarget(...) / appTarget(...) / linkTarget(...) inline');
        const stmt = /^\s*(?:import\b|export\s*\{|export\s*\*)/.test(l) ? l.replace(/\b\w+\s+as\s+\w+/g, '') : l; // `import { a as b }` renames, it does not assert
        if (/\bas\s+(?!const\b)[A-Za-z_{(\[]/.test(stmt)) bad('a type assertion (x as T) forges or launders a type: narrow with a check (only `as const` is allowed)');
        if (path.endsWith('.ts') && /(?:[=(,:?]|\breturn)\s*<\s*[A-Za-z_][\w.]*(?:\[\])?\s*>\s*[\w(\[{'"`]/.test(l)) bad('a type assertion (<T>x) forges or launders a type');
        if (!ambient && /^\s*(?:export\s+)?(?:default\s+)?(?:async\s+)?function\s+\w+[^{=]*;\s*$/.test(l)) bad('an overload signature lets a body lie about its type: write one signature');
        if (!ambient && /\bdeclare\b/.test(l)) bad('declare in app code: a declared function, variable or module has no body the checker can see');
        if (/<[A-Za-z][\w.]*[^<>]*\b(?:xlinkHref|to|ping|manifest|codebase)\s*=\s*\{/.test(l)) bad('a link attribute (to, xlinkHref, ping) bound to an expression: write an in-app path literal');
      });
      if (path.endsWith('.tsx') && SPREAD_ON.test(code)) out.push(`${path}: a props spread onto an element that loads or navigates (a, form, iframe, img, button ...): name each prop`);
    }
    const html = f['index.html'];
    if (html !== undefined && /<meta\b[^>]*http-equiv\s*=\s*["']?refresh/i.test(stripComments(html))) out.push('index.html: a meta refresh navigates from the page itself: never');
    return out;
  },
  // The wrapper file: every export is a function whose first parameter is a SafeTarget, or the Navigator type.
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
  // The brand is minted in exactly one place, and the validator is the only file that may assert, overload or declare.
  'brand-mint': (f) => {
    const st = f['src/safeTarget.ts'];
    if (st === undefined) return ['src/safeTarget.ts is missing'];
    const out: string[] = [];
    if (st.split('as SafeTarget').length !== 2 || !st.includes('const brand = (value: string): SafeTarget => value as SafeTarget;')) out.push('src/safeTarget.ts: the brand must be minted in exactly ONE place, the private brand()');
    if (/^\s*(?:export\s+)?function\s+\w+[^{=]*;\s*$/m.test(stripComments(st))) out.push('src/safeTarget.ts: an overload signature');
    return out;
  },
};
