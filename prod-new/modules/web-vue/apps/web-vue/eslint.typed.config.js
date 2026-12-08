import tseslint from 'typescript-eslint';

// The TYPE-AWARE pass, run next to the main one (`pnpm run lint`, and the `test` script): a value of type `any` (JSON.parse, a loose library) may not flow into a
// parameter such as SafeTarget without a check, because TypeScript itself accepts `any` anywhere. It is a second config, over .ts files only, because with type
// information the Vue plugin crashes on a .vue file (`ts.TypeFlags` is undefined in vue/no-dupe-keys, measured with eslint-plugin-vue 10.13.0), so a .vue script is covered
// by the cast and `any` bans of the main config alone.
export default tseslint.config({
  files: ['src/**/*.ts'],
  languageOptions: { parser: tseslint.parser, parserOptions: { projectService: true, tsconfigRootDir: import.meta.dirname } },
  plugins: { '@typescript-eslint': tseslint.plugin },
  linterOptions: { noInlineConfig: true, reportUnusedDisableDirectives: 'error' },
  rules: {
    '@typescript-eslint/no-unsafe-argument': 'error',
    '@typescript-eslint/no-unsafe-assignment': 'error',
    '@typescript-eslint/no-unsafe-return': 'error',
    '@typescript-eslint/no-unsafe-call': 'error',
    '@typescript-eslint/no-unsafe-member-access': 'error',
    '@typescript-eslint/no-explicit-any': 'error',
  },
});
