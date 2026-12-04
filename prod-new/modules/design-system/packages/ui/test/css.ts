// The CSS side of the guard: a small declaration parser and an ALLOW-LIST value grammar. Used by test/rules.ts (the
// token rule over stylesheets and over CSS written inside TypeScript strings) and by test/css-contract.test.ts (outline
// and motion). A recogniser of this package's own stylesheets, not a CSS engine: it knows rules, at-rules, nesting and
// declarations, and nothing about selectors beyond their text.
//
// The grammar of one declaration's value: it is made ONLY of
//   - `var(--ds-<token>)` for a token the theme contract offers, or `var(--_<private>)`; never a fallback argument;
//   - the keywords in KEYWORDS (structural words: display, alignment, border style, cursor ...; no colour names);
//   - the functions in MATH_FUNCTIONS and TRANSFORM_FUNCTIONS, whose arguments obey the same grammar;
//   - numbers where the per-property tables below allow them.
// One exemption to "no colour names": a CSS Color 4 SYSTEM colour (Highlight, CanvasText ...) in a colour property is allowed ONLY
// inside an `@media` block whose query includes `(forced-colors: active)` (alone or joined with `and`; `not (...)` is refused by
// parseMedia). There the user's palette beats author tokens, which can fail contrast on it. Anywhere else a system colour is a
// raw-colour finding, and the deprecated keywords (Window, ButtonHighlight ...) are findings everywhere. Callers pass the
// declaration through `declValueFindings`, which reads the at-rules around it; `valueFindings` alone never exempts.
// Anything else (an unknown identifier such as `lightgray`, a fallback, `!important`, a colour function, `url(`) is a finding.
import type { Rule } from './rules.ts';

export interface Decl {
  readonly prop: string;
  readonly value: string;
  readonly important: boolean;
  readonly line: number;
  /** The selector text of the nearest style rule (nested selectors joined with a space), whitespace-normalised. */
  readonly selector: string;
  /** The at-rule preludes around the declaration, outermost first, e.g. `@media (prefers-reduced-motion: reduce)`. */
  readonly atRules: readonly string[];
}
export interface Prelude {
  readonly text: string;
  readonly line: number;
  readonly atRules: readonly string[];
}
/** A rule inside a STYLE rule: a nested style rule (`.a { .b { ... } }`) or an at-rule (`.a { @media ... { ... } }`). Neither is allowed in this package. */
export interface Nested {
  readonly kind: 'style-rule' | 'at-rule';
  readonly text: string;
  /** The selector of the enclosing style rules (joined with a space), whitespace-normalised. */
  readonly parent: string;
  readonly line: number;
}
export interface Parsed {
  readonly nested: Nested[];
  readonly decls: Decl[];
  /** Every at-rule header (`@media ...`, `@keyframes x`) and every at-rule statement (`@import ...`). */
  readonly preludes: Prelude[];
}
export interface ValueFinding {
  readonly rule: Rule;
  readonly text: string;
}

/** Comments removed and string contents blanked, same length and same newlines. */
export function stripCss(src: string): string {
  let out = '';
  let i = 0;
  while (i < src.length) {
    const c = src[i] ?? '';
    if (src.startsWith('/*', i)) {
      const end = src.indexOf('*/', i + 2);
      const stop = end < 0 ? src.length : end + 2;
      out += src.slice(i, stop).replace(/[^\n]/g, ' ');
      i = stop;
    } else if (c === '"' || c === "'") {
      let j = i + 1;
      while (j < src.length && src[j] !== c && src[j] !== '\n') j += src[j] === '\\' ? 2 : 1;
      out += c + ' '.repeat(Math.max(0, j - i - 1)) + (src[j] === c ? c : '');
      i = src[j] === c ? j + 1 : j;
    } else {
      out += c;
      i++;
    }
  }
  return out;
}

const squash = (s: string): string => s.replace(/\s+/g, ' ').trim();

export function lineIndex(src: string): (index: number) => number {
  const starts = [0];
  for (let k = 0; k < src.length; k++) if (src[k] === '\n') starts.push(k + 1);
  return (index) => {
    let lo = 0;
    let hi = starts.length - 1;
    while (lo < hi) {
      const mid = (lo + hi + 1) >> 1;
      if ((starts[mid] ?? 0) <= index) lo = mid;
      else hi = mid - 1;
    }
    return lo + 1;
  };
}

/** Declarations and at-rule headers of a stylesheet (already comment-stripped), with nesting. No trailing `;` needed. */
export function parseCss(clean: string): Parsed {
  const lineOf = lineIndex(clean);
  const decls: Decl[] = [];
  const preludes: Prelude[] = [];
  const nested: Nested[] = [];
  const stack: { text: string; at: boolean }[] = [];
  let buf = '';
  let start = 0;
  let paren = 0;
  const atRules = (): string[] => stack.filter((s) => s.at).map((s) => s.text);
  const selector = (): string =>
    stack
      .filter((s) => !s.at)
      .map((s) => s.text)
      .join(' ');
  const flush = (): void => {
    const text = buf.trim();
    const at = start + (buf.length - buf.trimStart().length);
    buf = '';
    if (text === '') return;
    if (text.startsWith('@')) {
      preludes.push({ text: squash(text), line: lineOf(at), atRules: atRules() });
      return;
    }
    const colon = text.indexOf(':');
    if (colon < 0) return;
    const important = /!\s*important\s*$/i.test(text);
    const value = text.slice(colon + 1).replace(/!\s*important\s*$/i, '').trim();
    decls.push({ prop: text.slice(0, colon).trim().toLowerCase(), value, important, line: lineOf(at), selector: squash(selector()), atRules: atRules() });
  };
  for (let i = 0; i < clean.length; i++) {
    const c = clean[i] ?? '';
    if (buf.trim() === '') start = i;
    if (c === '(') paren++;
    if (c === ')') paren = Math.max(0, paren - 1);
    if (paren === 0 && c === '{') {
      const text = squash(buf);
      const line = lineOf(start + (buf.length - buf.trimStart().length));
      if (text.startsWith('@')) preludes.push({ text, line, atRules: atRules() });
      if (stack.some((s) => !s.at)) nested.push({ kind: text.startsWith('@') ? 'at-rule' : 'style-rule', text, parent: squash(selector()), line });
      stack.push({ text, at: text.startsWith('@') });
      buf = '';
    } else if (paren === 0 && c === ';') {
      flush();
    } else if (paren === 0 && c === '}') {
      flush();
      stack.pop();
    } else buf += c;
  }
  flush();
  return { decls, preludes, nested };
}

