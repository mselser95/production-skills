// The guard's rules: text recognition over the source of the app, one function per rule. `test/guard.test.ts` runs every rule over the real tree
// (it must find nothing) and over a bad and a good fixture per rule (the bad one must be found, the good one must not). The check is lexical,
// not an analysis: the README lists what it cannot see.

export interface SourceFile {
  /** Path relative to the app directory with `/` separators, e.g. `src/ui/Button.tsx`. */
  readonly path: string;
  readonly text: string;
}

export interface Lexed {
  /** The text with comments removed and the CONTENT of every string and template literal blanked (quotes kept): what a rule about code reads. */
  readonly code: string;
  /** The text with comments removed and strings intact: what a rule about a literal reads. */
  readonly text: string;
}

/** Remove comments, keep or blank strings. A template literal is one string (its `${}` parts are not scanned: stated in the README). */
export function lex(source: string): Lexed {
  let code = '';
  let text = '';
  let i = 0;
  while (i < source.length) {
    const c = source.charAt(i);
    const n = source.charAt(i + 1);
    if (c === '/' && n === '/') {
      while (i < source.length && source.charAt(i) !== '\n') i += 1;
    } else if (c === '/' && n === '*') {
      const end = source.indexOf('*/', i + 2);
      i = end === -1 ? source.length : end + 2;
    } else if (c === "'" || c === '"' || c === '`') {
      let j = i + 1;
      while (j < source.length && source.charAt(j) !== c && !(c !== '`' && source.charAt(j) === '\n')) j += source.charAt(j) === '\\' ? 2 : 1;
      const body = source.slice(i + 1, j);
      code += c + ' '.repeat(body.length) + c;
      text += source.slice(i, j + 1);
      i = j + 1;
    } else {
      code += c;
      text += c;
      i += 1;
    }
  }
  return { code, text };
}

export type Rule = (file: SourceFile, lexed: Lexed) => string[];

const inSrc = (f: SourceFile): boolean => f.path.startsWith('src/') || f.path === 'index.ts';
const TOKEN_MODULE = 'src/ui/tokens.ts';
const find = (rx: RegExp, s: string): boolean => new RegExp(rx.source, rx.flags.replace('g', '')).test(s);
const hit = (cond: boolean, message: string): string[] => (cond ? [message] : []);

/** Style properties whose value is a design decision. A number in one of them, outside the token module, is refused (0 is not a decision). */
const STYLE_PROPS =
  'width|height|minWidth|maxWidth|minHeight|maxHeight|margin|marginTop|marginBottom|marginLeft|marginRight|marginHorizontal|marginVertical|marginStart|marginEnd|padding|paddingTop|paddingBottom|paddingLeft|paddingRight|paddingHorizontal|paddingVertical|paddingStart|paddingEnd|gap|rowGap|columnGap|top|bottom|left|right|fontSize|lineHeight|letterSpacing|borderWidth|borderRadius|borderTopWidth|borderBottomWidth|borderLeftWidth|borderRightWidth|elevation|shadowRadius|shadowOpacity|opacity|zIndex|aspectRatio';

