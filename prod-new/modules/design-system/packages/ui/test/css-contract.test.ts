// provenance: candidate; ttl: 2027-06-30; subject: stylesheet contract of every component (the focus-ring recogniser is tried here; the rule that an interactive component has one is test/interactive.test.tsx), no removed outline, every animation and transition switched off under reduced motion
// @vitest-environment node
import { existsSync, readFileSync, readdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { cssFindings } from './rules.ts';
import { declValueFindings, directionFindings, focusRingOk, hasFocusVisibleRule, motionFindings, outlineFindings, parseCss, physicalFindings, stripCss, X_AXIS_EXEMPTIONS } from './css.ts';

const components = join(dirname(fileURLToPath(import.meta.url)), '..', 'src', 'components');
const names = readdirSync(components, { withFileTypes: true }).filter((d) => d.isDirectory()).map((d) => d.name).sort();
const read = (name: string, ext: string): string => {
  const file = join(components, name, `${name}.${ext}`);
  const alt = join(components, name, `${name}.module.css`);
  return readFileSync(existsSync(file) ? file : alt, 'utf8');
};

describe('stylesheet contract', () => {
  it('there are components to check', () => {
    expect(names).toContain('Button');
  });

  for (const name of names) {
    const sheet = read(name, 'css');

    it(`${name}: no focus outline is removed without a replacement`, () => {
      expect(outlineFindings(sheet)).toEqual([]);
    });

    it(`${name}: only logical properties (no left / right side, no physical corner, no text-align: left)`, () => {
      expect(physicalFindings(sheet)).toEqual([]);
    });

    it(`${name}: no :dir() selector and no x-axis translate (the thumb of a Switch follows the inline direction by layout)`, () => {
      expect(directionFindings(sheet)).toEqual([]);
    });

    it(`${name}: every animation and transition is switched off under prefers-reduced-motion, for the same selector`, () => {
      expect(motionFindings(sheet)).toEqual([]);
    });
  }

  it('Button has a rule for every variant and size class of its contract', () => {
    const sheet = read('Button', 'css');
    for (const c of ['primary', 'secondary', 'destructive', 'sm', 'lg', 'xl', 'loading']) expect(sheet).toContain(`.ds-button--${c}`);
    expect(sheet).toContain('.ds-button:disabled');
  });
});

describe('the stylesheet parser reads declarations, not lines', () => {
  it('finds a last declaration without a semicolon, nested rules, and the at-rules around a declaration', () => {
    const p = parseCss(stripCss('.a { color: red; margin: 0 } @media (prefers-reduced-motion: reduce) { .a:hover { transition: none } }'));
    expect(p.decls.map((d) => `${d.selector}|${d.prop}|${d.value}|${d.atRules.join('>')}`)).toEqual([
      '.a|color|red|',
      '.a|margin|0|',
      '.a:hover|transition|none|@media (prefers-reduced-motion: reduce)',
    ]);
  });

  it('a comment or a string cannot hide or fake a declaration', () => {
    expect(parseCss(stripCss('.a { /* outline: none; */ content: "outline: none;"; }')).decls.map((d) => d.prop)).toEqual(['content']);
  });
});

describe('outline: any removal without a visible replacement in the same rule is a finding', () => {
  const bad = [
    '.a { outline: none; }',
    '.a { outline: 0; }',
    '.a { outline: 0px }',
    '.a { outline: none !important; }',
    '.a { outline: none !important }',
    '.a { outline-style: none; }',
    '.a { outline-width: 0; }',
    '.a { outline-width: 0px !important }',
    '.a:focus { outline-color: transparent }',
    '.a:focus { outline: var(--ds-border-width-medium) solid transparent; }',
    '.a:focus-visible { outline: none }',
    '.a { color: inherit; outline: none }',
    '.a:focus { outline: none; box-shadow: none; }',
    '.a:focus { outline: none; box-shadow: 0 0 0 var(--ds-border-width-medium) var(--ds-color-border-default); }',
    '@media (prefers-contrast: more) { .a { outline: none; } } .a { outline: var(--ds-border-width-medium) solid var(--ds-color-border-focus); }',
  ];
  const good = [
    '.a:focus-visible { outline: var(--ds-border-width-medium) solid var(--ds-color-border-focus); }',
    '.a { outline: none; box-shadow: 0 0 0 var(--ds-border-width-medium) var(--ds-color-border-focus); }',
    '.a { outline: none; outline: var(--ds-border-width-medium) solid var(--ds-color-border-focus); }',
    '.a { margin: 0; }',
    '.a { content: "outline: none"; }',
    '.a:focus { outline: var(--ds-border-width-medium) solid transparent; box-shadow: 0 0 0 var(--ds-border-width-medium) var(--ds-color-border-focus); }',
  ];
  for (const [n, src] of bad.entries()) it(`bad #${n + 1}: ${src}`, () => expect(outlineFindings(src).length).toBeGreaterThan(0));
  for (const [n, src] of good.entries()) it(`good #${n + 1}: ${src}`, () => expect(outlineFindings(src)).toEqual([]));
});

describe('motion: any animation or transition needs an off-switch for the SAME selector under reduced motion', () => {
  const reduce = '@media (prefers-reduced-motion: reduce)';
  const bad = [
    '.a { animation: x var(--ds-motion-duration-slower) var(--ds-motion-easing-linear) infinite; }',
    '.a { transition: opacity var(--ds-motion-duration-fast); }',
    '.a { transition-duration: var(--ds-motion-duration-fast); }',
    '.a { animation-name: x; }',
    '.a { animation-duration: var(--ds-motion-duration-slow) }',
    `.a { animation: x var(--ds-motion-duration-slow); } ${reduce} { .b { animation: none; } }`,
    `.a { animation: x var(--ds-motion-duration-slow); } ${reduce} { .a { color: inherit; } }`,
    `.a { animation: x var(--ds-motion-duration-slow); } ${reduce} { .a { transition: none; } }`,
    `.a { transition: opacity var(--ds-motion-duration-fast); } ${reduce} { .a { animation: none; } }`,
    `.a { transition: opacity var(--ds-motion-duration-fast); } ${reduce} { .a { transition-duration: var(--ds-motion-duration-fast); } }`,
    '.a { animation: x var(--ds-motion-duration-slow); } @media (prefers-contrast: more) { .a { animation: none; } }',
    `.a { animation: x var(--ds-motion-duration-slow); } ${reduce} { .b .a { animation: none; } }`,
  ];
  const good = [
    `.a { animation: x var(--ds-motion-duration-slow); } ${reduce} { .a { animation: none; } }`,
    `.a { animation: x var(--ds-motion-duration-slow); } ${reduce} { .a { animation-name: none } }`,
    `.a { animation: x var(--ds-motion-duration-slow); } ${reduce} { .a { animation-duration: 0s; } }`,
    `.a { transition: opacity var(--ds-motion-duration-fast); } ${reduce} { .a { transition: none !important } }`,
    `.a { transition: opacity var(--ds-motion-duration-fast); } ${reduce} { .a { transition-duration: 0s; } }`,
    `.a { transition-property: opacity; } ${reduce} { .a { transition-property: none; } }`,
    `.a { animation: x var(--ds-motion-duration-slow); transition: opacity var(--ds-motion-duration-fast); } ${reduce} { .a { animation: none; transition: none; } }`,
    '@media (prefers-reduced-motion: no-preference) { .a { animation: x var(--ds-motion-duration-slow); } }',
    '.a { margin: 0; }',
  ];
  for (const [n, src] of bad.entries()) it(`bad #${n + 1}: ${src}`, () => expect(motionFindings(src).length).toBeGreaterThan(0));
  for (const [n, src] of good.entries()) it(`good #${n + 1}: ${src}`, () => expect(motionFindings(src)).toEqual([]));
});

describe('focus ring: a visible outline from the focus token on a :focus-visible rule', () => {
  it('is found when present and not when the ring is removed, drawn from another token, or on another pseudo-class', () => {
    expect(focusRingOk('.a:focus-visible { outline: var(--ds-border-width-medium) solid var(--ds-color-border-focus); }')).toBe(true);
    expect(focusRingOk('.a:focus-visible { outline: none; }')).toBe(false);
    expect(focusRingOk('.a:focus-visible { outline: var(--ds-border-width-medium) solid var(--ds-color-border-default); }')).toBe(false);
    expect(focusRingOk('.a:focus { outline: var(--ds-border-width-medium) solid var(--ds-color-border-focus); }')).toBe(false);
    expect(hasFocusVisibleRule('.a:focus { color: inherit; }')).toBe(false);
  });
});

describe('outline: the EFFECTIVE outline per selector in cascade order, not the presence of a ring somewhere in the block', () => {
  const RING = 'var(--ds-border-width-medium) solid var(--ds-color-border-focus)';
  const bad = [
    `.a { outline: ${RING}; outline: none; }`,
    `.a:focus-visible { outline: ${RING}; } .a:focus-visible { outline-style: none; }`,
    `.a:focus-visible { outline: ${RING}; outline-color: transparent; }`,
    `.a { outline: ${RING}; outline-width: 0; }`,
    `.a { outline: none !important; outline: ${RING}; }`,
    `.a { outline: ${RING}; } .a { outline: 0 }`,
    `.a { outline: none; box-shadow: 0 0 0 var(--ds-border-width-medium) var(--ds-color-border-focus); box-shadow: none; }`,
  ];
  const good = [
    '.a { outline: none; outline-style: solid; outline-width: var(--ds-border-width-medium); outline-color: var(--ds-color-border-focus); }',
    '.a { outline-style: none; outline-style: solid; }',
    '.a { outline-color: transparent; outline-color: var(--ds-color-border-focus); }',
    `.a { outline: none; } .a { outline: ${RING}; }`,
    `.a { outline: ${RING} !important; outline: none; }`,
    '.a { outline: none; box-shadow: none; box-shadow: 0 0 0 var(--ds-border-width-medium) var(--ds-color-border-focus); }',
    `.a { outline: ${RING}; } .a:hover { outline: none; box-shadow: 0 0 0 var(--ds-border-width-medium) var(--ds-color-border-focus); }`,
  ];
  for (const [n, src] of bad.entries()) it(`bad #${n + 1}: ${src}`, () => expect(outlineFindings(src).length).toBeGreaterThan(0));
  for (const [n, src] of good.entries()) it(`good #${n + 1}: ${src}`, () => expect(outlineFindings(src)).toEqual([]));
});

describe('the logical-properties rule refuses every physical form', () => {
  const refused = [
    'margin-left: 0', 'margin-right: 0', 'padding-left: 0', 'padding-right: 0', 'border-left: 0', 'border-right: 0',
    'border-left-width: 0', 'border-right-style: none', 'border-left-color: red', 'inset-left: 0', 'inset-right: 0',
    'scroll-margin-left: 0', 'scroll-padding-right: 0', 'border-top-left-radius: 0', 'border-top-right-radius: 0',
    'border-bottom-left-radius: 0', 'border-bottom-right-radius: 0', 'left: 0', 'right: 0',
    'text-align: left', 'text-align: right', 'float: left', 'float: right', 'clear: left', 'clear: right', 'text-align: LEFT !important', 'MARGIN-LEFT: 0',
  ];
  for (const decl of refused) {
    it(`refuses ${decl}`, () => {
      expect(physicalFindings(`.a { color: red; ${decl}; }`)).toHaveLength(1);
    });
  }

  const refusedShorthands = [
    'margin: 0 0 0 1rem', 'padding: 0 1rem 0 0', 'inset: 0 auto 0 0', 'border-width: 0 1px 0 0', 'border-style: none none none solid', 'border-color: red red red blue',
    'scroll-margin: 0 1px 0 0', 'margin: 0 calc(1px + 2px) 0 0', 'border-radius: 4px 0 0 4px', 'border-radius: 4px 0 4px 0', 'border-radius: 4px 0', 'border-radius: 4px 0 2px', 'border-radius: 0 4px 4px 0', 'border-radius: 4px / 2px 0 0 2px',
    'text-align: -webkit-left', 'text-align: -moz-right', 'padding: 0 1rem 0 0 !important',
  ];
  for (const decl of refusedShorthands) {
    it(`refuses the shorthand ${decl}`, () => {
      expect(physicalFindings(`.a { ${decl}; }`)).toHaveLength(1);
    });
  }

  it('accepts the shorthands that are symmetric left to right', () => {
    const ok = [
      'margin: 0', 'margin: 0 1rem', 'margin: 0 1rem 2rem', 'margin: 1px 2px 3px 2px', 'padding: var(--a) var(--b) var(--a) var(--b)', 'inset: 0 auto', 'inset: 0 auto 0 auto',
      'border-width: 1px 0 1px 0', 'border-radius: 4px', 'border-radius: 4px 4px 2px 2px / 1px 1px 3px 3px',
      'border-radius: 4px 4px 3px 3px', 'border-radius: 50% / 10%', 'margin: 0 calc(1px + 2px) 0 calc(1px + 2px)',
    ];
    for (const decl of ok) expect(physicalFindings(`.a { ${decl}; }`), decl).toEqual([]);
  });

  it('accepts the logical forms and the values that are not physical', () => {
    const ok = 'margin-inline-start: 0; padding-inline: 0; border-inline-start-width: 0; inset-inline-end: 0; inset: 0; border-start-start-radius: 0; border-radius: 0; text-align: start; text-align: center; float: inline-start; clear: both; top: 0; bottom: 0; translate: 1px';
    expect(physicalFindings(`.a { ${ok}; }`)).toEqual([]);
  });

  it('reads declarations, not text: a comment, a string and a selector are not findings, a nested or at-rule one is', () => {
    expect(physicalFindings('.left { content: "margin-left: 0"; /* right: 0 */ }')).toEqual([]);
    expect(physicalFindings('@media (min-width: 1px) { .a:dir(rtl) { margin-right: 0 } }')).toHaveLength(1);
  });
});

describe('the direction rule refuses :dir() and an x-axis movement', () => {
  const refused = [
    '.a:dir(rtl) { color: red }', '.a:DIR(ltr) { color: red }', '@media (min-width: 1px) { .a:dir(rtl) { color: red } }',
    '.a { translate: 1px }', '.a { translate: 1px 0 }', '.a { translate: var(--x) 0 }', '.a { translate: 50% 0 }', '.a { translate: calc(0px) 0 }', '.a { translate: -1px 4px 0 !important }',
    '.a { transform: translateX(1px) }', '.a { transform: translatex(0) translateX(2px) }', '.a { transform: translate(1px) }', '.a { transform: translate(1px, 0) }', '.a { transform: translate3d(1px, 0, 0) }',
    '.a { transform: rotate(1deg) translate(calc(var(--s) * -1), 0) }', '.a { transform: matrix(1, 0, 0, 1, 0, 0) }', '.a { transform: matrix3d(1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1) }',
    '@keyframes k { to { transform: translateX(100%) } }',
  ];
  for (const css of refused) {
    it(`refuses ${css}`, () => {
      expect(directionFindings(css)).toHaveLength(1);
    });
  }

  it('says why a :dir() selector is refused and what to use', () => {
    const [finding = ''] = directionFindings('.a:dir(rtl) { color: red }');
    expect(finding).toContain(':lang()');
    expect(finding).toContain('inset-inline-start');
  });

  const accepted = [
    '.a { translate: 0 12px }', '.a { translate: 0 0 }', '.a { translate: 0px var(--y) }', '.a { translate: none }', '.a { translate: 0% 50% }',
    '.a { transform: translateY(2px) }', '.a { transform: translate(0, 2px) }', '.a { transform: translate(0px) }', '.a { transform: translate3d(0, 1px, 2px) }',
    '.a { transform: rotate(360deg) }', '.a { transform: scale(2) skew(1deg) }', '.a { transform: none }',
    '.a { inset-inline-start: var(--x) }', '.a { margin-inline-start: auto }', '.dir { content: ":dir(rtl)"; /* translate: 1px */ }', '.a:lang(ar) { color: red }',
  ];
  for (const css of accepted) {
    it(`accepts ${css}`, () => {
      expect(directionFindings(css), css).toEqual([]);
    });
  }

  it('the one exemption list is empty today, and an entry exempts exactly its selector and declaration', () => {
    expect(X_AXIS_EXEMPTIONS).toEqual([]);
    const css = '.a { translate: 1px 0 } .b { translate: 1px 0 }';
    const entry = { selector: '.a', declaration: 'translate: 1px 0', reason: 'a test' };
    expect(directionFindings(css)).toHaveLength(2);
    expect(directionFindings(css, [entry])).toHaveLength(1);
    expect(directionFindings('.a { translate: 2px 0 }', [entry])).toHaveLength(1);
  });

  it('the Switch thumb is placed from the inline start', () => {
    const sheet = read('Switch', 'css');
    expect(sheet).toContain('inset-inline-start');
    expect(sheet).not.toMatch(/translate|:dir\(/);
  });
});

describe('the direction rule follows an x-axis movement hidden in a custom property', () => {
  const refused = [
    ':root { --m: translateX(4px) } .a { transform: var(--m) }',
    '.a { --m: translate(var(--x), 0); transform: var(--m) }',
    '.a { --m: matrix(1, 0, 0, 1, 4, 0) }',
    '.a { --m: rotate(1deg) translate3d(2px, 0, 0) }',
  ];
  for (const css of refused) {
    it(`refuses ${css}`, () => {
      expect(directionFindings(css), css).toHaveLength(1);
    });
  }
  for (const css of ['.a { --m: translateY(4px); transform: var(--m) }', '.a { --m: translateX(0) }', '.a { --gap: 4px; margin-inline-start: var(--gap) }', '.a { transform: var(--m) }']) {
    it(`accepts ${css}`, () => {
      expect(directionFindings(css), css).toEqual([]);
    });
  }
});

describe('motion: the off-switch is read through the same parsed media query the browser floor refuses from', () => {
  const sheet = (query: string): string => `.a { animation: x var(--ds-motion-duration-slow); } ${query} { .a { animation: none; } }`;
  it.each([
    '@media (prefers-reduced-motion: reduce) or (forced-colors: active)',
    '@media not (prefers-reduced-motion: reduce)',
    '@media (prefers-reduced-motion: reduce), print',
    '@media (prefers-reduced-motion: reduce) and (forced-colors: active)',
    '@media only screen and (prefers-reduced-motion: reduce)',
  ])('%s is not an off-switch (the floor refuses it, or it narrows the switch)', (query) => {
    expect(motionFindings(sheet(query)).length).toBeGreaterThan(0);
  });
  it.each(['@media (prefers-reduced-motion: reduce)', '@media (prefers-reduced-motion:reduce)', '@media screen and (prefers-reduced-motion: reduce)', '@media (PREFERS-REDUCED-MOTION: REDUCE)'])('%s is the off-switch', (query) => {
    expect(motionFindings(sheet(query))).toEqual([]);
  });
});

describe('motion: the off-switch counts only when it reaches a reduced-motion user on screen', () => {
  const base = '.a { animation: x var(--ds-motion-duration-slow); }';
  it.each([
    ['a print-only media type', `${base} @media print and (prefers-reduced-motion: reduce) { .a { animation: none; } }`],
    ['an @media inside an unrelated @media', `${base} @media (min-width: 9999em) { @media (prefers-reduced-motion: reduce) { .a { animation: none; } } }`],
    ['an @media inside @supports', `${base} @supports (display: grid) { @media (prefers-reduced-motion: reduce) { .a { animation: none; } } }`],
  ])('%s is not an off-switch', (_name, css) => {
    expect(motionFindings(css).length).toBeGreaterThan(0);
  });
  it.each(['@media all and (prefers-reduced-motion: reduce)', '@media (prefers-reduced-motion: reduce)'])('%s is the off-switch', (query) => {
    expect(motionFindings(`${base} ${query} { .a { animation: none; } }`)).toEqual([]);
  });
  it('a declaration in a print-only reduce block does not stand in for the switch either', () => {
    expect(motionFindings('@media print and (prefers-reduced-motion: reduce) { .a { animation: x 1s; } }').length).toBeGreaterThan(0);
  });
});

// provenance: candidate; ttl: 2027-06-30; subject: CSS system colours are allowed only inside @media (forced-colors: active); deprecated keywords stay banned
describe('system colours: allowed only inside (forced-colors: active)', () => {
  const rules = (src: string): string[] => parseCss(stripCss(src)).decls.flatMap((d) => declValueFindings(d, { known: new Set<string>() }).map((f) => f.rule));
  const fill = (media: string): string => (media === '' ? '.a { background-color: Highlight; }' : `${media} { .a { background-color: Highlight; } }`);
  const passes: Array<[string, string]> = [
    ['Highlight inside forced-colors', '@media (forced-colors: active)'],
    ['inside reduced-motion and forced-colors', '@media (prefers-reduced-motion: reduce) and (forced-colors: active)'],
    ['forced-colors nested inside print', '@media print and (forced-colors: active)'],
    ['inside forced-colors and reduced-motion', '@media screen and (forced-colors: active) and (prefers-reduced-motion: reduce)'],
  ];
  const fails: Array<[string, string]> = [
    ['at top level', ''],
    ['inside prefers-reduced-motion', '@media (prefers-reduced-motion: reduce)'],
    ['inside not (forced-colors: active)', '@media not (forced-colors: active)'],
    ['a comma list, forced-colors first', '@media (forced-colors: active), (prefers-reduced-motion: reduce)'],
    ['a comma list, forced-colors last', '@media (prefers-reduced-motion: reduce), (forced-colors: active)'],
    ['only screen and (forced-colors: active)', '@media only screen and (forced-colors: active)'],
    ['not all and (forced-colors: active)', '@media not all and (forced-colors: active)'],
    ['inside forced-colors: none', '@media (forced-colors: none)'],
  ];
  for (const [n, m] of passes) it(`passes: ${n}`, () => expect(rules(fill(m))).toEqual([]));
  for (const [n, m] of fails) it(`fails: ${n}`, () => expect(rules(fill(m))).toEqual(['raw-colour']));
  it('every CSS Color 4 system colour passes inside forced-colors, in any case', () => {
    for (const c of ['Highlight', 'CanvasText', 'Canvas', 'ButtonText', 'ButtonFace', 'ButtonBorder', 'LinkText', 'GrayText', 'HighlightText', 'Mark', 'MarkText', 'AccentColor', 'AccentColorText', 'Field', 'FieldText', 'VisitedText', 'ActiveText', 'SelectedItem', 'SelectedItemText', 'canvastext'])
      expect(rules(`@media (forced-colors: active) { .a { color: ${c}; } }`), c).toEqual([]);
  });
  it('deprecated system colours stay banned even inside forced-colors', () => {
    for (const c of ['ButtonHighlight', 'Window', 'WindowText', 'ActiveBorder', 'Menu', 'ThreeDFace', 'InfoBackground'])
      expect(rules(`@media (forced-colors: active) { .a { color: ${c}; } }`), c).toEqual(['raw-colour']);
  });
  it('every other raw colour still fails inside forced-colors', () => {
    for (const v of ['#fff', 'rgb(0 0 0)', 'red', 'color-mix(in srgb, red, blue)'])
      expect(rules(`@media (forced-colors: active) { .a { background-color: ${v}; } }`), v).not.toEqual([]);
  });
  it('the shorthands take a system colour inside forced-colors: background, and the colour of a border', () => {
    expect(rules('@media (forced-colors: active) { .a { background: Highlight; } }')).toEqual([]);
    expect(rules('@media (forced-colors: active) { .a { border: var(--ds-border-width-thin) solid CanvasText; } }')).not.toContain('raw-colour');
  });
  it('a system colour in a non-colour property is no colour even inside forced-colors', () => {
    expect(rules('@media (forced-colors: active) { .a { display: Highlight; } }')).toEqual(['raw-value']);
  });
});

describe('the stylesheet guard itself (cssFindings) applies the system-colour exemption', () => {
  const sheet = (src: string): string[] => cssFindings(src, 'x.css', new Set<string>()).map((f) => f.rule);
  it('Highlight inside @media (forced-colors: active) gives no finding', () => {
    expect(sheet('@media (forced-colors: active) { .x { forced-color-adjust: none; background-color: Highlight; } }')).toEqual([]);
  });
  it('the same declaration at top level gives exactly one finding', () => {
    expect(sheet('.x { background-color: Highlight; }')).toEqual(['raw-colour']);
  });
  it('a private variable holding a system colour is refused twice: where declared (raw-value) and as a colour where used (raw-colour, strict loop)', () => {
    const r = sheet('@media (forced-colors: active) { .x { --_c: Highlight; background-color: var(--_c); } }');
    expect(r).toContain('raw-value');
    expect(r).toContain('raw-colour');
  });

});
