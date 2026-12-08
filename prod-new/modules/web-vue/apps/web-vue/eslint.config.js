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

export default defineConfigWithVueTs(
  { ignores: ['dist/**', '.e2e-out/**', '.e2e-report/**', 'node_modules/**', 'playwright-report/**', 'test-results/**'] },
  pluginVue.configs['flat/essential'],
  vueTsConfigs.recommended,
  { files: ['**/*.vue'], rules: { 'vue/no-restricted-syntax': ['error', ...NO_DYNAMIC, NO_OBJECT_BIND] } },
  { files: ['src/ui/**/*.vue'], rules: { 'vue/no-restricted-syntax': ['error', ...NO_DYNAMIC] } },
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