export const RULES: Record<string, Rule> = {
  // any property or prop whose name has "color" in it (backgroundColor, borderTopColor, tintColor, shadowColor, placeholderTextColor, underlineColorAndroid, color=...)
  // with a string, template or numeric literal; and the native colour constructors
  'raw-colour': (f, l) =>
    inSrc(f) && f.path !== TOKEN_MODULE
      ? hit(
          find(/#[0-9a-fA-F]{3,8}\b/, l.text) ||
            find(/\b(?:rgba?|hsla?|hwb|oklch|oklab|PlatformColor|DynamicColorIOS|processColor)\s*\(/, l.text) ||
            find(/\b[A-Za-z]*[cC]olor[A-Za-z]*\s*[:=]\s*\{?\s*(?:['"`]|-?\d|0[xX])/, l.text),
          `${f.path}: a raw colour: every colour is a theme token`,
        )
      : [],
  'raw-number': (f, l) =>
    inSrc(f) && f.path !== TOKEN_MODULE ? hit(find(new RegExp(`\\b(?:${STYLE_PROPS})\\s*:\\s*-?(?:0*[1-9]\\d*|0?\\.\\d*[1-9]\\d*)`), l.code), `${f.path}: a raw number in a style property: take it from the theme`) : [],
  'raw-number-string': (f, l) =>
    inSrc(f) && f.path !== TOKEN_MODULE ? hit(find(new RegExp(`\\b(?:${STYLE_PROPS})\\s*:\\s*['"\`]-?\\d+(?:\\.\\d+)?(?:px|pt|dp|rem|em)?['"\`]`), l.text), `${f.path}: a length as a string in a style property (a percentage is allowed)`) : [],
  'no-dynamic-code': (f, l) =>
    inSrc(f) ? hit(find(/\beval\s*\(|\bnew\s+Function\b|\bFunction\s*\(/, l.code) || find(/\bset(?:Timeout|Interval)\s*\(\s*['"`]/, l.text), `${f.path}: evaluates code from a string`) : [],
  'dynamic-require': (f, l) => (inSrc(f) ? hit(find(/\brequire\s*\(\s*[^'"`\s)]|\bimport\s*\(\s*[^'"`\s)]/, l.code), `${f.path}: a dynamic require or import`) : []),
  'no-console': (f, l) => (inSrc(f) ? hit(find(/\bconsole\b/, l.code), `${f.path}: any reference to console, an alias included (a log line can hold personal data or a secret)`) : []),
  'plain-storage': (f, l) => (inSrc(f) ? hit(find(/AsyncStorage|async-storage|\blocalStorage\b|\bsessionStorage\b|react-native-mmkv|\bMMKV\b|kv-store/, l.text), `${f.path}: plain storage (a secret goes through the SecretStore port)`) : []),
  'no-webview': (f, l) => (inSrc(f) ? hit(find(/\bWebView\b|react-native-webview|dom-webview|expo-web-browser|\buse dom\b/, l.text), `${f.path}: a WebView or an embedded browser`) : []),
  'no-deep-link': (f, l) => (inSrc(f) ? hit(find(/\bLinking\b|expo-linking|expo-router|\bopenURL\b|\bsendIntent\b/, l.text), `${f.path}: links in or out (no scheme is declared; an incoming link is untrusted input)`) : []),
  'no-updates': (f, l) => (inSrc(f) ? hit(find(/expo-updates|\bUpdates\.|fetchUpdateAsync|reloadAsync/, l.text), `${f.path}: over-the-air updates are off`) : []),
  'env-by-name': (f, l) => {
    if (!inSrc(f)) return [];
    const uses = l.code.match(/\bprocess\s*\.\s*env\b[^;\n]*/g) ?? [];
    if (f.path !== 'index.ts') return uses.map(() => `${f.path}: reads process.env (only index.ts does, by name)`);
    const bad = uses.filter((u) => !/^process\s*\.\s*env\s*\.\s*EXPO_PUBLIC_[A-Z0-9_]+\b/.test(u));
    return [...bad.map(() => `${f.path}: process.env must be read as process.env.EXPO_PUBLIC_NAME, by name`), ...hit(new Set(uses).size > 1, `${f.path}: reads more than one variable`)];
  },
  'no-constants-extra': (f, l) => (inSrc(f) ? hit(find(/expo-constants|\bConstants\b|expoConfig|manifest2?\b/, l.text), `${f.path}: reads the app config at run time (extra is bundled and public)`) : []),
  'secret-literal': (f, l) =>
    hit(find(/-----BEGIN [A-Z ]*PRIVATE KEY-----|\b(?:AKIA|ASIA)[0-9A-Z]{16}\b|\bgh[pousr]_[A-Za-z0-9]{30,}|\bxox[abprs]-[A-Za-z0-9-]{10,}|\b[sr]k_live_[A-Za-z0-9]{12,}|\beyJ[A-Za-z0-9_-]{10,}\.eyJ|\bBearer [A-Za-z0-9._~+/-]{20,}|\b(?:password|passwd|secret|api[_-]?key|token)\b\s*[:=]\s*['"][^'"\s]{8,}['"]/i, l.text), `${f.path}: a secret-looking literal`),
  'cleartext-literal': (f, l) => (inSrc(f) && f.path !== 'src/shared/config.ts' ? hit(find(/['"`]http:\/\//, l.text), `${f.path}: a plain http URL literal (only the config's local-origin list names one)`) : []),
  'network-api': (f, l) => (inSrc(f) ? hit(find(/\bXMLHttpRequest\b|\bWebSocket\b|\bsendBeacon\b|\baxios\b/, l.code), `${f.path}: a network API outside the api-client (the one place that talks to the API)`) : []),
  'fetch-reference': (f, l) => (inSrc(f) && f.path !== 'src/shared/wiring.ts' ? hit(find(/\bfetch\b/, l.code), `${f.path}: any reference to fetch outside wiring.ts (a call, an alias, a property)`) : []),
  'dev-flag': (f, l) => (inSrc(f) && f.path !== 'index.ts' ? hit(find(/\b__DEV__\b/, l.code), `${f.path}: __DEV__ outside index.ts (a security decision made by build mode lives in one place)`) : []),
  'bare-pressable': (f, l) =>
    inSrc(f) && f.path !== 'src/ui/Button.tsx' ? hit(find(/\b(?:Pressable|TouchableOpacity|TouchableHighlight|TouchableWithoutFeedback|TouchableNativeFeedback)\b/, l.code), `${f.path}: a touchable outside ui/Button (every control gets its role and state from Button)`) : [],
  'import-specifier': (f, l) => {
    if (!inSrc(f) && !f.path.startsWith('test/')) return [];
    const bad = [...l.text.matchAll(/(?:from|import)\s*\(?\s*['"](\.{1,2}\/[^'"]*)['"]/g)].filter((m) => !/\.(?:ts|tsx|mjs|json)$/.test(m[1] ?? ''));
    return bad.map((m) => `${f.path}: relative import ${m[1] ?? ''} has no file extension`);
  },
  'remote-open': (f, l) =>
    inSrc(f) && f.path !== 'src/shared/DataView.tsx' && f.path !== 'src/shared/openRemote.ts' ? hit(find(/\bopenRemote\b/, l.code), `${f.path}: opens a remote handle (only DataView does)`) : [],
  'source-seam': (f, l) =>
    f.path.startsWith('src/features/') ? hit(find(/@ds-scope\/api-client['"]/, l.text.replace(/import type[^;]*;/g, '')) || find(/\bwiring\b/, l.text), `${f.path}: a feature names an endpoint or the wiring (it takes a Source as a prop)`) : [],
  'no-skip': (f, l) =>
    f.path.startsWith('test/') && f.path !== 'test/guard.test.ts' ? hit(find(/\b(?:it|test|describe)(?:\s*\.\s*\w+)*\s*\.\s*(?:skip|todo|only|failing)\b|\b(?:xit|xtest|xdescribe|fit|fdescribe)\b/, l.code), `${f.path}: a skipped or focused test (any chain: it.only, test.concurrent.only, describe.skip, fit, xit ...)`) : [],
  'screen-root': (f, l) => (/^src\/[A-Za-z]+\.tsx$/.test(f.path) ? hit(!find(/<Screen\b/, l.code), `${f.path}: a top-level screen file must render through <Screen> (safe area, page background, scrolling)`) : []),
  'font-scaling': (f, l) => (inSrc(f) ? hit(find(/\ballowFontScaling\b|\bmaxFontSizeMultiplier\b/, l.code), `${f.path}: switches off or caps font scaling (Dynamic Type)`) : []),
  'no-inline-disable': (f) => hit(find(/eslint-(?:disable|enable)|@ts-(?:ignore|nocheck|expect-error)/, f.text), `${f.path}: a comment that switches a check off`),
};

export const RULE_NAMES = Object.keys(RULES);

export function scan(files: readonly SourceFile[]): string[] {
  return files.flatMap((f) => {
    const l = lex(f.text);
    return Object.entries(RULES).flatMap(([name, rule]) => rule(f, l).map((m) => `${name}: ${m}`));
  });
}
