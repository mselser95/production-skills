// Copied from the web-react `api-client` package's test/lexer.ts (itself copied from `format`'s test/guard.test.ts): a small
// lexer that tells code from comments, strings, regex literals and template text, so a rule never fires on prose. This app's
// guard may import nothing from another package's tests, so the copy lives here. TWO changes to the copy, both for JSX:
//   1. a `/` right after `<` is a closing tag (`</p>`), never a regex literal;
//   2. a string that reaches the end of its line is reported as a `punct` token `UNTERMINATED` (an apostrophe in JSX text looks
//      like a string start; write the text without it) instead of silently swallowing the line.
// It is a recogniser of this app's own sources, not a TypeScript parser. Not a test file.

export interface Token {
  readonly kind: 'id' | 'num' | 'str' | 'tpl' | 'regex' | 'punct';
  readonly text: string;
  readonly line: number;
  /** The unblanked content of a string or a template text: only for the exact-name rule (`nf['format']`). */
  readonly raw?: string;
  /** A template chunk that ENDS in `${`: code follows, so for the next token it is an opener like `(` or `=`, never a value. */
  readonly opens?: boolean;
}

const PUNCT = ['>>>=', '**=', '...', '===', '!==', '<<=', '>>=', '>>>', '&&=', '||=', '??=', '=>', '==', '!=', '<=', '>=', '&&', '||', '??', '?.', '++', '--', '+=', '-=', '*=', '/=', '%=', '&=', '|=', '^=', '<<', '>>', '**'];
const ID_START = /[A-Za-z_$]/;
const ID_PART = /[A-Za-z0-9_$]/;
const KEYWORDS_BEFORE_REGEX = new Set(['return', 'typeof', 'case', 'in', 'of', 'delete', 'void', 'throw', 'new', 'instanceof', 'else', 'do', 'await', 'yield']);

export function lex(src: string): Token[] {
  const out: Token[] = [];
  let i = 0;
  let line = 1;
  // context stack: 'code' with its brace depth, or 'tpl' (inside template text)
  const stack: { mode: 'code' | 'tpl'; depth: number }[] = [{ mode: 'code', depth: 0 }];
  const push = (kind: Token['kind'], text: string, raw?: string, opens?: boolean): void => void out.push({ kind, text, line, ...(raw === undefined ? {} : { raw }), ...(opens === true ? { opens } : {}) });
  const prevAllowsRegex = (): boolean => {
    const p = out[out.length - 1];
    if (p === undefined) return true;
    if (p.kind === 'punct') return ![')', ']', '}'].includes(p.text);
    if (p.kind === 'id') return KEYWORDS_BEFORE_REGEX.has(p.text);
    if (p.kind === 'tpl') return p.opens === true;
    return false;
  };
  // Read template text from i (just after the opening backtick or a closing `}` of a substitution).
  const templateText = (): void => {
    let text = '';
    let raw = '';
    while (i < src.length) {
      const c = src[i] ?? '';
      if (c === '\\') { raw += src.slice(i, i + 2); i += 2; continue; }
      if (c === '`') { i++; push('tpl', text, raw); stack.pop(); return; }
      if (c === '$' && src[i + 1] === '{') { i += 2; push('tpl', text, raw, true); stack.push({ mode: 'code', depth: 0 }); return; }
      if (c === '\n') line++;
      text += ' ';
      raw += c;
      i++;
    }
  };
  while (i < src.length) {
    const top = stack[stack.length - 1];
    if (top === undefined) break;
    if (top.mode === 'tpl') { templateText(); continue; }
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
    if (c === '`') { i++; stack.push({ mode: 'tpl', depth: 0 }); continue; }
    if (c === '/' && prevAllowsRegex() && out[out.length - 1]?.text !== '<') {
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
      if (top.depth === 0 && stack.length > 1) { stack.pop(); i++; continue; } // end of a `${...}`: back to template text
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
