// Copied from the web-react `api-client` package's test/lexer.ts (itself copied from `format`'s test/guard.test.ts): a small
// lexer that tells code from comments, strings, regex literals, template text and JSX text, so a rule never fires on prose.
// This app's guard may import nothing from another package's tests, so the copy lives here. Changes to the copy, all for JSX
// (a `.tsx` file; `lex(src, false)` is the `.ts` mode, where `<` is never a tag and `<T>` is always a type or a generic):
//   1. JSX is tokenised. Children of an element are ONE token of kind `jsxtext` (up to the next `<` or `{`), which no rule treats
//      as code; an opening or closing tag is read in a tag mode (names with `-` and `:` are one `id`, an attribute string is a
//      `str` read without escapes and may hold `>`); `{ ... }` in children or in a tag switches back to code and returns at the
//      matching `}` (braces, strings and template literals inside are balanced by the code mode).
//   2. A string that reaches the end of its line IN CODE is a `punct` token `UNTERMINATED`. An apostrophe in JSX text is fine.
// TOKEN TABLE (what a rule sees): `<p>Hi, (all)!</p>` -> punct `<`, id `p`, punct `>`, jsxtext, punct `<`, punct `/`, id `p`,
// punct `>`; `{a > b}` in children -> punct `{`, id, punct `>`, id, punct `}`; text of only whitespace gives no token.
// TAG OR OPERATOR? A `<` starts a JSX element only in a `.tsx` file, when the PREVIOUS token is an opener (`(` `,` `=` `?` `:`
// `&&` `||` `??` `=>` `{` `[` `;` `}`, a template `${`, the keywords `return` `yield` `await` `case` `else` `do` `in` `of` `typeof`
// `void` `delete` `throw`, or the start of the file) AND the next character is a letter, `_`, `$` or `>` (a fragment). After
// an identifier, `)`, `]`, a number or a string it is a comparison or a generic (`a < b`, `useState<string>`, `Array<T>`).
// KNOWN LIMITS (a wrong guess only moves where code and text are told apart, never hides a file): `<T,>(x) => x` and
// `<T extends U>` are generics (an identifier then `,` or `extends` or `=`); `<T>(` after `:` or `=` is a generic function TYPE,
// so `const e = <b>(note)</b>` reads as code (a false finding on `note`: wrap the text in a string); a type argument list on a
// JSX tag (`<Foo<T> />`), a `>` inside a tag that is not in a string or a container, and a comparison written right after
// an opener with an identifier (`x = <y` meaning less-than) are not understood. It is a recogniser of this app's own sources, not
// a TypeScript parser. Not a test file.

export interface Token {
  readonly kind: 'id' | 'num' | 'str' | 'tpl' | 'regex' | 'punct' | 'jsxtext';
  readonly text: string;
  readonly line: number;
  /** The unblanked content of a string, a template text or JSX text: only for the exact-name rule (`nf['format']`). */
  readonly raw?: string;
  /** A template chunk that ENDS in `${`: code follows, so for the next token it is an opener like `(` or `=`, never a value. */
  readonly opens?: boolean;
}

const PUNCT = ['>>>=', '**=', '...', '===', '!==', '<<=', '>>=', '>>>', '&&=', '||=', '??=', '=>', '==', '!=', '<=', '>=', '&&', '||', '??', '?.', '++', '--', '+=', '-=', '*=', '/=', '%=', '&=', '|=', '^=', '<<', '>>', '**'];
const ID_START = /[A-Za-z_$]/;
const ID_PART = /[A-Za-z0-9_$]/;
const KEYWORDS_BEFORE_REGEX = new Set(['return', 'typeof', 'case', 'in', 'of', 'delete', 'void', 'throw', 'new', 'instanceof', 'else', 'do', 'await', 'yield']);
const JSX_OPENER_KEYWORDS = new Set(['return', 'yield', 'await', 'case', 'else', 'do', 'in', 'of', 'typeof', 'void', 'delete', 'throw']);
const JSX_OPENER_PUNCT = new Set(['(', ',', '=', '?', ':', '&&', '||', '??', '=>', '{', '[', ';', '}']);

type Frame =
  | { mode: 'code'; depth: number; container: boolean } // `container`: opened by a JSX `{` (its `}` is a token); else by a template `${`
  | { mode: 'tpl' }
  | { mode: 'child' } // the children of a JSX element
  | { mode: 'tag'; closing: boolean; selfClosing: boolean }; // inside `<name attr=...>` or `</name>`

