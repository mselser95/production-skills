// Copied from the web-react `api-client` package's test/lexer.ts (itself copied from `format`'s test/guard.test.ts): a small
// lexer that tells code from comments, strings, regex literals, template text and JSX text, so a rule never fires on prose.
// This app's guard may import nothing from another package's tests, so the copy lives here. Changes to the copy, all for JSX
// (a `.tsx` file; `lex(src, false)` is the `.ts` mode, where `<` is never a tag and `<T>` is always a type or a generic):
//   1. JSX is tokenised. Children of an element are ONE token of kind `jsxtext` (up to the next `<` or `{`), which no rule treats
//      as code; an opening or closing tag is read in a tag mode (names with `-` and `:` are one `id`, an attribute string is a
//      `str` read without escapes and may hold `>`); `{ ... }` in children or in a tag switches back to code and returns at the
//      matching `}` (braces, strings and template literals inside are balanced by the code mode).
//   2. A string that reaches the end of its line IN CODE is a `punct` token `UNTERMINATED`. An apostrophe in JSX text is fine.
//   3. A file that ends inside JSX or a template is a `punct` token `UNTERMINATED_JSX` (see FAIL CLOSED below).
// TOKEN TABLE (what a rule sees): `<p>Hi, (all)!</p>` -> punct `<`, id `p`, punct `>`, jsxtext, punct `<`, punct `/`, id `p`,
// punct `>`; `{a > b}` in children -> punct `{`, id, punct `>`, id, punct `}`; text of only whitespace gives no token.
// TAG OR OPERATOR? A `<` starts a JSX element only in a `.tsx` file, when the PREVIOUS token is an opener (`(` `,` `=` `?` `:`
// `&&` `||` `??` `=>` `{` `[` `;` `}`, a template `${`, the keywords `return` `yield` `await` `case` `else` `do` `in` `of` `typeof`
// `void` `delete` `throw`, or the start of the file) AND the next character is a letter, `_`, `$` or `>` (a fragment). After
// an identifier, `)`, `]`, a number or a string it is a comparison or a generic (`a < b`, `useState<string>`, `Array<T>`).
// TYPE POSITIONS, read right (the final heuristic). Wherever a `<` follows an opener, it is a type-parameter list, NOT an element, when
//   (a) it is inside a `type X = ...;` statement (from the `type` keyword at statement start to the `;` at depth 0, or to a line that
//       starts with a statement keyword when there is no `;`) or an `interface X { ... }` body: there is no JSX at all in either;
//   (b) the name is followed by `,`, `=` (not `=>`) or `extends` (`<T,>(x) => x`, `<T = X>`, `<T extends U>`);
//   (c) the name is followed by `>` and `(`, and the parenthesis group closes and `=>` follows (`? <U>(u: U) => U`, `, <T>(x: T) => T`); an optional return type is read too: `<T>(x: T): T => x`, `<T>(r: T): JSX.Element => <li />`, the type ending at the `=>` at its own depth, and a `;` or `,` at depth 0 or a `</` inside it says it is text;
//   (d) the name is followed by `>` and `(`, and the previous token is `:` or `=` (a generic function type: `const f: <T>(x: T) => T`).
// FAIL CLOSED (a wrong guess that leaves an element open is reported as a finding; it never hides code silently): when the end of the
// file is reached with a JSX element, a tag or a template literal still open, the lexer emits the punct token `UNTERMINATED_JSX` on the
// line of the OUTERMOST opening `<` (or backtick), and the guard turns it into a finding (rule `unterminated-jsx`). Earlier, when JSX
// text holds a line (matched on that one line) with the SHAPE of a statement, not just its first word (`import x from '…'`, `import {`,
// `export const x =`, `function f(…) {`, `const x =`, `type X =`, `interface X {`, `class X {`/`extends`), the lexer emits `JSX_STATEMENT` on that line (`raw` = the line of the outermost open `<`),
// closes every open JSX frame and reads the rest as code: a mis-read cannot swallow the rest of the file.
// KNOWN LIMITS: `const e = <b>(note)</b>` (and `x = <i>(a)</i>` right after `:`) still reads as a generic function type, so `note` is
// code (a false finding: wrap the text in a string); JSX text with a line that starts like a statement (`const x = 1` in a `<pre>`)
// is a false `JSX_STATEMENT` (put it in a string, `{'…'}`; so is prose that has code punctuation, like `type A = admin`); a closing tag whose name differs from the open element's (`<div>x</div>` written `</dv>`) emits `JSX_MISMATCH`; a generic function type or arrow with no `=>` after its parameter list and optional return type, in an expression
// position outside a `type` statement, can still be read as an element and is then reported by the fail-closed finding, never
// silently; a type argument list on a JSX tag (`<Foo<T> />`), a `>` inside a tag that is not in a string or a container, and a
// comparison written right after an opener with an identifier (`x = <y` meaning less-than) are not understood. It is a recogniser
// of this app's own sources, not a TypeScript parser. Not a test file.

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
  | { mode: 'tpl'; line: number } // `line`: where the frame was opened (the backtick or the `<`)
  | { mode: 'child'; line: number; name: string } // the children of a JSX element; `name`: its tag name ('' for a fragment)
  | { mode: 'tag'; closing: boolean; selfClosing: boolean; line: number; name: string; nameDone: boolean }; // inside `<name attr=...>` or `</name>`

