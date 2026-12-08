import { defineConfigWithVueTs, vueTsConfigs } from '@vue/eslint-config-typescript';
import pluginVue from 'eslint-plugin-vue';

// The official Vue flat config `flat/essential` (the rules that prevent errors; the layout rules of `strongly-recommended` are a formatter's
// job and this app has none, like web-react) plus the official TypeScript config for Vue. Two rules are raised to errors on purpose and may not be turned off in a comment (the guard test refuses the comment):
// `vue/no-v-html` (raw HTML into the page is the XSS door) and `vue/no-v-text-v-html-on-component`. 
// Constructs a text guard cannot analyse soundly are forbidden outright in app code: an object `v-bind="x"` (it can carry href, src, style or an
// event), a dynamic argument `:[name]`, and `<component :is>`. The design-system wrappers in src/ui pass the caller's attributes on and may
// use the object form; they still may not use the other two.
const NO_DYNAMIC = [
  { selector: "VAttribute[directive=true][key.argument.type='VExpressionContainer']", message: 'a dynamic directive argument is refused: name the attribute' },
  { selector: "VElement[name='component']", message: '<component :is> renders whatever the expression names: write the element or import the component' },
];
const NO_OBJECT_BIND = { selector: "VAttribute[directive=true][key.name.name='bind'][key.argument=null]", message: 'v-bind="object" is refused outside src/ui: write each attribute' };

// Navigation sinks: where the browser leaves or replaces the page. Instead of listing the shapes that reach one, ANY reference to the names that do
// (location, history, window, document, globalThis, open, setAttribute, an href/src/action property or key) is refused in app code. The one file that
// may use them is src/navigation.ts, whose wrappers take a branded SafeTarget (safeTarget/appTarget): a plain string does not type-check there.
const SINK_GLOBALS = ['window', 'location', 'history', 'globalThis', 'document', 'self', 'top', 'parent', 'opener', 'frames', 'open', 'Reflect'].map((name) => ({
  name,
  message: `'${name}' reaches a navigation sink: use navigate / openWindow / pushHistory from src/navigation.ts with a SafeTarget`,
}));
const SINK_SYNTAX = [
  { selector: "MemberExpression[property.name=/^(location|history|setAttribute|setAttributeNS|setAttributeNode|open)$/]", message: 'a navigation sink name: go through src/navigation.ts' },
  { selector: "MemberExpression[object.name=/^\\$?router$/], CallExpression[callee.name=/^(useRouter|navigateTo)$/]", message: 'a router push navigates: go through src/navigation.ts' },
  { selector: "MemberExpression[computed=true][property.value=/^(location|history|href|src|action|formAction|srcdoc|setAttribute|open)$/]", message: 'a computed key naming a navigation sink: go through src/navigation.ts' },
  { selector: "AssignmentExpression[left.property.name=/^(href|src|action|formAction|srcdoc|location)$/]", message: 'assigning a navigation property: use a template binding with linkTarget(...) or src/navigation.ts' },
  { selector: "Property[key.name=/^(href|src|action|formaction|srcdoc)$/], Property[key.value=/^(href|src|action|formaction|srcdoc)$/]", message: 'an href/src/action key (a render function prop): use a template binding with linkTarget(...)' },
];

// The brand is only worth something if nothing else can mint it, so in every src file but the validator the CLASS of ways to mint or launder a type is refused,
// not a list of instances: every type assertion (`as T`, `<T>x`, `as unknown as`, `as T` of a generic) except `as const`; overload signatures and `declare`d
// functions and variables (`function mint(s: string): SafeTarget; function mint(s: string): string`); module augmentation (`declare module`, `declare global`);
// and any MENTION of the type SafeTarget outside the validator and the wrapper file (so a helper cannot take or return it), plus a type predicate or alias of it.
const CAST_SYNTAX = [
  { selector: "TSAsExpression:not([typeAnnotation.typeName.name='const'])", message: 'a type assertion (x as T) forges or launders a type: narrow with a check; only `as const` is allowed' },
  { selector: 'TSTypeAssertion', message: 'a type assertion (<T>x) forges or launders a type: narrow with a check' },
  { selector: 'TSDeclareFunction', message: 'an overload signature or a declared function lets a body lie about its type: write one signature' },
  { selector: "VariableDeclaration[declare=true]", message: 'a declared variable has no initialiser the checker can see: declare nothing in app code' },
  { selector: 'TSModuleDeclaration', message: 'declare module / declare global / namespace changes types from outside: not in app code' },
  { selector: "TSTypePredicate TSTypeReference[typeName.name='SafeTarget']", message: 'a type predicate `x is SafeTarget` forges the brand' },
  { selector: "TSTypeAliasDeclaration:has(TSTypeReference[typeName.name='SafeTarget'])", message: 'an alias of SafeTarget hides a cast from this rule: use the name SafeTarget' },
];
// the type SafeTarget may be NAMED only by the validator and the wrapper file: any other file that takes or returns one could be handed an `any` by a caller
const NO_BRAND_QUERY = { selector: "TSTypeQuery[exprName.name=/^(safeTarget|appTarget|linkTarget|navigate|replaceWith|openWindow|pushHistory|replaceHistory)$/]", message: 'typeof on a validator or a wrapper (ReturnType<typeof safeTarget>, Parameters<typeof navigate>[0]) names the brand indirectly: call the validator inline' };
const NO_BRAND_NAME = { selector: "TSTypeReference[typeName.name='SafeTarget']", message: 'SafeTarget is named only in src/safeTarget.ts and src/navigation.ts: call safeTarget(...) / appTarget(...) / linkTarget(...) inline' };

