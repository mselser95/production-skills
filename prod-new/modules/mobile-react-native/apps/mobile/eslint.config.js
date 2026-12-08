import reactNative from '@react-native/eslint-plugin';
import reactHooks from 'eslint-plugin-react-hooks';
import tseslint from 'typescript-eslint';

// The official TypeScript config (typescript-eslint `recommended`), React's hooks rules, the React Native team's own rules and the
// environment-by-name selectors below, plus the boundary and security rules of this template. `eslint-config-expo` (the Expo preset) is NOT used: it cannot be installed under the root's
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
  { selector: "MemberExpression[property.name='sendBeacon']", message: 'no beacon: the api-client is the one place that talks to the network' },
  { selector: "JSXAttribute[name.name='allowFontScaling'], JSXAttribute[name.name='maxFontSizeMultiplier']", message: 'font scaling (Dynamic Type) is never switched off or capped' },
];

// The entry (index.ts) reads the environment BY NAME and in no other way: what `eslint-plugin-expo`'s `no-dynamic-env-var` and `no-env-var-destructuring` enforced.
// That plugin is NOT installed: its latest release declares `eslint ^9.24.0` as a DEPENDENCY (and `>=8.10` as a peer), which the workspace's ESLint 10 cannot satisfy
// (`make lock-verify` proves the locked graph against each manifest's declared ranges and cannot accept an edge outside one). Everywhere else `process.env` is refused outright (NO_DYNAMIC_CODE).
const ENV_BY_NAME = [
  { selector: "MemberExpression[computed=true][object.object.name='process'][object.property.name='env']", message: 'a dynamic environment read: name the variable, process.env.EXPO_PUBLIC_NAME' },
  { selector: "MemberExpression[object.name='process'][property.name='env']:not(MemberExpression > .object)", message: 'process.env may only be read by name (process.env.EXPO_PUBLIC_NAME): no object, no spread, no destructuring' },
];

// Design values: a literal colour in any property or prop whose name has "color" in it. The token module is exempt (see the override below); the guard test has the number rules.
const NO_RAW_COLOUR = [
  { selector: "Property[key.name=/[cC]olor/][value.type='Literal']", message: 'a literal colour: take it from the theme' },
  { selector: "Property[key.name=/[cC]olor/][value.type='TemplateLiteral']", message: 'a literal colour: take it from the theme' },
  { selector: "JSXAttribute[name.name=/[cC]olor/][value.type='Literal']", message: 'a literal colour: take it from the theme' },
  { selector: "CallExpression[callee.name=/^(?:PlatformColor|DynamicColorIOS|processColor)$/]", message: 'a native colour constructor: take the colour from the theme' },
];

// Globals the app reaches the outside world through: the data layer (src/shared/wiring.ts) is the one place that names fetch; nothing logs.
const GLOBALS = ['console', 'fetch', 'XMLHttpRequest', 'WebSocket'].map((name) => ({ name, message: `${name} is not available to the app: data goes through the Source, nothing is logged` }));

export default tseslint.config(
  { ignores: ['dist/**', '.expo/**', 'node_modules/**', 'coverage/**', 'babel.config.cjs', 'metro.config.cjs', 'jest.config.cjs'] },
  ...tseslint.configs.recommended,
  reactHooks.configs.flat.recommended,
  {
    plugins: { '@react-native': reactNative },
    linterOptions: { noInlineConfig: true, reportUnusedDisableDirectives: 'error' },
    rules: {
      '@react-native/platform-colors': 'error',
      '@react-native/no-deep-imports': 'error',
      'no-eval': 'error',
      'no-new-func': 'error',
      'no-implied-eval': 'error',
      '@typescript-eslint/no-unused-vars': ['error', { argsIgnorePattern: '^_' }],
      '@typescript-eslint/no-explicit-any': 'error',
      'no-restricted-imports': ['error', { patterns: EVERYWHERE }],
      'no-restricted-syntax': ['error', ...NO_DYNAMIC_CODE, ...NO_RAW_COLOUR],
      'no-restricted-globals': ['error', ...GLOBALS],
    },
  },
  { files: ['src/ui/**'], rules: { 'no-restricted-imports': ['error', { patterns: [...EVERYWHERE, ...ZONES.ui] }] } },
  { files: ['src/shared/**'], rules: { 'no-restricted-imports': ['error', { patterns: [...EVERYWHERE, ...ZONES.shared] }] } },
  { files: ['src/features/**'], rules: { 'no-restricted-imports': ['error', { patterns: [...EVERYWHERE, ...ZONES.features] }] } },
  // the entry reads the environment, by name; the guard test checks that it reads exactly one
  { files: ['index.ts'], rules: { 'no-restricted-syntax': ['error', ...NO_DYNAMIC_CODE.filter((r) => !r.selector.includes("'process'")), ...NO_RAW_COLOUR, ...ENV_BY_NAME] } },
  // the token module converts colours; the wiring names fetch (by reference, `globalThis.fetch.bind`), and nothing else may
  { files: ['src/ui/tokens.ts'], rules: { 'no-restricted-syntax': ['error', ...NO_DYNAMIC_CODE] } },
  { files: ['src/shared/wiring.ts'], rules: { 'no-restricted-globals': ['error', ...GLOBALS.filter((g) => g.name !== 'fetch')] } },
  // tests and scripts may import anything and read files; they ship nowhere
  { files: ['test/**', 'scripts/**', 'e2e/**', 'jest.setup.ts'], rules: { 'no-restricted-imports': 'off', 'no-restricted-syntax': 'off', 'no-restricted-globals': 'off' } },
);
