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

// The brand is only worth something if it cannot be minted by a cast. Every file but the validator may not cast TO SafeTarget (`as`, `<T>x`, a type
// predicate, an alias of it) or through `any`/`unknown`/`never` (`x as unknown as SafeTarget`, `JSON.parse(s) as never`).
const CAST_SYNTAX = [
  { selector: "TSAsExpression > TSTypeReference.typeAnnotation[typeName.name='SafeTarget']", message: 'a cast to SafeTarget forges the brand: only safeTarget() / appTarget() / linkTarget() make one' },
  { selector: "TSAsExpression > TSUnionType.typeAnnotation > TSTypeReference[typeName.name='SafeTarget']", message: 'a cast to SafeTarget forges the brand' },
  { selector: "TSTypeAssertion > TSTypeReference.typeAnnotation[typeName.name='SafeTarget'], TSTypeAssertion > TSUnionType.typeAnnotation > TSTypeReference[typeName.name='SafeTarget']", message: 'a type assertion to SafeTarget forges the brand' },
  { selector: "TSTypePredicate TSTypeReference[typeName.name='SafeTarget']", message: 'a type predicate `x is SafeTarget` forges the brand' },
  { selector: "TSTypeAliasDeclaration:has(TSTypeReference[typeName.name='SafeTarget'])", message: 'an alias of SafeTarget hides a cast from this rule: use the name SafeTarget' },
  { selector: "TSAsExpression > :matches(TSAnyKeyword, TSUnknownKeyword, TSNeverKeyword).typeAnnotation", message: 'a cast through any, unknown or never launders a value: narrow it with a check' },
  { selector: "TSTypeAssertion > :matches(TSAnyKeyword, TSUnknownKeyword, TSNeverKeyword).typeAnnotation", message: 'a type assertion to any, unknown or never launders a value' },
];

export default defineConfigWithVueTs(
  { ignores: ['dist/**', '.e2e-out/**', '.e2e-report/**', 'node_modules/**', 'playwright-report/**', 'test-results/**'] },
  pluginVue.configs['flat/essential'],
  vueTsConfigs.recommended,
  { files: ['src/**/*.ts', 'src/**/*.vue'], ignores: ['src/navigation.ts', 'src/wiring.ts', 'src/main.ts', 'src/safeTarget.ts'], rules: { 'no-restricted-globals': ['error', ...SINK_GLOBALS], 'no-restricted-syntax': ['error', ...SINK_SYNTAX, ...CAST_SYNTAX] } },
  // exactly one global each: wiring hands over globalThis.fetch, main reads document.getElementById('root')
  { files: ['src/wiring.ts'], rules: { 'no-restricted-globals': ['error', ...SINK_GLOBALS.filter((g) => g.name !== 'globalThis')], 'no-restricted-syntax': ['error', ...SINK_SYNTAX, ...CAST_SYNTAX] } },
  { files: ['src/main.ts'], rules: { 'no-restricted-globals': ['error', ...SINK_GLOBALS.filter((g) => g.name !== 'document')], 'no-restricted-syntax': ['error', ...SINK_SYNTAX, ...CAST_SYNTAX] } },
  // the wrapper file touches the sinks, and still may not cast; the validator is the one place that mints the brand (one private `brand()`; the module check counts it)
  { files: ['src/navigation.ts'], rules: { 'no-restricted-syntax': ['error', ...CAST_SYNTAX] } },
  { files: ['**/*.vue'], rules: { 'vue/no-restricted-syntax': ['error', ...NO_DYNAMIC, NO_OBJECT_BIND, ...CAST_SYNTAX] } },
  { files: ['src/ui/**/*.vue'], rules: { 'vue/no-restricted-syntax': ['error', ...NO_DYNAMIC, ...CAST_SYNTAX] } },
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
