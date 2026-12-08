import { defineConfigWithVueTs, vueTsConfigs } from '@vue/eslint-config-typescript';
import pluginVue from 'eslint-plugin-vue';

// The official Vue flat config `flat/essential` (the rules that prevent errors; the layout rules of `strongly-recommended` are a formatter's
// job and this app has none, like web-react) plus the official TypeScript config for Vue. Two rules are raised to errors on purpose and may not be turned off in a comment (the guard test refuses the comment):
// `vue/no-v-html` (raw HTML into the page is the XSS door) and `vue/no-v-text-v-html-on-component`. 
export default defineConfigWithVueTs(
  { ignores: ['dist/**', '.e2e-out/**', '.e2e-report/**', 'node_modules/**', 'playwright-report/**', 'test-results/**'] },
  pluginVue.configs['flat/essential'],
  vueTsConfigs.recommended,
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