/** One media feature: `(name)` has value null, `(name: value)` carries it. Lower-cased. */
export interface MediaFeature {
  readonly name: string;
  readonly value: string | null;
}
export type MediaParse = { readonly ok: true; readonly type: string | null; readonly features: MediaFeature[] } | { readonly ok: false; readonly why: string };
const MEDIA_TYPES = ['all', 'screen', 'print'];
const MEDIA_SHAPE = new RegExp(`^(?:(?:${MEDIA_TYPES.join('|')})(?: and F)*|F(?: and F)*)$`);
/**
 * The ONE reading of an `@media` prelude, shared by the browser floor and the reduced-motion guard. An ALLOW-LIST for its grammar: an
 * optional media type (all, screen, print), then features joined by `and`, each `(name)` or `(name: value)`. Anything else (`or`, `not`,
 * `only`, a comma list, a range with `<` `>` `=`, nested parentheses) is not ok, and the reason quotes what was found.
 */
export function parseMedia(prelude: string): MediaParse {
  const m = /^@media\b\s*([\s\S]*)$/i.exec(prelude.trim());
  if (m === null) return { ok: false, why: 'not an @media prelude' };
  const features: MediaFeature[] = [];
  let bad: string | null = null;
  const shape = squash((m[1] ?? '').toLowerCase()).replace(/\(([^()]*)\)/g, (_all, inner: string) => {
    const f = /^\s*([a-z][a-z-]*)\s*(?::\s*([a-z0-9.-]+)\s*)?$/.exec(inner);
    if (f === null) bad ??= `the feature (${squash(inner)}) is not (name) or (name: value)`;
    else features.push({ name: f[1] ?? '', value: f[2] ?? null });
    return ' F ';
  });
  if (bad !== null) return { ok: false, why: bad };
  if (/[()]/.test(shape)) return { ok: false, why: 'nested or unbalanced parentheses' };
  const flat = squash(shape);
  if (!MEDIA_SHAPE.test(flat)) return { ok: false, why: `only an optional media type (${MEDIA_TYPES.join(', ')}) and features joined by \`and\` are allowed, found \`${flat.replaceAll('F', '(feature)')}\`` };
  return { ok: true, type: MEDIA_TYPES.find((t) => flat.startsWith(t)) ?? null, features };
}

/** The subject (last compound) of every selector of a list: `.a .b > .c:hover, .d` gives `.c:hover` and `.d`. */
export function subjectsOf(selector: string): string[] {
  return splitTopLevel(selector, ',').map((part) => splitCompounds(part).at(-1) ?? '');
}

const SPINNER_PROP = '--_spinner-size';
const SPINNER_SIZE_PROP = /^(?:min-|max-)?(?:inline-size|block-size|width|height)$/;
const hasClass = (compound: string, cls: string): boolean => new RegExp(`\\.${cls}(?![\\w-])`).test(compound);
/**
 * ONE source for the spinner's size and the icon slot's minimum: across ALL component stylesheets, a rule whose subject is
 * `.ds-button__spinner` (any compound or descendant form) may size it only with `var(--_spinner-size)`, a rule whose subject is
 * `.ds-button__icon` may set a minimum only with it, and `--_spinner-size` is declared on `.ds-button` in Button.css and nowhere else.
 */
export function spinnerSizeFindings(sheets: ReadonlyArray<{ name: string; css: string }>): string[] {
  const out: string[] = [];
  const own = `var(${SPINNER_PROP})`;
  for (const sheet of sheets) {
    for (const d of parseCss(stripCss(sheet.css)).decls) {
      const where = `${sheet.name}:${d.line} ${d.selector}`;
      if (d.prop === SPINNER_PROP) {
        if (!(sheet.name.endsWith('Button.css') && !sheet.name.endsWith('IconButton.css') && d.selector === '.ds-button')) out.push(`${where}: ${SPINNER_PROP} may be declared only on .ds-button in Button.css (an override would break the one-size guarantee)`);
        continue;
      }
      const subjects = subjectsOf(d.selector);
      if (SPINNER_SIZE_PROP.test(d.prop) && subjects.some((x) => hasClass(x, 'ds-button__spinner')) && d.value !== own) out.push(`${where}: the spinner's ${d.prop} must be ${own}, found ${d.value}`);
      if (/^min-(?:inline-size|block-size|width|height)$/.test(d.prop) && subjects.some((x) => hasClass(x, 'ds-button__icon')) && d.value !== own) out.push(`${where}: the icon slot's ${d.prop} must be ${own}, found ${d.value}`);
    }
  }
  return out;
}

// ---- the tables. Every exemption is one entry here.
/** Functions whose arguments are values of the same grammar, and in which a bare number may multiply or divide. */
export const MATH_FUNCTIONS: ReadonlySet<string> = new Set(['calc', 'min', 'max', 'clamp']);
/** Transform functions: angles, percentages and tokens inside; a bare number only in the `scale` family. */
export const TRANSFORM_FUNCTIONS: ReadonlySet<string> = new Set(['rotate', 'rotatex', 'rotatey', 'rotatez', 'scale', 'scalex', 'scaley', 'translate', 'translatex', 'translatey', 'translatez', 'skew', 'skewx', 'skewy', 'inset']);
const COLOUR_FUNCTIONS = new Set(['rgb', 'rgba', 'hsl', 'hsla', 'hwb', 'lab', 'lch', 'oklab', 'oklch', 'color', 'color-mix', 'light-dark']);

/**
 * Properties where a bare (unitless, non-zero) number is not a design value. `z-index`, `font-weight` and `line-height` are
 * NOT here: the contract has tokens for them (`zIndex.*`, `font.weight.*`, `lineHeight.*`). `opacity` IS here: the contract
 * has no opacity token (the README says what to do when you need one).
 */
export const UNITLESS_OK: ReadonlySet<string> = new Set(['flex', 'flex-grow', 'flex-shrink', 'order', 'opacity', 'fill-opacity', 'stroke-opacity', 'animation-iteration-count', 'aspect-ratio', 'column-count', 'tab-size', 'orphans', 'widows', 'line-clamp', '-webkit-line-clamp', 'scale']);

/**
 * SVG geometry: numbers in the SVG user coordinate system, not CSS lengths. The contract has no token for them (a stroke
 * of the same weight as a border is `var(--ds-border-width-medium)`, and that passes too), so a unitless number is allowed here and a
 * length (`2px`) is not: use the token.
 */
export const SVG_GEOMETRY_PROPS: ReadonlySet<string> = new Set(['stroke-width', 'stroke-dasharray', 'stroke-dashoffset', 'stroke-miterlimit']);

/**
 * Where `1px` is allowed because the contract has no token for it: a size of one pixel, for the visually-hidden idiom
 * (`inline-size: 1px; block-size: 1px; margin: -1px`). A border or outline width is NOT here: use `border-width-thin`.
 */
