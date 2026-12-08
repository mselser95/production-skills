// provenance: candidate; ttl: 2027-06-30; subject: the guard refuses raw design values, secrets, plain storage, WebView, deep links, OTA updates, dynamic code and the other forbidden shapes, every rule has a bad and a good fixture, and the real source has no finding
import { readFileSync, readdirSync, statSync } from 'node:fs';
import { join, relative } from 'node:path';
import { RULES, RULE_NAMES, lex, scan } from './support/rules.ts';
import type { SourceFile } from './support/rules.ts';

const APP = join(__dirname, '..');
const f = (path: string, text: string): SourceFile => ({ path, text });
const secret = (): string => ['AK', 'IA', '1234567890ABCDEF'].join('');

const FIXTURES: Record<string, { bad: SourceFile; good: SourceFile; alsoBad?: readonly SourceFile[] }> = {
  'raw-colour': {
    bad: f('src/features/a/A.tsx', "const s = { backgroundColor: '#ff0000' };"),
    good: f('src/features/a/A.tsx', 'const s = { backgroundColor: theme.color.surface.page, borderTopColor: theme.color.border.default };\n<ActivityIndicator color={color} />'),
    alsoBad: [
      f('src/features/a/A.tsx', "const s = { borderTopColor: 'red' };"),
      f('src/features/a/A.tsx', '<ActivityIndicator color="red" />'),
      f('src/features/a/A.tsx', 'const s = { tintColor: 0xff0000ff };'),
      f('src/features/a/A.tsx', "<TextInput placeholderTextColor='gray' underlineColorAndroid=\"#fff\" />"),
      f('src/features/a/A.tsx', 'const s = { shadowColor: `black` };'),
      f('src/features/a/A.tsx', 'const c = processColor(x);'),
      f('src/features/a/A.tsx', 'const c = PlatformColor(x);'),
    ],
  },
  'raw-number': { bad: f('src/ui/Box.tsx', 'const s = { padding: 12 };'), good: f('src/ui/Box.tsx', 'const s = { padding: theme.space.inset.md, flex: 1, gap: 0 };') },
  'raw-number-string': { bad: f('src/ui/Box.tsx', "const s = { width: '100' };"), good: f('src/ui/Box.tsx', "const s = { width: '100%' };") },
  'no-dynamic-code': { bad: f('src/shared/x.ts', 'const v = eval(input);'), good: f('src/shared/x.ts', "// eval(input) is refused\nconst v = 'eval(x)';") },
  'dynamic-require': { bad: f('src/shared/x.ts', 'const m = require(name);'), good: f('src/shared/x.ts', "const m = require('./a.json');") },
  'no-console': { bad: f('src/shared/x.ts', 'console.log(account);'), good: f('src/shared/x.ts', "const s = 'console.log(x)';"), alsoBad: [f('src/shared/x.ts', 'const c = console;\nc.log(1);'), f('src/shared/x.ts', 'const { log } = console;'), f('src/shared/x.ts', 'void [console].map((c) => c.log(1));')] },
  'plain-storage': { bad: f('src/shared/x.ts', "import AsyncStorage from '@react-native-async-storage/async-storage';"), good: f('src/shared/x.ts', "import { getItemAsync } from 'expo-secure-store';") },
  'no-webview': { bad: f('src/features/a/A.tsx', "import { WebView } from 'react-native-webview';"), good: f('src/features/a/A.tsx', "import { View } from 'react-native';") },
  'no-deep-link': { bad: f('src/shared/x.ts', "import { Linking } from 'react-native';\nLinking.openURL(url);"), good: f('src/shared/x.ts', "import { View } from 'react-native';") },
  'no-updates': { bad: f('src/shared/x.ts', "import * as Updates from 'expo-updates';"), good: f('src/shared/x.ts', "const s = 'updatesAreOff';") },
  'env-by-name': { bad: f('index.ts', 'const all = process.env;\nconst k = process.env[name];'), good: f('index.ts', 'const v = process.env.EXPO_PUBLIC_API_BASE_URL;') },
  'no-constants-extra': { bad: f('src/shared/x.ts', "import Constants from 'expo-constants';"), good: f('src/shared/x.ts', "import { View } from 'react-native';") },
  'secret-literal': { bad: f('src/shared/x.ts', `const k = '${secret()}';`), good: f('src/shared/x.ts', "const k = 'not-a-secret';") },
  'cleartext-literal': { bad: f('src/shared/x.ts', "const u = 'http://api.example.test/v1';"), good: f('src/shared/x.ts', "const u = 'https://api.example.test/v1';") },
  'network-api': {
    bad: f('src/features/a/A.tsx', 'const s = new WebSocket(u);'),
    good: f('src/features/a/A.tsx', 'const r = await source.getAccount(id, signal);'),
    alsoBad: [f('src/features/a/A.tsx', 'const x = new XMLHttpRequest();'), f('src/features/a/A.tsx', 'navigator.sendBeacon(u, d);')],
  },
  'fetch-reference': {
    bad: f('src/shared/x.ts', 'const g = globalThis.fetch;'),
    good: f('src/shared/wiring.ts', 'const g = globalThis.fetch.bind(globalThis);'),
    alsoBad: [f('src/shared/x.ts', 'const f = fetch;'), f('src/features/a/A.tsx', "await fetch('https://x.test');"), f('src/shared/x.ts', 'const list = [fetch];'), f('src/shared/x.ts', 'const { fetch: f } = globalThis;')],
  },
  'dev-flag': { bad: f('src/shared/x.ts', 'const dev = __DEV__;'), good: f('index.ts', 'const dev = __DEV__;') },
  'bare-pressable': { bad: f('src/features/a/A.tsx', "import { Pressable } from 'react-native';"), good: f('src/features/a/A.tsx', "import { Button } from '../../ui/index.ts';") },
  'import-specifier': { bad: f('src/shared/x.ts', "import { a } from './a';"), good: f('src/shared/x.ts', "import { a } from './a.ts';") },
  'remote-open': { bad: f('src/features/a/A.tsx', "import { openRemote } from '../../shared/openRemote.ts';"), good: f('src/shared/DataView.tsx', "import { openRemote } from './openRemote.ts';") },
  'source-seam': { bad: f('src/features/a/A.tsx', "import { getAccount } from '@ds-scope/api-client';"), good: f('src/features/a/A.tsx', "import type { Account } from '@ds-scope/api-client';") },
  'no-skip': {
    bad: f('test/a.test.ts', "it.skip('x', () => undefined);"),
    good: f('test/a.test.ts', "it('x', () => undefined);\nit.each([1])('y', () => undefined);\ntest.concurrent('z', async () => undefined);"),
    alsoBad: ['it.only(', 'test.only(', 'describe.only(', 'test.concurrent.only(', 'it.concurrent.skip(', 'describe.skip.each([1])(', 'it.todo(', 'fit(', 'fdescribe(', 'xit(', 'xtest(', 'xdescribe(', 'test.failing('].map((s) => f('test/a.test.ts', `${s}'x');`)),
  },
  'screen-root': { bad: f('src/StartupError.tsx', 'export const A = () => <View />;'), good: f('src/StartupError.tsx', 'export const A = () => <Screen><View /></Screen>;'), alsoBad: [f('src/Other.tsx', "export const B = () => <SafeAreaView />;")] },
  'font-scaling': { bad: f('src/ui/AppText.tsx', '<Text allowFontScaling={false}>x</Text>'), good: f('src/ui/AppText.tsx', '<Text>x</Text>'), alsoBad: [f('src/ui/AppText.tsx', '<Text maxFontSizeMultiplier={1}>x</Text>')] },
  'no-inline-disable': { bad: f('src/shared/x.ts', '// eslint-disable-next-line no-console\nconst a = 1;'), good: f('src/shared/x.ts', '// a harmless note\nconst a = 1;') },
};