export default defineConfigWithVueTs(
  { ignores: ['dist/**', '.e2e-out/**', '.e2e-report/**', 'node_modules/**', 'playwright-report/**', 'test-results/**'] },
  pluginVue.configs['flat/essential'],
  vueTsConfigs.recommended,
  { files: ['src/**/*.ts', 'src/**/*.vue'], ignores: ['src/navigation.ts', 'src/wiring.ts', 'src/main.ts', 'src/safeTarget.ts', 'src/env.d.ts', 'src/shims.d.ts'], rules: { 'no-restricted-globals': ['error', ...SINK_GLOBALS], 'no-restricted-syntax': ['error', ...SINK_SYNTAX, ...CAST_SYNTAX, NO_BRAND_NAME, NO_BRAND_QUERY] } },
  // the two ambient declaration files (`declare module '*.css'`, the env interface) may declare; nothing else in them is a sink
  { files: ['src/env.d.ts', 'src/shims.d.ts'], rules: { 'no-restricted-syntax': ['error', ...SINK_SYNTAX, NO_BRAND_NAME, NO_BRAND_QUERY] } },
  // exactly one global each: wiring hands over globalThis.fetch, main reads document.getElementById('root')
  { files: ['src/wiring.ts'], rules: { 'no-restricted-globals': ['error', ...SINK_GLOBALS.filter((g) => g.name !== 'globalThis')], 'no-restricted-syntax': ['error', ...SINK_SYNTAX, ...CAST_SYNTAX, NO_BRAND_NAME, NO_BRAND_QUERY] } },
  { files: ['src/main.ts'], rules: { 'no-restricted-globals': ['error', ...SINK_GLOBALS.filter((g) => g.name !== 'document')], 'no-restricted-syntax': ['error', ...SINK_SYNTAX, ...CAST_SYNTAX, NO_BRAND_NAME, NO_BRAND_QUERY] } },
  // the wrapper file touches the sinks, and still may not cast; the validator is the one place that mints the brand (one private `brand()`; the module check counts it)
  { files: ['src/navigation.ts'], rules: { 'no-restricted-syntax': ['error', ...CAST_SYNTAX] } },
  // A .vue script is not covered by the type-aware pass (the Vue plugin crashes with type information), so it may not call a sink wrapper at all: wrappers are used from
  // .ts composables, where `any` into a SafeTarget parameter is refused. A template still binds `linkTarget(...)` / `appTarget(...)`, which VALIDATE what they are given.
  { files: ['src/**/*.vue'], rules: { 'no-restricted-imports': ['error', { patterns: [{ group: ['**/navigation.ts'], message: 'a .vue file may not import the navigation wrappers: call them from a .ts composable' }] }] } },
  { files: ['**/*.vue'], rules: { 'vue/no-restricted-syntax': ['error', ...NO_DYNAMIC, NO_OBJECT_BIND, ...CAST_SYNTAX, NO_BRAND_NAME, NO_BRAND_QUERY] } },
  { files: ['src/ui/**/*.vue'], rules: { 'vue/no-restricted-syntax': ['error', ...NO_DYNAMIC, ...CAST_SYNTAX, NO_BRAND_NAME, NO_BRAND_QUERY] } },
  {
    linterOptions: { noInlineConfig: true, reportUnusedDisableDirectives: 'error' },
    rules: {
      'vue/no-v-html': 'error',
      'vue/no-v-text-v-html-on-component': 'error',
      'vue/block-lang': ['error', { script: { lang: 'ts' } }],
      '@typescript-eslint/no-unused-vars': ['error', { argsIgnorePattern: '^_' }],
      'vue/require-explicit-emits': 'error',
      'vue/no-unused-refs': 'error',
      'vue/no-useless-v-bind': 'error',
      'vue/no-template-target-blank': 'error',
      'vue/multi-word-component-names': ['error', { ignores: ['App', 'Button', 'DataView'] }],
    },
  },
);