export const HAIRLINE_PROPS: ReadonlySet<string> = new Set(['width', 'height', 'inline-size', 'block-size', 'min-width', 'min-height', 'min-inline-size', 'min-block-size', 'max-width', 'max-height', 'max-inline-size', 'max-block-size', 'margin', 'margin-top', 'margin-right', 'margin-bottom', 'margin-left', 'margin-block', 'margin-inline', 'margin-block-start', 'margin-block-end', 'margin-inline-start', 'margin-inline-end']);

/** Properties whose values are tokens only: no keyword and no number but the CSS-wide keywords (and `auto` for z-index). */
const TOKEN_ONLY = new Set(['font-weight', 'line-height', 'font-size', 'z-index']);
const CSS_WIDE = ['inherit', 'initial', 'unset', 'revert', 'revert-layer'];

/** Structural keywords, as data. No colour name, no font-size / font-weight / easing keyword (tokens exist for those). */
export const KEYWORDS: ReadonlySet<string> = new Set([
  ...CSS_WIDE,
  'transparent', 'currentcolor', 'none', 'auto', 'normal',
  'block', 'inline', 'inline-block', 'flex', 'inline-flex', 'grid', 'inline-grid', 'contents', 'flow-root', 'table', 'table-row', 'table-cell', 'list-item',
  'static', 'relative', 'absolute', 'fixed', 'sticky',
  'border-box', 'content-box', 'padding-box',
  'center', 'start', 'end', 'flex-start', 'flex-end', 'left', 'right', 'top', 'bottom', 'stretch', 'baseline', 'space-between', 'space-around', 'space-evenly', 'first', 'last', 'safe', 'unsafe', 'self-start', 'self-end', 'justify', 'match-parent',
  'row', 'row-reverse', 'column', 'column-reverse', 'wrap', 'nowrap', 'wrap-reverse', 'dense',
  'solid', 'dashed', 'dotted', 'double', 'groove', 'ridge', 'inset', 'outset', 'hidden',
  'visible', 'clip', 'scroll', 'overlay',
  'ellipsis', 'break-word', 'anywhere', 'break-all', 'keep-all', 'pre', 'pre-wrap', 'pre-line', 'break-spaces', 'balance', 'pretty', 'uppercase', 'lowercase', 'capitalize', 'underline', 'overline', 'line-through', 'wavy', 'italic', 'oblique', 'manual',
  'tabular-nums', 'proportional-nums', 'lining-nums', 'oldstyle-nums',
  'pointer', 'default', 'progress', 'wait', 'not-allowed', 'text', 'move', 'grab', 'grabbing', 'crosshair', 'help', 'zoom-in', 'zoom-out', 'context-menu', 'cell', 'copy', 'alias', 'no-drop', 'col-resize', 'row-resize',
  'middle', 'sub', 'super', 'text-top', 'text-bottom', 'ltr', 'rtl', 'horizontal-tb', 'vertical-rl', 'vertical-lr',
  'all', 'contain', 'cover', 'fill', 'stroke', 'scale-down', 'both', 'horizontal', 'vertical', 'block-start', 'inline-start',
  'infinite', 'alternate', 'alternate-reverse', 'forwards', 'backwards', 'running', 'paused', 'reverse', 'allow-discrete',
  'round', 'butt', 'miter', 'bevel', 'nonzero', 'evenodd',
  'smooth', 'isolate', 'manipulation', 'pan-x', 'pan-y', 'pinch-zoom', 'collapse', 'separate', 'fixed-layout', 'decimal', 'disc', 'circle', 'square', 'inside', 'outside',
]);

/** Property names recognised as CSS inside a TypeScript string (`color: red`): a string like `Note: x` is not a declaration. */
export const CSS_PROPS: ReadonlySet<string> = new Set([
  'color', 'background', 'background-color', 'border', 'border-color', 'border-width', 'border-style', 'border-radius', 'border-top', 'border-right', 'border-bottom', 'border-left',
  'border-block', 'border-inline', 'border-block-start', 'border-block-end', 'border-inline-start', 'border-inline-end', 'outline', 'outline-color', 'outline-width', 'outline-offset',
  'fill', 'stroke', 'stop-color', 'flood-color', 'box-shadow', 'text-shadow', 'text-decoration', 'text-decoration-color', 'caret-color', 'accent-color',
  'margin', 'margin-top', 'margin-right', 'margin-bottom', 'margin-left', 'margin-block', 'margin-inline', 'padding', 'padding-top', 'padding-right', 'padding-bottom', 'padding-left', 'padding-block', 'padding-inline',
  'width', 'height', 'min-width', 'min-height', 'max-width', 'max-height', 'inline-size', 'block-size', 'min-inline-size', 'min-block-size', 'max-inline-size', 'max-block-size',
  'top', 'right', 'bottom', 'left', 'inset', 'gap', 'row-gap', 'column-gap', 'font', 'font-size', 'font-weight', 'font-family', 'line-height', 'letter-spacing', 'z-index', 'opacity',
  'transform', 'transition', 'animation', 'flex', 'order', 'display', 'position', 'cursor',
]);

/** Property names a `transition` / `transition-property` may name. */
const TRANSITION_PROPS = new Set(['all', 'opacity', 'transform', 'color', 'background', 'background-color', 'border-color', 'border', 'box-shadow', 'outline-color', 'outline-offset', 'fill', 'stroke', 'visibility', 'inline-size', 'block-size', 'width', 'height', 'translate', 'rotate', 'scale', 'filter', 'display', 'overlay', 'inset-inline-start', 'inset-inline-end']);

/** Words a media query may use. A NUMBER in a query is always a finding (a breakpoint is a token or nothing). */
const QUERY_WORDS = new Set(['and', 'or', 'not', 'only', 'all', 'screen', 'print', 'prefers-reduced-motion', 'prefers-color-scheme', 'prefers-contrast', 'prefers-reduced-transparency', 'forced-colors', 'hover', 'any-hover', 'pointer', 'any-pointer', 'orientation', 'reduce', 'no-preference', 'dark', 'light', 'more', 'less', 'custom', 'active', 'none', 'fine', 'coarse', 'landscape', 'portrait']);
const ALLOWED_AT_RULES = new Set(['@media', '@keyframes', '@layer', '@starting-style']);