describe('guard rules', () => {
  it('has a rule for every fixture and a fixture for every rule', () => {
    expect(Object.keys(FIXTURES).sort()).toEqual([...RULE_NAMES].sort());
  });

  it('keeps the rules it must keep (a deleted rule is a failure here, not silence)', () => {
    for (const must of ['raw-colour', 'raw-number', 'plain-storage', 'no-webview', 'no-deep-link', 'no-updates', 'env-by-name', 'secret-literal', 'cleartext-literal', 'no-dynamic-code', 'dynamic-require', 'no-console', 'bare-pressable', 'no-skip', 'screen-root', 'font-scaling']) {
      expect(RULE_NAMES).toContain(must);
    }
    expect(RULE_NAMES.length).toBeGreaterThanOrEqual(25);
  });

  it.each(Object.entries(FIXTURES))('%s: the bad fixture is found, the good one is not', (name, fx) => {
    const only = (file: SourceFile): string[] => (RULES[name] ?? (() => []))(file, lex(file.text));
    expect(only(fx.bad).length).toBeGreaterThan(0);
    expect(only(fx.good)).toEqual([]);
    for (const more of fx.alsoBad ?? []) expect(only(more).length).toBeGreaterThan(0);
  });

  it('the token module is the one place a raw colour and number are allowed', () => {
    const t = f('src/ui/tokens.ts', "const a = { padding: 12, color: '#ff0000' };");
    expect(scan([t]).filter((m) => m.startsWith('raw-'))).toEqual([]);
  });

  it('env-by-name: a second variable is a finding', () => {
    expect(scan([f('index.ts', 'const a = process.env.EXPO_PUBLIC_A;\nconst b = process.env.EXPO_PUBLIC_B;')]).join('\n')).toContain('more than one variable');
  });

  it('the lexer: a comment is not code, a string is not code, a URL in a string is not a comment', () => {
    expect(lex('a // eval(x)\nb').code).not.toContain('eval');
    expect(lex("const s = 'console.log(1)';").code).not.toContain('console');
    expect(lex("const u = 'https://x.test/a';").text).toContain('https://x.test/a');
    expect(lex('/* eval(x) */ const a = 1;').code).not.toContain('eval');
  });
});

function walk(dir: string): string[] {
  return readdirSync(dir).flatMap((n) => {
    const p = join(dir, n);
    return statSync(p).isDirectory() ? walk(p) : [p];
  });
}

describe('guard: the real source', () => {
  const FIXTURE_FILES = new Set(['test/guard.test.ts', 'test/support/rules.ts', 'test/bundle-rules.test.ts']);
  const files = [...walk(join(APP, 'src')), ...walk(join(APP, 'test')), join(APP, 'index.ts')]
    .map((p) => ({ path: relative(APP, p).split('\\').join('/'), text: readFileSync(p, 'utf8') }))
    .filter((x) => /\.(?:ts|tsx)$/.test(x.path) && !FIXTURE_FILES.has(x.path));

  it('scans the app (a guard over no files proves nothing)', () => {
    expect(files.length).toBeGreaterThan(20);
    expect(files.map((x) => x.path)).toContain('src/ui/Button.tsx');
    expect(files.map((x) => x.path)).toContain('index.ts');
  });

  it('finds nothing', () => {
    expect(scan(files)).toEqual([]);
  });
});
