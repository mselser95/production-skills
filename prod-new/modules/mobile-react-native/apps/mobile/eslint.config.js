import reactNative from '@react-native/eslint-plugin';
import expo from 'eslint-plugin-expo';
import reactHooks from 'eslint-plugin-react-hooks';
import tseslint from 'typescript-eslint';

// The official TypeScript config (typescript-eslint `recommended`), React's hooks rules, the React Native team's own rules and the Expo team's environment
// rules, plus the boundary and security rules of this template. `eslint-config-expo` (the Expo preset) is NOT used: it cannot be installed under the root's
// `trustPolicy: no-downgrade` (pnpm refuses its dependency eslint-import-resolver-typescript@3.10.1 as a trust downgrade, measured on 2026-12-08), and the
// repository's install policy is not loosened for one unit. Its rule sets are covered by the plugins above.
// Inline config comments are refused (noInlineConfig): a rule cannot be switched off from the code it guards.

const ZONES = {
  // ui: primitives. They know the design tokens and React Native and nothing about the data, the app or the features.
  ui: [
    { group: ['**/shared/**', '**/features/**', '**/App.tsx', '**/AppBoundary.tsx', '**/StartupError.tsx'], message: 'src/ui is the primitive zone: it may not import shared, features or the app' },
    { group: ['@ds-scope/api-client', '@ds-scope/format', 'expo-secure-store'], message: 'src/ui knows no data, formatting or storage package' },
  ],
  // shared: the seam to the backend and the device (config, source, remote data, secure store). No design, no screens.
  shared: [{ group: ['**/ui/**', '**/features/**', '**/App.tsx', '**/AppBoundary.tsx', '**/StartupError.tsx'], message: 'src/shared may not import ui, features or the app' }],
  // features: screens. They use ui and shared; they never name an endpoint, open a remote handle or touch the device store.
  features: [
    { group: ['**/App.tsx', '**/AppBoundary.tsx', '**/StartupError.tsx', '**/shared/wiring.ts', '**/shared/openRemote.ts', '**/shared/expoSecureStore.ts', 'expo-secure-store'], message: 'a feature takes a Source as a prop; only DataView opens a Remote; the device store is wired at the entry' },
    { group: ['**/ui/Button.tsx', '**/ui/AppText.tsx', '**/ui/tokens.ts', '**/ui/useTheme.ts'], message: 'import the ui zone through src/ui/index.ts' },
  ],
};

const EVERYWHERE = [
  { group: ['@react-native-async-storage/*', 'react-native-mmkv', 'expo-sqlite/kv-store'], message: 'a token or any secret goes through the SecretStore port (expo-secure-store), never plain storage' },
  { group: ['react-native-webview', '@expo/dom-webview', 'expo-web-browser'], message: 'no WebView: it runs remote content with the app\'s reach' },
  { group: ['expo-updates', 'expo-dev-client'], message: 'over-the-air updates are off (README, "Over-the-air updates"): turning them on is a decision with code signing' },
  { group: ['expo-linking'], message: 'no deep link is configured: an incoming link is untrusted input (README, "Deep links")' },
];

const NO_DYNAMIC_CODE = [
  { selector: "CallExpression[callee.name='require'][arguments.0.type!='Literal']", message: 'a dynamic require loads whatever the expression names' },
  { selector: "ImportExpression[source.type!='Literal']", message: 'a dynamic import loads whatever the expression names' },
  { selector: "MemberExpression[object.name='process'][property.name='env']", message: 'read an environment variable only in index.ts, by name: process.env.EXPO_PUBLIC_NAME' },
  { selector: "CallExpression[callee.object.name='console']", message: 'no console output: a log line can hold an account, a URL or a token (README, "Logging")' },
];

export default tseslint.config(
  { ignores: ['dist/**', '.expo/**', 'node_modules/**', 'coverage/**', 'babel.config.cjs', 'metro.config.cjs', 'jest.config.cjs'] },
  ...tseslint.configs.recommended,
  reactHooks.configs.flat.recommended,
  {
    plugins: { '@react-native': reactNative, expo },
    linterOptions: { noInlineConfig: true, reportUnusedDisableDirectives: 'error' },
    rules: {
      '@react-native/platform-colors': 'error',
      '@react-native/no-deep-imports': 'error',
      'expo/no-dynamic-env-var': 'error',
      'expo/no-env-var-destructuring': 'error',
      'no-eval': 'error',
      'no-new-func': 'error',
      'no-implied-eval': 'error',
      '@typescript-eslint/no-unused-vars': ['error', { argsIgnorePattern: '^_' }],
      '@typescript-eslint/no-explicit-any': 'error',
      'no-restricted-imports': ['error', { patterns: EVERYWHERE }],
      'no-restricted-syntax': ['error', ...NO_DYNAMIC_CODE],
    },
  },
  { files: ['src/ui/**'], rules: { 'no-restricted-imports': ['error', { patterns: [...EVERYWHERE, ...ZONES.ui] }] } },
  { files: ['src/shared/**'], rules: { 'no-restricted-imports': ['error', { patterns: [...EVERYWHERE, ...ZONES.shared] }] } },
  { files: ['src/features/**'], rules: { 'no-restricted-imports': ['error', { patterns: [...EVERYWHERE, ...ZONES.features] }] } },
  // the entry reads the environment, by name; the guard test checks that it reads exactly one
  { files: ['index.ts'], rules: { 'no-restricted-syntax': ['error', ...NO_DYNAMIC_CODE.filter((r) => !r.selector.includes("'process'"))] } },
  // tests and scripts may import anything and read files; they ship nowhere
  { files: ['test/**', 'scripts/**', 'jest.setup.ts'], rules: { 'no-restricted-imports': 'off', 'no-restricted-syntax': 'off' } },
);