const LENGTH_UNITS = new Set(['px', 'rem', 'em', 'ex', 'ch', 'vh', 'vw', 'vmin', 'vmax', 'vb', 'vi', 'svh', 'svw', 'dvh', 'dvw', 'lvh', 'lvw', 'pt', 'pc', 'cm', 'mm', 'in', 'cap', 'lh', 'rlh', 'q']);
const TIME_UNITS = new Set(['s', 'ms']);
const NEUTRAL_UNITS = new Set(['%', 'deg', 'grad', 'rad', 'turn', 'fr', 'x', 'dppx', 'dpi', 'dpcm']);

const isZero = (n: string): boolean => /^[+-]?0*\.?0*(?:e[+-]?\d+)?$/i.test(n) && /0/.test(n);

/**
 * Properties that TAKE a colour (alone or inside a shorthand): an unknown identifier there is reported as a raw colour. An explicit
 * list, not a prefix match: `stroke-linecap: round` and `outline-style: dashed` are keywords of other properties.
 */
export const COLOUR_PROPS: ReadonlySet<string> = new Set([
  'color', 'background', 'background-color', 'border', 'border-color', 'border-top', 'border-right', 'border-bottom', 'border-left', 'border-block', 'border-inline',
  'border-block-start', 'border-block-end', 'border-inline-start', 'border-inline-end', 'outline', 'outline-color', 'fill', 'stroke', 'caret-color', 'accent-color',
  'text-decoration', 'text-decoration-color', 'text-emphasis-color', 'column-rule', 'column-rule-color', 'stop-color', 'flood-color', 'lighting-color', 'box-shadow', 'text-shadow',
  'scrollbar-color', '-webkit-text-fill-color', '-webkit-text-stroke-color', '-webkit-tap-highlight-color',
]);
const BORDER_COLOUR = /^border-(?:top|right|bottom|left|block|inline)(?:-(?:start|end))?-color$/;
export function colourProp(prop: string): boolean {
  return COLOUR_PROPS.has(prop) || BORDER_COLOUR.test(prop);
}