/** A line of JSX text that has the SHAPE of a statement (not only its first word): the sign that an element was opened by mistake and never closed. The text it is given runs on past the line, so an end of line is `(?![^\n])`, never `$`. */
const STATEMENT_AT_LINE_START = new RegExp(
  '^(?:' +
    [
      "import[ \\t]*['\"]", // import 'x'
      'import[ \\t]+(?:type[ \\t]+)?\\{', // import { a }, import type { A }
      'import[ \\t]+\\*[ \\t]*as[ \\t]', // import * as a
      "import[ \\t]+(?:type[ \\t]+)?[\\w$]+[ \\t]*(?:,[ \\t]*[{*][^\\n]*?)?\\bfrom[ \\t]*['\"]", // import a from 'x' (a quote must follow)
      'export[ \\t]+(?:type[ \\t]+)?\\{', // export { a }
      "export[ \\t]+\\*[ \\t]*(?:as[ \\t]+[\\w$]+[ \\t]+)?from[ \\t]*['\"]", // export * from 'x'
      'export[ \\t]+default[ \\t]*[{(\\[]', // export default { ... }
      'export[ \\t]+(?:default[ \\t]+)?(?:async[ \\t]+)?(?:const|let|var|function\\*?|class|type|interface|enum)[ \\t]+[\\w$]+[ \\t]*(?:=|\\(|\\{|<|:|extends\\b|implements\\b)', // export const a =, export function f(, export type A =
      'export[ \\t]+(?:const|let|var)[ \\t]*[{\\[]', // export const { a } =
      '(?:async[ \\t]+)?function\\*?[ \\t]+[\\w$]+[ \\t]*(?:<[^\\n]*?>[ \\t]*)?\\((?:[^)\\n]*(?![^\\n])|[^\\n]*\\)[ \\t]*(?::|\\{|(?![^\\n])))', // function f( ... ) { ; prose "function keys (F1) work" is not code
      '(?:const|let|var)[ \\t]+[\\w$]+[ \\t]*(?:=(?!=)|:[ \\t])', // const a =, const a: T
      '(?:const|let|var)[ \\t]*[{\\[]', // const { a } =
      'type[ \\t]+[\\w$]+[ \\t]*(?:=|<[\\w$])', // type A =, type A<T>
      'interface[ \\t]+[\\w$]+[ \\t]*(?:<[\\w$]|\\{(?:[ \\t]|(?![^\\n])|\\})|extends[ \\t]+[\\w$.]+[ \\t]*(?:<|\\{|,|(?![^\\n])))', // interface A {, interface A extends B {
      'class[ \\t]+[\\w$]+[ \\t]*(?:<[\\w$]|\\{(?:[ \\t]|(?![^\\n])|\\})|(?:extends|implements)[ \\t]+[\\w$.]+[ \\t]*(?:<|\\{|,|(?![^\\n])))', // class A {, class A extends B {
    ].join('|') +
    ')',
);
/** After a newline in a type statement without `;`: the next statement starts here. */
const NEXT_STATEMENT = /^(?:export|import|const|let|var|function|class|type|interface|enum|declare|async|abstract)\b/;
const STATEMENT_START_PREV = new Set([';', '}', '{']);