export function lex(src: string, jsx = true): Token[] {
  const out: Token[] = [];
  let i = 0;
  let line = 1;
  const stack: Frame[] = [{ mode: 'code', depth: 0, container: false }];
  const push = (kind: Token['kind'], text: string, raw?: string, opens?: boolean): void => void out.push({ kind, text, line, ...(raw === undefined ? {} : { raw }), ...(opens === true ? { opens } : {}) });
  const prevAllowsRegex = (): boolean => {
    const p = out[out.length - 1];
    if (p === undefined) return true;
    if (p.kind === 'punct') return ![')', ']', '}'].includes(p.text);
    if (p.kind === 'id') return KEYWORDS_BEFORE_REGEX.has(p.text);
    if (p.kind === 'tpl') return p.opens === true;
    return false;
  };
  const prevAllowsJsx = (): boolean => {
    const p = out[out.length - 1];
    if (p === undefined) return true;
    if (p.kind === 'punct') return JSX_OPENER_PUNCT.has(p.text);
    if (p.kind === 'id') return JSX_OPENER_KEYWORDS.has(p.text);
    if (p.kind === 'tpl') return p.opens === true;
    return false;
  };
  // Is the `<` at i the start of a JSX element? (see the header)
  const startsElement = (): boolean => {
    if (!jsx || !prevAllowsJsx()) return false;
    const n = src[i + 1] ?? '';
    if (n === '>') return true;
    if (!ID_START.test(n)) return false;
    let j = i + 2;
    while (j < src.length && ID_PART.test(src[j] ?? '')) j++;
    let k = j;
    while (src[k] === ' ' || src[k] === '\t') k++;
    const c = src[k] ?? '';
    if (c === ',' || (c === '=' && src[k + 1] !== '>')) return false; // `<T,>` and `<T = X>`: type parameters
    if (src.startsWith('extends', k) && /\s/.test(src[k + 7] ?? '')) return false; // `<T extends U>`
    const before = out[out.length - 1];
    if (c === '>' && src[k + 1] === '(' && before !== undefined && before.kind === 'punct' && (before.text === ':' || before.text === '=')) return false; // `<T>(x: T) => T` as a type
    return true;
  };
  // Read template text from i (just after the opening backtick or a closing `}` of a substitution).
  const templateText = (): void => {
    let text = '';
    let raw = '';
    while (i < src.length) {
      const c = src[i] ?? '';
      if (c === '\\') { raw += src.slice(i, i + 2); i += 2; continue; }
      if (c === '`') { i++; push('tpl', text, raw); stack.pop(); return; }
      if (c === '$' && src[i + 1] === '{') { i += 2; push('tpl', text, raw, true); stack.push({ mode: 'code', depth: 0, container: false }); return; }
      if (c === '\n') line++;
      text += ' ';
      raw += c;
      i++;
    }
  };
  // JSX children from i: text up to the next `<` or `{`, then the element, the closing tag or the container that follows.
  const childText = (): void => {
    const startLine = line;
    let raw = '';
    while (i < src.length) {
      const c = src[i] ?? '';
      if (c === '{') break;
      if (c === '<' && (src[i + 1] === '/' || src[i + 1] === '>' || ID_START.test(src[i + 1] ?? ''))) break;
      if (c === '\n') line++;
      raw += c;
      i++;
    }
    if (raw.trim() !== '') out.push({ kind: 'jsxtext', text: raw.replace(/[^\n]/g, ' '), line: startLine, raw });
    if (i >= src.length) return;
    if (src[i] === '{') { push('punct', '{'); i++; stack.push({ mode: 'code', depth: 0, container: true }); return; }
    push('punct', '<');
    i++;
    stack.push({ mode: 'tag', closing: src[i] === '/', selfClosing: false });
  };
  // One step inside a tag: a name, an attribute, `=`, a string, a container, `/`, `>`.
  const tagStep = (top: Extract<Frame, { mode: 'tag' }>): void => {
    const c = src[i] ?? '';
    if (c === '\n') { line++; i++; return; }
    if (c === ' ' || c === '\t' || c === '\r') { i++; return; }
    if (src.startsWith('/*', i)) {
      i += 2;
      while (i < src.length && !src.startsWith('*/', i)) { if (src[i] === '\n') line++; i++; }
      i += 2;
      return;
    }
    if (c === '>') {
      push('punct', '>');
      i++;
      stack.pop();
      if (top.closing) { if (stack[stack.length - 1]?.mode === 'child') stack.pop(); }
      else if (!top.selfClosing) stack.push({ mode: 'child' });
      return;
    }
    if (c === '{') { push('punct', '{'); i++; stack.push({ mode: 'code', depth: 0, container: true }); return; }
    if (c === '"' || c === "'") {
      const start = i;
      let j = i + 1;
      while (j < src.length && src[j] !== c) { if (src[j] === '\n') line++; j++; }
      if (src[j] !== c) { push('punct', 'UNTERMINATED'); i = j; return; }
      const body = src.slice(start + 1, j);
      out.push({ kind: 'str', text: body.replace(/[^\n]/g, ' '), line: line - (body.split('\n').length - 1), raw: body });
      i = j + 1;
      return;
    }
    if (ID_START.test(c)) {
      let j = i + 1;
      while (j < src.length && (ID_PART.test(src[j] ?? '') || src[j] === '-' || (src[j] === ':' && ID_START.test(src[j + 1] ?? '')))) j++;
      push('id', src.slice(i, j));
      i = j;
      return;
    }
    if (c === '/') { if (src[i + 1] === '>') top.selfClosing = true; push('punct', '/'); i++; return; }
    push('punct', c);
    i++;
  };
  while (i < src.length) {
    const top = stack[stack.length - 1];
    if (top === undefined) break;
    if (top.mode === 'tpl') { templateText(); continue; }
    if (top.mode === 'child') { childText(); continue; }
    if (top.mode === 'tag') { tagStep(top); continue; }
    const c = src[i] ?? '';
    const two = src.slice(i, i + 2);
    if (c === '\n') { line++; i++; continue; }
    if (c === ' ' || c === '\t' || c === '\r') { i++; continue; }
    if (two === '//') { while (i < src.length && src[i] !== '\n') i++; continue; }
    if (two === '/*') {
      i += 2;
      while (i < src.length && src.slice(i, i + 2) !== '*/') { if (src[i] === '\n') line++; i++; }
      i += 2;
      continue;
    }
    if (c === '"' || c === "'") {
      let j = i + 1;
      while (j < src.length && src[j] !== c && src[j] !== '\n') j += src[j] === '\\' ? 2 : 1;
      if (src[j] !== c) { push('punct', 'UNTERMINATED'); i = j; continue; }
      push('str', ' '.repeat(Math.max(0, j - i - 1)), src.slice(i + 1, j));
      i = j + 1;
      continue;
    }
    if (c === '`') { i++; stack.push({ mode: 'tpl' }); continue; }
    if (c === '<' && startsElement()) { push('punct', '<'); i++; stack.push({ mode: 'tag', closing: false, selfClosing: false }); continue; }
    if (c === '/' && prevAllowsRegex()) {
      let j = i + 1;
      let inClass = false;
      while (j < src.length && (src[j] !== '/' || inClass) && src[j] !== '\n') {
        if (src[j] === '\\') j++;
        else if (src[j] === '[') inClass = true;
        else if (src[j] === ']') inClass = false;
        j++;
      }
      j++;
      while (j < src.length && ID_PART.test(src[j] ?? '')) j++;
      push('regex', '/re/');
      i = j;
      continue;
    }
    if (ID_START.test(c)) {
      let j = i + 1;
      while (j < src.length && ID_PART.test(src[j] ?? '')) j++;
      push('id', src.slice(i, j));
      i = j;
      continue;
    }
    if (/[0-9]/.test(c) || (c === '.' && /[0-9]/.test(src[i + 1] ?? ''))) {
      let j = i + 1;
      while (j < src.length && (/[0-9A-Za-z_.]/.test(src[j] ?? '') || ((src[j] === '+' || src[j] === '-') && /[eE]/.test(src[j - 1] ?? '') && !/^0[xX]/.test(src.slice(i, j))))) j++;
      push('num', src.slice(i, j));
      i = j;
      continue;
    }
    if (c === '{') { top.depth++; push('punct', c); i++; continue; }
    if (c === '}') {
      if (top.depth === 0 && stack.length > 1) { // end of a `${...}` (back to template text) or of a JSX container (back to its tag or children)
        stack.pop();
        if (top.container) push('punct', '}');
        i++;
        continue;
      }
      top.depth--;
      push('punct', c);
      i++;
      continue;
    }
    const p = PUNCT.find((x) => src.startsWith(x, i)) ?? c;
    push('punct', p);
    i += p.length;
  }
  return out;
}