const TOKEN = /\s+|(?<hex>#[0-9a-fA-F]+)|(?<num>[+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?)(?<unit>%|[A-Za-z]+)?|(?<ident>-{0,2}[A-Za-z_][\w-]*)(?<call>\()?|(?<str>"[^"]*"|'[^']*')|(?<punct>[(),/*+-])|(?<other>.)/gy;
interface Tok {
  readonly kind: 'hex' | 'num' | 'ident' | 'call' | 'str' | 'punct' | 'other';
  readonly text: string;
  readonly unit: string;
}
function tokenize(value: string): Tok[] {
  const out: Tok[] = [];
  TOKEN.lastIndex = 0;
  for (let m = TOKEN.exec(value); m !== null; m = TOKEN.exec(value)) {
    const g = m.groups ?? {};
    if (g['hex'] !== undefined) out.push({ kind: 'hex', text: g['hex'], unit: '' });
    else if (g['num'] !== undefined) out.push({ kind: 'num', text: g['num'], unit: (g['unit'] ?? '').toLowerCase() });
    else if (g['ident'] !== undefined) out.push({ kind: g['call'] !== undefined ? 'call' : 'ident', text: g['ident'], unit: '' });
    else if (g['str'] !== undefined) out.push({ kind: 'str', text: g['str'], unit: '' });
    else if (g['punct'] !== undefined) out.push({ kind: 'punct', text: g['punct'], unit: '' });
    else if (g['other'] !== undefined) out.push({ kind: 'other', text: g['other'], unit: '' });
    if (m[0].length === 0) TOKEN.lastIndex++;
  }
  return out;
}

export interface ValueContext {
  /** Every `--ds-*` variable the theme contract offers. */
  readonly known: ReadonlySet<string>;
  /** `@keyframes` names declared in the same stylesheet (an `animation` may name them). */
  readonly keyframes?: ReadonlySet<string>;
  /** The declaration sits inside `@media (... forced-colors: active ...)`: CSS system colours are allowed in a colour property. Set by `declValueFindings`. */
  readonly forcedColors?: boolean;
}

/** CSS Color 4 system colours, lower-case. The DEPRECATED ones (ActiveBorder, ButtonHighlight, Window, WindowText, Menu, ThreeD*, ...) are deliberately absent: banned everywhere. */
export const SYSTEM_COLOURS: ReadonlySet<string> = new Set([
  'accentcolor', 'accentcolortext', 'activetext', 'buttonborder', 'buttonface', 'buttontext', 'canvas', 'canvastext', 'field', 'fieldtext',
  'graytext', 'highlight', 'highlighttext', 'linktext', 'mark', 'marktext', 'selecteditem', 'selecteditemtext', 'visitedtext',
]);

/** True when some enclosing at-rule is an `@media` that parseMedia accepts and that has the feature `(forced-colors: active)`. */
export function inForcedColors(atRules: readonly string[]): boolean {
  return atRules.some((a) => { const p = parseMedia(a); return p.ok && p.features.some((f) => f.name === 'forced-colors' && f.value === 'active'); });
}

/** `valueFindings` for a parsed declaration: the system-colour exemption applies when its at-rules put it inside forced-colors. */
export function declValueFindings(d: Decl, ctx: ValueContext): ValueFinding[] {
  return valueFindings(d.prop, d.value, { ...ctx, forcedColors: inForcedColors(d.atRules) });
}

/** The findings of one declaration's value under the allow-list grammar. `prop` is lower-case. */
export function valueFindings(prop: string, value: string, ctx: ValueContext): ValueFinding[] {
  const out: ValueFinding[] = [];
  const tokens = tokenize(value);
  const colour = colourProp(prop);
  const custom = prop.startsWith('--');
  const add = (rule: Rule, text: string): void => {
    out.push({ rule, text });
  };
  const skipToClose = (from: number): number => {
    let depth = 1;
    let k = from;
    while (k < tokens.length && depth > 0) {
      const t = tokens[k];
      if (t?.kind === 'call' || (t?.kind === 'punct' && t.text === '(')) depth++;
      if (t?.kind === 'punct' && t.text === ')') depth--;
      k++;
    }
    return k;
  };
  const frames: { math: boolean; scale: boolean }[] = [];
  for (let k = 0; k < tokens.length; k++) {
    const t = tokens[k];
    if (t === undefined) continue;
    const top = frames[frames.length - 1];
    if (t.kind === 'call') {
      const name = t.text.toLowerCase();
      if (name === 'var') {
        const arg = tokens[k + 1];
        const after = tokens[k + 2];
        if (arg?.kind !== 'ident' || !arg.text.startsWith('--')) add('raw-value', 'var() without a custom property name');
        else if (!arg.text.startsWith('--_') && !ctx.known.has(arg.text)) add('unknown-token', arg.text);
        if (after?.kind === 'punct' && after.text === ',') {
          add('raw-value', `a fallback in var(${arg?.text ?? ''}, ...)`);
          k = skipToClose(k + 1) - 1;
        } else k += 2;
      } else if (MATH_FUNCTIONS.has(name)) frames.push({ math: true, scale: false });
      else if (name === 'rect' && prop === 'clip') frames.push({ math: false, scale: false });
      else if (TRANSFORM_FUNCTIONS.has(name)) frames.push({ math: false, scale: name.startsWith('scale') });
      else {
        add(COLOUR_FUNCTIONS.has(name) ? 'raw-colour' : 'raw-value', `${t.text}(`);
        k = skipToClose(k + 1) - 1;
      }
    } else if (t.kind === 'punct' && t.text === '(') frames.push({ math: top?.math === true, scale: false });
    else if (t.kind === 'punct' && t.text === ')') frames.pop();
    else if (t.kind === 'hex') add('raw-colour', t.text);
    else if (t.kind === 'num') {
      const text = t.text + t.unit;
      if (t.unit === '') {
        const prev = tokens[k - 1];
        const next = tokens[k + 1];
        const factor = top?.math === true && ((prev?.kind === 'punct' && (prev.text === '*' || prev.text === '/')) || (next?.kind === 'punct' && next.text === '*'));
        if (!isZero(t.text) && !factor && !(top?.scale === true) && !((UNITLESS_OK.has(prop) || SVG_GEOMETRY_PROPS.has(prop)) && !TOKEN_ONLY.has(prop)) && !(custom && frames.length === 0)) add('raw-number', text);
      } else if (NEUTRAL_UNITS.has(t.unit)) continue;
      else if (TIME_UNITS.has(t.unit)) {
        if (!isZero(t.text)) add('raw-duration', text);
      } else if (LENGTH_UNITS.has(t.unit)) {
        if (!isZero(t.text) && !(HAIRLINE_PROPS.has(prop) && Math.abs(Number(t.text)) === 1 && t.unit === 'px' && top?.math !== true)) add('raw-length', text);
      } else add('raw-value', text);
    } else if (t.kind === 'ident') {
      const lower = t.text.toLowerCase();
      const wide = CSS_WIDE.includes(lower) || (prop === 'z-index' && lower === 'auto');
      const keyword = TOKEN_ONLY.has(prop) ? wide : KEYWORDS.has(lower);
      const named = (prop === 'animation' || prop === 'animation-name') && ctx.keyframes?.has(t.text) === true;
      const prop2 = (prop === 'transition' || prop === 'transition-property' || prop === 'will-change') && TRANSITION_PROPS.has(lower);
      const system = colour && ctx.forcedColors === true && SYSTEM_COLOURS.has(lower);
      if (keyword || named || prop2 || system) continue;
      add(colour ? 'raw-colour' : 'raw-value', t.text);
    } else if (t.kind === 'str') {
      if (prop !== 'content' && prop !== 'quotes') add('raw-value', 'a string');
    } else if (t.kind === 'other') add('raw-value', t.text);
    else if (t.kind === 'punct' && (t.text === '+' || t.text === '-' || t.text === '*') && top?.math !== true) add('raw-value', `operator ${t.text} outside calc()`);
  }
  return out;
}

/** The at-rule header findings: a number in a query, an identifier the query list does not know, an at-rule not allowed. */
export function preludeFindings(text: string): ValueFinding[] {
  const out: ValueFinding[] = [];
  const m = /^(@[\w-]+)\s*(.*)$/.exec(text);
  const name = (m?.[1] ?? '').toLowerCase();
  if (!ALLOWED_AT_RULES.has(name)) return [{ rule: 'raw-value', text: `the at-rule ${name}` }];
  if (name === '@keyframes' || name === '@layer' || name === '@starting-style') return out;
  const body = m?.[2] ?? '';
  for (const t of tokenize(body)) {
    if (t.kind === 'num') {
      if (t.unit === '' || LENGTH_UNITS.has(t.unit)) out.push({ rule: 'raw-length', text: t.text + t.unit });
      else if (TIME_UNITS.has(t.unit)) out.push({ rule: 'raw-duration', text: t.text + t.unit });
    } else if (t.kind === 'hex') out.push({ rule: 'raw-colour', text: t.text });
    else if (t.kind === 'ident' || t.kind === 'call') {
      if (!QUERY_WORDS.has(t.text.toLowerCase())) out.push({ rule: 'raw-value', text: t.text });
    }
  }
  return out;
}

/** `@keyframes` names of a parsed stylesheet. */
export function keyframeNames(p: Parsed): Set<string> {
  const out = new Set<string>();
  for (const x of p.preludes) {
    const m = /^@keyframes\s+([\w-]+)/i.exec(x.text);
    if (m?.[1] !== undefined) out.add(m[1]);
  }
  return out;
}

// ---- stylesheet contract (outline, motion): findings as plain strings, `<line> <what>`
const OUTLINE_PROPS = new Set(['outline', 'outline-style', 'outline-width', 'outline-color']);
/** What each part of an outline must look like to count as removed (`outline-style: none`, a zero width, a transparent colour). */
const partRemoves = (part: 'style' | 'width' | 'color', v: string): boolean => (part === 'style' ? v === 'none' || v === 'hidden' : part === 'width' ? /^0+(?:\.0+)?[a-z%]*$/.test(v) : v === 'transparent');
const STYLE_WORDS = new Set(['none', 'hidden', 'dotted', 'dashed', 'solid', 'double', 'groove', 'ridge', 'inset', 'outset', 'auto']);
type OutlinePart = 'style' | 'width' | 'color';
/** The parts a declaration sets; a shorthand sets all three (a part it does not name is reset: `''`, neither removed nor visible). */
function outlineParts(d: Decl): Partial<Record<OutlinePart, string>> {
  const v = d.value.toLowerCase().trim();
  if (d.prop === 'outline-style') return { style: v };
  if (d.prop === 'outline-width') return { width: v };
  if (d.prop === 'outline-color') return { color: v };
  const out: Record<OutlinePart, string> = { style: '', width: '', color: '' };
  for (const t of v.split(/\s+(?![^(]*\))/)) {
    if (STYLE_WORDS.has(t)) out.style = t;
    else if (/^(?:thin|medium|thick)$/.test(t) || /^\d*\.?\d+[a-z%]*$/.test(t) || (t.startsWith('var(') && t.includes('width'))) out.width = t;
    else out.color = t;
  }
  return out;
}
const removesOutline = (d: Decl): boolean => Object.entries(outlineParts(d)).some(([part, v]) => (part === 'style' || part === 'width' || part === 'color') && partRemoves(part, v));

/**
 * The EFFECTIVE outline of every selector, in cascade order within the file. Declarations (and rules) of an equal selector and
 * equal at-rule context are applied in source order: the later one wins, an `!important` one beats a later plain one, and a
 * longhand overrides only its own part of an earlier shorthand. An outline that is effectively removed (`none` or `hidden`
 * style, a zero width, a transparent colour: whichever declaration set it last) is a finding unless the same selector's effective
 * `box-shadow` is drawn from the focus token. `outline: ring; outline: none` in one rule, a later `.x:focus-visible {
 * outline-style: none }` and `outline-color: transparent` after a ring are all removals.
 */
export function outlineFindings(src: string): string[] {
  const { decls } = parseCss(stripCss(src));
  const out: string[] = [];
  const groups = new Map<string, Decl[]>();
  for (const d of decls) {
    if (!OUTLINE_PROPS.has(d.prop) && d.prop !== 'box-shadow') continue;
    const key = `${d.atRules.join('|')}\u0000${d.selector}`;
    groups.set(key, [...(groups.get(key) ?? []), d]);
  }
  for (const group of groups.values()) {
    const effective = new Map<OutlinePart, { v: string; d: Decl }>();
    let shadow: Decl | undefined;
    let shadowImportant = false;
    for (const d of group) {
      if (d.prop === 'box-shadow') {
        if (shadow === undefined || d.important || !shadowImportant) {
          shadow = d;
          shadowImportant = d.important;
        }
        continue;
      }
      for (const [part, v] of Object.entries(outlineParts(d))) {
        if (part !== 'style' && part !== 'width' && part !== 'color') continue;
        const was = effective.get(part);
        if (was === undefined || d.important || !was.d.important) effective.set(part, { v, d });
      }
    }
    const replaced = shadow !== undefined && shadow.value.toLowerCase().trim() !== 'none' && shadow.value.includes('var(--ds-color-border-focus)');
    if (replaced) continue;
    const seen = new Set<Decl>();
    for (const [part, { v, d }] of effective) {
      if (!partRemoves(part, v) || seen.has(d)) continue;
      seen.add(d);
      out.push(`${d.line} ${d.selector}: ${d.prop}: ${d.value}${d.important ? ' !important' : ''} removes the outline`);
    }
  }
  return out;
}

const zeroTime = (v: string): boolean => v.split(',').every((p) => /^\s*0+(?:\.0+)?(?:m?s)?\s*$/.test(p));
const offFor = (family: 'animation' | 'transition', d: Decl): boolean => {
  const v = d.value.toLowerCase().trim();
  if (d.prop === family) return /^none\b/.test(v);
  if (d.prop === `${family}-name` || d.prop === `${family}-property`) return v === 'none';
  if (d.prop === `${family}-duration`) return zeroTime(v);
  return false;
};
/** Read through parseMedia, so a prelude the browser floor refuses is never an off-switch: the prelude is exactly the reduce feature (a conjunction would narrow it), with no media type or `all` or `screen` (`print` would leave a screen user animated). */
const REDUCE_TYPES: ReadonlySet<string | null> = new Set([null, 'all', 'screen']);
const REDUCE = { test: (a: string): boolean => { const p = parseMedia(a); const f = p.ok ? p.features : []; return REDUCE_TYPES.has(p.ok ? p.type : null) && f.length === 1 && f[0]?.name === 'prefers-reduced-motion' && f[0].value === 'reduce'; } };
const NO_PREFERENCE = { test: (a: string): boolean => { const p = parseMedia(a); return p.ok && p.features.some((f) => f.name === 'prefers-reduced-motion' && f.value === 'no-preference'); } };

/**
 * Every `animation*` / `transition*` declaration (longhands included) outside a reduced-motion block needs, for the SAME
 * selector, a declaration inside `@media (prefers-reduced-motion: reduce)` that turns that family off (`none`, or a zero
 * duration). A declaration inside `(prefers-reduced-motion: no-preference)` is already conditional and is exempt.
 */
export function motionFindings(src: string): string[] {
  const { decls } = parseCss(stripCss(src));
  const out: string[] = [];
  for (const d of decls) {
    const family = d.prop.startsWith('animation') ? 'animation' : d.prop.startsWith('transition') ? 'transition' : null;
    if (family === null) continue;
    if (d.atRules.some((a) => REDUCE.test(a) || NO_PREFERENCE.test(a) || a.startsWith('@keyframes'))) continue;
    const off = decls.some((o) => o.selector === d.selector && o.atRules.length === 1 && REDUCE.test(o.atRules[0] ?? '') && offFor(family, o));
    if (!off) out.push(`${d.line} ${d.selector}: ${d.prop} has no ${family} off-switch under prefers-reduced-motion for the same selector`);
  }
  return out;
}

const isRing = (d: Decl): boolean => d.selector.includes(':focus-visible') && d.prop === 'outline' && d.value.includes('var(--ds-color-border-focus)') && !removesOutline(d);

/** A ring target that matches every element: nothing before the pseudo-class, `*`, or an `:is()` / `:where()` list with an empty or `*` item. */
function isUniversal(target: string): boolean {
  if (target === '' || target === '*') return true;
  const list = /^:(?:is|where)\((.*)\)$/s.exec(target);
  return list?.[1] !== undefined && splitTopLevel(list[1], ',').some((item) => isUniversal(item));
}

/** Declarations that carry the focus token in a `:focus-visible` rule with a visible (non-removing) outline, on a target that is not universal. */
export function focusRingOk(src: string): boolean {
  return focusRingTargets(src).length > 0;
}
/**
 * The compound selectors a stylesheet draws a focus ring on: for each `:focus-visible` rule whose outline comes from the focus token
 * (and is not a removal), the compound that carries the pseudo-class, with the pseudo-class taken off. `.a:focus-visible` gives `.a`;
 * `.a:focus-visible + .b` gives `.a` (the ring is drawn on `.b`, the element that takes focus is `.a`); `:is(.a, .b):focus-visible`
 * gives `:is(.a, .b)` (the list is one compound: the split on combinators does not look inside parentheses). A universal target (a
 * bare `:focus-visible`, `*:focus-visible`) is NOT a target: it would make every component pass the rule; `universalFocusRings` names it.
 */
export function focusRingTargets(src: string): string[] {
  return ringTargets(src).filter((t) => !isUniversal(t));
}
/**
 * The components whose stylesheet DOCUMENTS another component's as the source of its ring (an icon button is a Button and draws no
 * ring of its own). One pinned list: a new entry is a visible edit.
 */
export const RING_SOURCES: Readonly<Record<string, readonly string[]>> = { IconButton: ['Button'] };

/** The class prefix a component's own stylesheet uses: `Button` is `ds-button`, `IconButton` is `ds-icon-button`. */
export const classPrefixOf = (component: string): string => `ds-${component.replace(/([a-z0-9])([A-Z])/g, '$1-$2').toLowerCase()}`;

/** `:not(...)` groups taken out, so a class that only appears inside a negation does not count as the component's own. */
function withoutNegations(compound: string): string {
  let out = '';
  let depth = 0;
  for (let i = 0; i < compound.length; i += 1) {
    if (depth === 0 && compound.startsWith(':not(', i)) {
      depth = 1;
      i += ':not('.length - 1;
    } else if (depth > 0) {
      if (compound[i] === '(') depth += 1;
      if (compound[i] === ')') depth -= 1;
    } else out += compound[i];
  }
  return out;
}

/** A ring target is the component's own when it names one of its classes (outside a negation); an `:is()` list needs every item to. */
function isOwnedTarget(target: string, prefixes: readonly string[]): boolean {
  const list = /^:(?:is|where)\((.*)\)$/s.exec(target);
  if (list?.[1] !== undefined) return splitTopLevel(list[1], ',').every((item) => isOwnedTarget(item, prefixes));
  const bare = withoutNegations(target);
  return prefixes.some((prefix) => new RegExp(`\\.${prefix}(?![a-z0-9-])|\\.${prefix}(?:__|--)[a-z0-9-]+`).test(bare));
}

/**
 * The ring targets of a stylesheet that belong to the component (they name one of its classes, `prefixes`): the only ones that count
 * for it. A target that can match an element of ANOTHER component (a negation `:not(.x)`, a bare attribute `[class]`, an element
 * selector `button`, `*`) is a ring for everything it matches, so it is not a target; `foreignFocusRings` names it.
 */
export function ownFocusRingTargets(src: string, prefixes: readonly string[]): string[] {
  return focusRingTargets(src).filter((t) => isOwnedTarget(t, prefixes));
}
/**
 * The message of a foreign-ring finding. A ring on a CHILD element of the component's own class (`.ds-menu a:focus-visible`) is reported
 * too: the target is read from its last compound (`a`), which can match another component's elements. The way out is in the message.
 */
export const FOREIGN_RING_MESSAGE =
  "a focus ring on a selector that can match another component's elements (a ring on a child element of the component's own class, such as `.ds-menu a:focus-visible`, is reported too: put a class on that element and target the class, `.ds-menu__link:focus-visible`)";
/** The ring rules of a stylesheet whose target is not the component's own (universal ones included), as the selector text of each rule. */
export function foreignFocusRings(src: string, prefixes: readonly string[]): string[] {
  const { decls } = parseCss(stripCss(src));
  return decls.filter((d) => isRing(d) && ringTargetsOf(d.selector).some((t) => isUniversal(t) || !isOwnedTarget(t, prefixes))).map((d) => d.selector);
}

/** The universal ring targets a stylesheet declares (refused in a component stylesheet), as the selector text of each rule. */
export function universalFocusRings(src: string): string[] {
  const { decls } = parseCss(stripCss(src));
  return decls.filter((d) => isRing(d) && ringTargetsOf(d.selector).some(isUniversal)).map((d) => d.selector);
}
const ringTargets = (src: string): string[] => {
  const out = new Set<string>();
  for (const d of parseCss(stripCss(src)).decls) if (isRing(d)) for (const t of ringTargetsOf(d.selector)) out.add(t);
  return [...out];
};
function ringTargetsOf(selector: string): string[] {
  const out: string[] = [];
  for (const part of splitTopLevel(selector, ',')) {
    for (const compound of splitCompounds(part)) if (compound.includes(':focus-visible')) out.push(compound.replaceAll(':focus-visible', ''));
  }
  return out;
}
/** The compounds of one complex selector: split on whitespace and `+ > ~` outside parentheses and brackets. */
function splitCompounds(text: string): string[] {
  const out: string[] = [];
  let depth = 0;
  let current = '';
  const flush = (): void => {
    if (current !== '') out.push(current);
    current = '';
  };
  for (const ch of text.trim()) {
    if (ch === '(' || ch === '[') depth += 1;
    if (ch === ')' || ch === ']') depth -= 1;
    if (depth === 0 && (/\s/.test(ch) || ch === '+' || ch === '>' || ch === '~')) flush();
    else current += ch;
  }
  flush();
  return out;
}
function splitTopLevel(text: string, sep: string): string[] {
  const out: string[] = [];
  let depth = 0;
  let current = '';
  for (const ch of text) {
    if (ch === '(') depth += 1;
    if (ch === ')') depth -= 1;
    if (ch === sep && depth === 0) {
      out.push(current.trim());
      current = '';
    } else current += ch;
  }
  out.push(current.trim());
  return out.filter((x) => x !== '');
}
export function hasFocusVisibleRule(src: string): boolean {
  return parseCss(stripCss(src)).decls.some((d) => d.selector.includes(':focus-visible'));
}

/**
 * Physical properties a stylesheet may not use, so a control mirrors in a right-to-left page: the left/right sides of the box
 * model (`margin`, `padding`, `border` with its width, style and colour, `inset`, the scroll variants), the four physical corner
 * radii, and bare `left` / `right`. The logical names (`margin-inline-start`, `border-start-start-radius`, `inset-inline-end`) are the
 * way. There are no exemptions: no shipped stylesheet needs one. The x axis of a movement and `:dir()` are `directionFindings`' job.
 */
const PHYSICAL_PROP = /^(?:(?:margin|padding|border|inset|scroll-margin|scroll-padding)-(?:left|right)(?:-(?:width|style|color))?|border-(?:top|bottom)-(?:left|right)-radius|left|right)$/;
/** Declarations whose VALUE is a physical side: `text-align`, `float`, `clear` set to `left` or `right`. */
const PHYSICAL_VALUE_PROPS: ReadonlySet<string> = new Set(['text-align', 'float', 'clear']);

/** The space-separated top-level values of a declaration value (a `calc(1px + 2px)` or `var(--a, b)` is one value). */
function topLevelValues(value: string): string[] {
  const out: string[] = [];
  let depth = 0;
  let current = '';
  for (const ch of value) {
    if (ch === '(') depth += 1;
    if (ch === ')') depth -= 1;
    if (/\s/.test(ch) && depth === 0) {
      if (current !== '') out.push(current);
      current = '';
    } else current += ch;
  }
  if (current !== '') out.push(current);
  return out;
}
/** Box shorthands whose four values are top, right, bottom, left: a different right and left is a physical side. */
const FOUR_SIDE_SHORTHANDS: ReadonlySet<string> = new Set(['margin', 'padding', 'inset', 'scroll-margin', 'scroll-padding', 'border-width', 'border-style', 'border-color']);
/** `border-radius` lists, per axis, as the corners top-left, top-right, bottom-right, bottom-left. */
function radiusCorners(list: string): [string, string, string, string] | undefined {
  const v = topLevelValues(list);
  const [a, b, c, d] = v;
  if (a === undefined || v.length > 4) return undefined;
  if (v.length === 1) return [a, a, a, a];
  if (b === undefined) return undefined;
  if (v.length === 2) return [a, b, a, b];
  if (c === undefined) return undefined;
  if (v.length === 3) return [a, b, c, b];
  return d === undefined ? undefined : [a, b, c, d];
}
const VENDOR_SIDE = /^-(?:webkit|moz|ms|o)-(?:left|right)$/;

export function physicalFindings(src: string): string[] {
  const out: string[] = [];
  for (const d of parseCss(stripCss(src)).decls) {
    const prop = d.prop.toLowerCase();
    const value = d.value.toLowerCase().replace(/!important/g, '').trim();
    const at = `${d.line} ${d.selector}: ${d.prop}`;
    if (PHYSICAL_PROP.test(prop)) out.push(`${at} is a physical property: use the logical one`);
    else if (PHYSICAL_VALUE_PROPS.has(prop) && (value === 'left' || value === 'right' || (prop === 'text-align' && VENDOR_SIDE.test(value)))) out.push(`${at}: ${d.value} is physical: use start / end (or inline-start / inline-end)`);
    else if (FOUR_SIDE_SHORTHANDS.has(prop)) {
      const v = topLevelValues(value);
      if (v.length === 4 && v[1] !== v[3]) out.push(`${at}: ${d.value} gives the right and the left side different values: use the logical longhands`);
    } else if (prop === 'border-radius') {
      const [horizontal = '', vertical = horizontal] = value.split('/');
      const h = radiusCorners(horizontal);
      const v = radiusCorners(vertical);
      const asymmetric = (c: [string, string, string, string] | undefined): boolean => c !== undefined && (c[0] !== c[1] || c[3] !== c[2]);
      if (asymmetric(h) || asymmetric(v)) out.push(`${at}: ${d.value} rounds the left and right corners differently: use border-start-start-radius and its three siblings`);
    }
  }
  return out;
}

/**
 * Direction without a direction selector. `:dir()` is refused: a consumer's production build may lower it to a `:lang()` list, so the
 * mirror would then follow the page language instead of the `dir` attribute. A movement on the x axis is physical (it does not
 * mirror), which is why a selector was ever needed; position with layout that is logical by construction instead (`inset-inline-start`,
 * `margin-inline-start`, `justify-content: flex-end`).
 *
 * Refused: `translate` whose first (x) value is not a literal zero (`translate: 1px`, `translate: var(--x) 0`, `translate: 50% 0`);
 * in `transform`: `translateX(a)`, `translate(a[, b])` and `translate3d(a, b, c)` with `a` not a literal zero, and `matrix(...)` /
 * `matrix3d(...)` (their x offset cannot be read without evaluating them). Accepted: `none`, a literal-zero x with any y
 * (`translate: 0 12px`, `transform: translateY(2px)`, `translate(0, 2px)`), `rotate`, `scale`, `skew`.
 */
export interface DirectionExemption {
  /** The declaration's selector, as written. */
  readonly selector: string;
  /** The declaration, as `prop: value` in lower case with single spaces. */
  readonly declaration: string;
  /** Why this movement is the same in both directions. */
  readonly reason: string;
}
/** The ONE list of x-axis movements allowed. Empty: no shipped stylesheet needs one. */
export const X_AXIS_EXEMPTIONS: readonly DirectionExemption[] = [];

const LITERAL_ZERO = /^[+-]?(?:0+\.?0*|\.0+)(?:[a-z%]+)?$/;
const TRANSLATING_FUNCTIONS: ReadonlySet<string> = new Set(['translatex', 'translate', 'translate3d', 'matrix', 'matrix3d']);

/** Each `name(args)` of a transform list, with its top-level comma-separated arguments (nested calls stay whole). */
function transformCalls(value: string): Array<{ name: string; args: string[] }> {
  const out: Array<{ name: string; args: string[] }> = [];
  const re = /([a-z0-9]+)\(/g;
  let m: RegExpExecArray | null;
  while ((m = re.exec(value)) !== null) {
    let depth = 1;
    let i = re.lastIndex;
    const args: string[] = [];
    let current = '';
    while (i < value.length && depth > 0) {
      const ch = value.charAt(i);
      if (ch === '(') depth += 1;
      if (ch === ')') depth -= 1;
      if (depth === 0) break;
      if (ch === ',' && depth === 1) {
        args.push(current.trim());
        current = '';
      } else current += ch;
      i += 1;
    }
    args.push(current.trim());
    out.push({ name: (m[1] ?? '').toLowerCase(), args });
    re.lastIndex = i + 1;
  }
  return out;
}

export function directionFindings(src: string, exemptions: readonly DirectionExemption[] = X_AXIS_EXEMPTIONS): string[] {
  const out: string[] = [];
  for (const d of parseCss(stripCss(src)).decls) {
    const prop = d.prop.toLowerCase();
    const value = d.value.toLowerCase().replace(/!important/g, '').replace(/\s+/g, ' ').trim();
    const at = `${d.line} ${d.selector}: ${d.prop}`;
    if (/:dir\(/i.test(d.selector)) out.push(`${at}: a :dir() selector is refused: a production build may lower it to a :lang() list, which follows the page language, not the dir attribute. Use a logical property (inset-inline-start, margin-inline-start) or flex layout`);
    let bad = false;
    if (prop === 'translate') {
      const x = topLevelValues(value)[0];
      bad = x !== undefined && x !== 'none' && !LITERAL_ZERO.test(x);
    } else if (prop === 'transform' || prop.startsWith('--')) {
      // A custom property is refused when its VALUE holds an x-axis translate function: `--m: translateX(4px); transform: var(--m)` is the
      // same movement, and a value that is only a var(...) is not followed (the variable's own declaration is where it is refused).
      bad = transformCalls(value).some((c) => TRANSLATING_FUNCTIONS.has(c.name) && (c.name.startsWith('matrix') || !LITERAL_ZERO.test(c.args[0] ?? '')));
    }
    if (bad && !exemptions.some((e) => e.selector === d.selector && e.declaration === `${prop}: ${value}`)) {
      out.push(`${at}: ${d.value} moves on the x axis, which does not mirror in a right-to-left page and may not be fixed with :dir(): use inset-inline-start, margin-inline-start or flex layout (a vertical-only movement, translate: 0 <y>, is fine)`);
    }
  }
  return out;
}