export function lex(src: string, jsx = true): Token[] {
  const out: Token[] = [];
  let i = 0;
  let line = 1;
  const stack: Frame[] = [{ mode: 'code', depth: 0, container: false }];
  // Inside a `type X = ...;` or `interface X { ... }` statement of the base frame: no JSX there. `n` counts open ({[ , `iface` waits for its body.
  let typeStmt: { height: number; n: number; iface: boolean; seen: boolean } | null = null;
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
  // At `(` (index m): does the parenthesis group close, and does `=>` follow? (a parameter list; `<b>(note)</b>` has `<` after the `)`)
  const followedByArrowParams = (m: number): boolean => {
    while (src[m] === ' ' || src[m] === '\t' || src[m] === '\n' || src[m] === '\r') m++;
    if (src[m] !== '(') return false;
    let depth = 0;
    let j = m;
    for (; j < src.length && j < m + 400; j++) {
      if (src[j] === '(') depth++;
      else if (src[j] === ')') { depth--; if (depth === 0) break; }
    }
    if (depth !== 0) return false;
    j++;
    while (src[j] === ' ' || src[j] === '\t' || src[j] === '\n' || src[j] === '\r') j++;
    if (src[j] === ':') { // an optional return type: `: T =>`, `: JSX.Element =>`, `: Promise<void> =>`; the type ends at the `=>` at its own depth
      let d = 0;
      for (let q = j + 1; q < src.length && q < j + 200; q++) {
        const ch = src[q];
        if (d === 0 && ch === '=' && src[q + 1] === '>') return true;
        if (ch === '=' && src[q + 1] === '>') { q++; continue; }
        if (ch === '(' || ch === '[' || ch === '{') d++;
        else if (ch === '<') { if (src[q + 1] === '/') return false; d++; }
        else if (ch === ')' || ch === ']' || ch === '}' || ch === '>') { d--; if (d < 0) return false; }
        else if (d === 0 && (ch === ';' || ch === ',')) return false;
      }
      return false;
    }
    return src.startsWith('=>', j);
  };
  // Is the `<` at i the start of a JSX element? (see the header)
  const startsElement = (): boolean => {
    if (!jsx || typeStmt !== null || !prevAllowsJsx()) return false;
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
    if (c === '>' && followedByArrowParams(k + 1)) return false; // `? <U>(u: U) => U`, `, <T>(x: T) => T`: a generic function type or arrow, in any position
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
    let lineStart = false;
    let statement = false;
    while (i < src.length) {
      const c = src[i] ?? '';
      if (c === '{') break;
      if (c === '<' && (src[i + 1] === '/' || src[i + 1] === '>' || ID_START.test(src[i + 1] ?? ''))) break;
      if (lineStart && c !== ' ' && c !== '\t' && c !== '\r' && c !== '\n') {
        lineStart = false;
        if (STATEMENT_AT_LINE_START.test(src.slice(i, i + 120))) { statement = true; break; }
      }
      if (c === '\n') { line++; lineStart = true; }
      raw += c;
      i++;
    }
    if (raw.trim() !== '') out.push({ kind: 'jsxtext', text: raw.replace(/[^\n]/g, ' '), line: startLine, raw });
    if (statement) { // an element opened by mistake swallowed a statement: report it here, close every JSX frame, read on as code
      let base = stack.length - 1;
      while (base > 0) { const f = stack[base]; if (f !== undefined && f.mode === 'code' && !f.container) break; base--; }
      const outer = stack[base + 1];
      out.push({ kind: 'punct', text: 'JSX_STATEMENT', line, raw: String(outer !== undefined && outer.mode !== 'code' ? outer.line : line) });
      stack.length = base + 1;
      return;
    }
    if (i >= src.length) return;
    if (src[i] === '{') { push('punct', '{'); i++; stack.push({ mode: 'code', depth: 0, container: true }); return; }
    push('punct', '<');
    i++;
    stack.push({ mode: 'tag', closing: src[i] === '/', selfClosing: false, line, name: '', nameDone: false });
  };
  // One step inside a tag: a name, an attribute, `=`, a string, a container, `/`, `>`.
  const tagStep = (top: Extract<Frame, { mode: 'tag' }>): void => {
    const c = src[i] ?? '';
    if (c === '\n') { if (top.name !== '') top.nameDone = true; line++; i++; return; }
    if (c === ' ' || c === '\t' || c === '\r') { if (top.name !== '') top.nameDone = true; i++; return; }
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
      if (top.closing) {
        const open = stack[stack.length - 1];
        if (open?.mode === 'child') {
          if (open.name !== top.name) out.push({ kind: 'punct', text: 'JSX_MISMATCH', line: top.line, raw: JSON.stringify([top.name, open.name, open.line]) });
          stack.pop();
        }
      } else if (!top.selfClosing) stack.push({ mode: 'child', line: top.line, name: top.name });
      return;
    }
    if (c === '{') { top.nameDone = true; push('punct', '{'); i++; stack.push({ mode: 'code', depth: 0, container: true }); return; }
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
      if (!top.nameDone) top.name += src.slice(i, j);
      i = j;
      return;
    }
    if (c === '/') { if (src[i + 1] === '>') top.selfClosing = true; push('punct', '/'); i++; return; }
    if (c === '.' && top.name !== '' && !top.nameDone) top.name += '.';
    else if (top.name !== '') top.nameDone = true;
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
    if (c === '\n') {
      line++;
      i++;
      if (typeStmt !== null && !typeStmt.iface && typeStmt.n === 0 && stack.length === typeStmt.height && NEXT_STATEMENT.test(src.slice(i).trimStart().slice(0, 12))) typeStmt = null;
      continue;
    }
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
    if (c === '`') { i++; stack.push({ mode: 'tpl', line }); continue; }
    if (typeStmt !== null) {
      if (stack.length < typeStmt.height) typeStmt = null;
      else if (stack.length === typeStmt.height) {
        if ('{(['.includes(c)) { typeStmt.n++; if (c === '{') typeStmt.seen = true; }
        else if ('})]'.includes(c)) { typeStmt.n--; if (typeStmt.n < 0 || (typeStmt.iface && typeStmt.seen && typeStmt.n === 0)) typeStmt = null; }
        else if (c === ';' && typeStmt.n <= 0 && !typeStmt.iface) typeStmt = null;
      }
    }
    if (c === '<' && startsElement()) { push('punct', '<'); i++; stack.push({ mode: 'tag', closing: false, selfClosing: false, line, name: '', nameDone: false }); continue; }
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
      const word = src.slice(i, j);
      const p = out[out.length - 1];
      const atStatement = p === undefined || (p.kind === 'punct' && STATEMENT_START_PREV.has(p.text)) || (p.kind === 'id' && (p.text === 'export' || p.text === 'declare'));
      if (jsx && typeStmt === null && atStatement && (word === 'type' || word === 'interface') && (word === 'interface' ? /^\s+[A-Za-z_$][\w$]*/ : /^\s+[A-Za-z_$][\w$]*\s*[=<]/).test(src.slice(j, j + 200))) {
        typeStmt = { height: stack.length, n: 0, iface: word === 'interface', seen: false };
      }
      push('id', word);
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
  const open = stack.find((f) => f.mode !== 'code'); // the OUTERMOST frame that never closed: the likeliest mis-read `<`
  if (open !== undefined) out.push({ kind: 'punct', text: 'UNTERMINATED_JSX', line: open.line, raw: open.mode === 'tpl' ? 'template' : 'jsx' });
  return out;
}
