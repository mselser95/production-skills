// provenance: candidate; ttl: 2027-06-30; subject: Link renders a native anchor with an href and no role, merges rel and adds the new-window words when target is _blank, refuses a javascript: URL at run time and has the class contract
import { fireEvent, render, screen } from '@testing-library/react';
import { userEvent } from '@testing-library/user-event';
import { StrictMode, createRef } from 'react';
import type { MouseEvent } from 'react';
import { renderToString } from 'react-dom/server';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { expectAccessibleName } from '../../../test/support/a11y.ts';
import { LINK_VARIANTS, Link } from './Link.tsx';

const icon = <svg aria-hidden="true" focusable="false" />;
const WORDS = '(opens in a new window)';
/** The exact name of a link that opens a new window: the text, ONE space, the words (a missing space would read "Docs(opens in a new window)"). */
const exactName = (text: string): string => `${text} ${WORDS}`;
/**
 * Role query for a link NAMED BY ITS TEXT. The name the DOM library computes trims the space at the start of the hidden words' text node
 * (a browser keeps it), so a query by name cannot see the space: that case also asserts `textContent` through `expectContentName`. The
 * names from `aria-label` and `aria-labelledby` are exact strings.
 */
const withWords = (text: string): RegExp => new RegExp(`^${text}\\s*\\(opens in a new window\\)$`);
/** The text a browser reads as the name of a link named by its content, to the character: the visible text, ONE space, the words. */
const expectContentName = (link: HTMLElement, text: string): void => {
  expect(link.textContent).toBe(exactName(text));
};

describe('Link element', () => {
  it('renders a real <a href> with the link role, and never a div or a button', () => {
    const { container } = render(<Link href="/docs">Docs</Link>);
    const link = screen.getByRole('link', { name: 'Docs' });
    expect(link.tagName).toBe('A');
    expect(link.getAttribute('href')).toBe('/docs');
    expect(container.querySelector('div[role="link"], button')).toBeNull();
    expectAccessibleName(link, 'Docs');
  });

  it('writes no role of its own, and a role passed through a cast is dropped', () => {
    const cast: Record<string, string> = { role: 'button' };
    render(<Link href="/a" {...cast}>Plain</Link>);
    expect(screen.getByRole('link', { name: 'Plain' }).hasAttribute('role')).toBe(false);
  });

  it('is activated by Enter and by a click, once each', async () => {
    const user = userEvent.setup();
    const onClick = vi.fn((event: MouseEvent) => event.preventDefault());
    render(<Link href="/a" onClick={onClick}>Go on</Link>);
    const link = screen.getByRole('link', { name: 'Go on' });
    await user.click(link);
    expect(onClick).toHaveBeenCalledTimes(1);
    link.focus();
    await user.keyboard('{Enter}');
    expect(onClick).toHaveBeenCalledTimes(2);
  });

  it('is in the tab order, and has no tabindex of its own', async () => {
    const user = userEvent.setup();
    render(<Link href="#a">First</Link>);
    await user.tab();
    expect(document.activeElement).toBe(screen.getByRole('link', { name: 'First' }));
    expect(screen.getByRole('link').hasAttribute('tabindex')).toBe(false);
  });

  it('passes a native attribute through and reaches the anchor by ref (object and callback)', () => {
    const ref = createRef<HTMLAnchorElement>();
    let seen: HTMLAnchorElement | null = null;
    render(
      <>
        <Link href="/a" ref={ref} download="x.txt" hrefLang="en">One</Link>
        <Link href="/b" ref={(node) => { seen = node; }}>Two</Link>
      </>,
    );
    expect(ref.current).toBe(screen.getByRole('link', { name: 'One' }));
    expect(ref.current?.getAttribute('download')).toBe('x.txt');
    expect(ref.current?.getAttribute('hreflang')).toBe('en');
    expect(seen).toBe(screen.getByRole('link', { name: 'Two' }));
  });
});

describe('Link class contract and underline', () => {
  it('is inline by default and joins the caller class after its own', () => {
    render(<Link href="/a" className="extra">Docs</Link>);
    expect(screen.getByRole('link').className).toBe('ds-link ds-link--inline extra');
  });

  it('one modifier per variant, and the variants are inline and standalone', () => {
    expect([...LINK_VARIANTS]).toEqual(['inline', 'standalone']);
    render(<>{LINK_VARIANTS.map((variant) => <Link key={variant} href="/a" variant={variant}>{variant}</Link>)}</>);
    for (const variant of LINK_VARIANTS) expect(screen.getByRole('link', { name: variant }).className).toBe(`ds-link ds-link--${variant}`);
  });
});

describe('Link accessible name and icons', () => {
  it('icons are decorative: hidden from assistive technology, leading before the text and trailing after', () => {
    render(<Link href="/a" leadingIcon={icon} trailingIcon={icon}>Export</Link>);
    const link = screen.getByRole('link', { name: 'Export' });
    const slots = link.querySelectorAll('.ds-link__icon');
    expect(slots).toHaveLength(2);
    for (const slot of slots) expect(slot.getAttribute('aria-hidden')).toBe('true');
    expect(link.firstElementChild?.className).toBe('ds-link__icon ds-link__icon--leading');
    expect(link.lastElementChild?.className).toBe('ds-link__icon ds-link__icon--trailing');
    expect(link.textContent).toBe('Export');
  });

  it('an icon only link is named by aria-label or aria-labelledby', () => {
    render(
      <>
        <span id="lbl">Settings</span>
        <Link href="/a" aria-label="Home" leadingIcon={icon} />
        <Link href="/b" aria-labelledby="lbl" leadingIcon={icon} />
      </>,
    );
    expectAccessibleName(screen.getByRole('link', { name: 'Home' }), 'Home');
    expectAccessibleName(screen.getByRole('link', { name: 'Settings' }), 'Settings');
  });

  it('an empty icon slot renders nothing', () => {
    render(<Link href="/a" leadingIcon={false} trailingIcon="">Plain</Link>);
    expect(screen.getByRole('link').querySelector('.ds-link__icon')).toBeNull();
  });
});

describe('Link new window', () => {
  it('opens in the same window unless the caller asks: no target and no rel by default', () => {
    render(<Link href="https://example.com/">Site</Link>);
    const link = screen.getByRole('link');
    expect(link.hasAttribute('target')).toBe(false);
    expect(link.hasAttribute('rel')).toBe(false);
  });

  it('passes _self, _parent and _top through without adding a rel', () => {
    render(<Link href="/a" target="_top">Top</Link>);
    const link = screen.getByRole('link');
    expect(link.getAttribute('target')).toBe('_top');
    expect(link.hasAttribute('rel')).toBe(false);
  });

  it('target _blank adds rel noopener noreferrer and the words to the accessible name, hidden from view', () => {
    render(<Link href="https://example.com/" target="_blank" newWindowLabel={WORDS}>Guide</Link>);
    const link = screen.getByRole('link', { name: withWords('Guide') });
    expect(link.getAttribute('target')).toBe('_blank');
    expect(link.getAttribute('rel')).toBe('noopener noreferrer');
    expect(link.querySelector('.ds-link__cue')?.textContent).toBe(` ${WORDS}`);
    expectContentName(link, 'Guide');
  });

  it('merges the rel of the caller instead of replacing it, with no duplicate token', () => {
    render(
      <>
        <Link href="/a" target="_blank" rel="author" newWindowLabel={WORDS}>One</Link>
        <Link href="/b" target="_blank" rel="NoOpener  external" newWindowLabel={WORDS}>Two</Link>
        <Link href="/c" target="_blank" rel="noopener noreferrer" newWindowLabel={WORDS}>Three</Link>
      </>,
    );
    expect(screen.getByRole('link', { name: withWords('One') }).getAttribute('rel')).toBe('author noopener noreferrer');
    expect(screen.getByRole('link', { name: withWords('Two') }).getAttribute('rel')).toBe('NoOpener external noreferrer');
    expect(screen.getByRole('link', { name: withWords('Three') }).getAttribute('rel')).toBe('noopener noreferrer');
  });

  it('leaves the rel of the caller alone when the link does not open a new window', () => {
    render(<Link href="/a" rel="nofollow">Same</Link>);
    expect(screen.getByRole('link').getAttribute('rel')).toBe('nofollow');
  });

  it('puts the words into aria-label and aria-labelledby too, which replace the content as the name', () => {
    render(
      <>
        <span id="lbl">Example</span>
        <Link href="/a" target="_blank" aria-label="Site" newWindowLabel={WORDS} leadingIcon={icon} />
        <Link href="/b" target="_blank" aria-labelledby="lbl" newWindowLabel={WORDS} leadingIcon={icon} />
      </>,
    );
    expect(screen.getByRole('link', { name: `Site ${WORDS}` }).getAttribute('aria-label')).toBe(`Site ${WORDS}`);
    expect(screen.getByRole('link', { name: exactName('Example') }).hasAttribute('aria-label')).toBe(false);
    expect(screen.getByRole('link', { name: `Site ${WORDS}` }).getAttribute('aria-label')).toBe(exactName('Site'));
  });

  it('a _blank link with no usable words (a type bypass) opens in the same window, never in a new one without a warning', () => {
    const bypass: Record<string, string> = { target: '_blank', newWindowLabel: '  ', rel: 'author' };
    const missing: Record<string, string> = { target: '_blank' };
    render(
      <>
        <Link href="/a" {...bypass}>Blank</Link>
        <Link href="/b" {...missing}>Missing</Link>
      </>,
    );
    for (const name of ['Blank', 'Missing']) {
      const link = screen.getByRole('link', { name });
      expect(link.hasAttribute('target'), name).toBe(false);
      expect(link.querySelector('.ds-link__cue'), name).toBeNull();
    }
  });
});

describe('Link refuses javascript: URLs', () => {
  const refused = ['javascript:alert(1)', 'JavaScript:alert(1)', '  javascript:alert(1)', '\u0001javascript:alert(1)', 'java\nscript:alert(1)', 'java\rscript:alert(1)', 'jav\tascript:alert(1)', '\n\tjavascript:alert(1)'];
  for (const href of refused) {
    it(`writes no href for ${JSON.stringify(href)}: not a link, not focusable, not clickable`, async () => {
      const user = userEvent.setup();
      const onClick = vi.fn();
      const { container } = render(<Link href={href} onClick={onClick}>Danger</Link>);
      const anchor = container.querySelector('a');
      expect(anchor?.hasAttribute('href')).toBe(false);
      expect(screen.queryByRole('link')).toBeNull();
      await user.tab();
      expect(document.activeElement).toBe(document.body);
      expect(anchor?.textContent).toBe('Danger');
      if (anchor !== null) await user.click(anchor);
      expect(onClick, 'a refused link runs no click handler').not.toHaveBeenCalled();
    });
  }

  it('keeps ordinary addresses that only mention the word, and other schemes', () => {
    render(
      <>
        <Link href="/javascript:foo">One</Link>
        <Link href="https://example.com/?u=javascript:x">Two</Link>
        <Link href="mailto:a@example.com">Three</Link>
        <Link href="javascripts:x">Four</Link>
      </>,
    );
    expect(screen.getAllByRole('link')).toHaveLength(4);
  });

  it('a href that is not a string (a type bypass) writes no href either', () => {
    const bypass: Record<string, undefined> = { href: undefined };
    const { container } = render(<Link href="/a" {...bypass}>Nothing</Link>);
    expect(container.querySelector('a')?.hasAttribute('href')).toBe(false);
  });

  it('carries the icon-only modifier exactly when the link has no children of its own', () => {
    render(
      <>
        <Link href="/a" aria-label="Home" leadingIcon={icon} />
        <Link href="/b" target="_blank" newWindowLabel={WORDS} aria-label="Site" trailingIcon={icon} />
        <Link href="/c" variant="standalone" aria-label="Menu" leadingIcon={icon} />
        <Link href="/d">Docs</Link>
        <Link href="/e" target="_blank" newWindowLabel={WORDS} leadingIcon={icon}>
          Docs
        </Link>
      </>,
    );
    const has = (href: string) => document.querySelector(`a[href="${href}"]`)?.classList.contains('ds-link--icon-only');
    expect(['/a', '/b', '/c'].map(has)).toEqual([true, true, true]);
    expect(['/d', '/e'].map(has)).toEqual([false, false]);
  });
});

describe('Link with a refused href is neither focusable nor clickable, whatever the caller passes', () => {
  it('drops tabIndex and every pointer or key activation handler, in any case, and keeps the other props', () => {
    // each handler is paired with the event that would run it, dispatched on the anchor itself (a placeholder anchor cannot take focus, so a key event would never reach it by typing)
    const events: Record<string, (element: Element) => unknown> = {
      onClick: fireEvent.click, onClickCapture: fireEvent.click, onAuxClick: (element) => fireEvent(element, new MouseEvent('auxclick', { bubbles: true })), onDoubleClick: fireEvent.doubleClick,
      onMouseDown: fireEvent.mouseDown, onMouseUp: fireEvent.mouseUp, onPointerDown: fireEvent.pointerDown, onPointerUp: fireEvent.pointerUp,
      onTouchStart: fireEvent.touchStart, onTouchEnd: fireEvent.touchEnd, onKeyDown: fireEvent.keyDown, onKeyUp: fireEvent.keyUp, onKeyPress: (element) => fireEvent.keyPress(element, { key: 'Enter', charCode: 13 }),
    };
    const handlers = Object.fromEntries(Object.keys(events).map((name) => [name, vi.fn()]));
    const cast: Record<string, unknown> = { ...handlers, tabIndex: 0, TABINDEX: '0', 'data-keep': 'yes', onFocus: vi.fn() };
    const { container } = render(<Link href="javascript:alert(1)" {...cast}>Danger</Link>);
    const anchor = container.querySelector('a');
    expect(anchor?.hasAttribute('tabindex')).toBe(false);
    expect(anchor?.getAttribute('data-keep')).toBe('yes');
    if (anchor === null) throw new Error('no anchor');
    for (const run of Object.values(events)) run(anchor);
    anchor.focus();
    expect(document.activeElement, 'a placeholder anchor cannot be focused').toBe(document.body);
    for (const [name, spy] of Object.entries(handlers)) expect(spy, name).not.toHaveBeenCalled();
  });

  it('control: the same handlers all run on a link with an accepted href', () => {
    const onKeyDown = vi.fn();
    const onDoubleClick = vi.fn();
    const onClickCapture = vi.fn();
    render(<Link href="/a" onKeyDown={onKeyDown} onDoubleClick={onDoubleClick} onClickCapture={onClickCapture}>Fine</Link>);
    const link = screen.getByRole('link', { name: 'Fine' });
    fireEvent.keyDown(link);
    fireEvent.doubleClick(link);
    fireEvent.click(link);
    expect([onKeyDown, onDoubleClick, onClickCapture].map((spy) => spy.mock.calls.length)).toEqual([1, 1, 1]);
  });

  it('a link with an accepted href keeps its handlers and tabIndex', async () => {
    const user = userEvent.setup();
    const onClick = vi.fn((event: MouseEvent) => event.preventDefault());
    render(<Link href="/a" onClick={onClick} tabIndex={-1}>Fine</Link>);
    const link = screen.getByRole('link', { name: 'Fine' });
    expect(link.getAttribute('tabindex')).toBe('-1');
    await user.click(link);
    expect(onClick).toHaveBeenCalledTimes(1);
  });
});

describe('Link owns href, target, rel and role in every spelling of the attribute', () => {
  const HREFS = ['HREF', 'Href', 'hReF', 'xlink:href', 'xlinkHref', 'XLINKHREF', 'XLINK:HREF', 'Xlink:Href'];
  const names = (anchor: Element | null): string[] => [...(anchor?.attributes ?? [])].map((attribute) => attribute.name).sort();

  for (const key of HREFS) {
    it(`a ${key} prop through a spread cannot reach the DOM: client render keeps the checked href only`, () => {
      const cast: Record<string, string> = { [key]: 'javascript:alert(1)' };
      const { container } = render(<Link href="/safe" {...cast}>Safe</Link>);
      const anchor = container.querySelector('a');
      expect(names(anchor)).toEqual(['class', 'href']);
      expect(anchor?.getAttribute('href')).toBe('/safe');
    });

    it(`a ${key} prop through a spread cannot reach the markup: server render has one href, the checked one`, () => {
      const cast: Record<string, string> = { [key]: 'javascript:alert(1)' };
      const html = renderToString(<Link href="/safe" {...cast}>Safe</Link>);
      expect(html).not.toMatch(/javascript/i);
      expect(html.match(/href/gi)).toEqual(['href']);
      expect(html).toContain('href="/safe"');
    });
  }

  it('a refused href stays refused when a spelling of href carries a safe-looking address', () => {
    const cast: Record<string, string> = { HREF: '/other' };
    const { container } = render(<Link href="javascript:alert(1)" {...cast}>Nothing</Link>);
    expect(container.querySelector('a')?.hasAttribute('href')).toBe(false);
    expect(renderToString(<Link href="javascript:alert(1)" {...cast}>Nothing</Link>)).not.toMatch(/href/i);
  });

  it('TARGET, REL and ROLE through a spread cannot undo the checks (client and server)', () => {
    const cast: Record<string, string> = { TARGET: '_blank', REL: 'opener', ROLE: 'button', Target: 'reports', Rel: 'opener' };
    const plain = render(<Link href="/a" {...cast}>Same</Link>).container.querySelector('a');
    expect(names(plain)).toEqual(['class', 'href']);
    const server = renderToString(<Link href="/a" {...cast}>Same</Link>);
    expect(server).not.toMatch(/target|rel=|role|opener/i);
    const opens = render(<Link href="/b" target="_blank" newWindowLabel={WORDS} {...cast}>Out</Link>).container.querySelector('a');
    expect(opens?.getAttribute('target')).toBe('_blank');
    expect(opens?.getAttribute('rel')).toBe('noopener noreferrer');
    expect(opens?.hasAttribute('role')).toBe(false);
    const serverOpens = renderToString(<Link href="/b" target="_blank" newWindowLabel={WORDS} {...cast}>Out</Link>);
    expect(serverOpens.match(/target=/gi)).toEqual(['target=']);
    expect(serverOpens.match(/rel=/gi)).toEqual(['rel=']);
    expect(serverOpens).toContain('rel="noopener noreferrer"');
    expect(serverOpens).not.toMatch(/opener"|role/);
  });

  it('aria-label and aria-labelledby in another case cannot replace the name the component builds', () => {
    const cast: Record<string, string> = { 'ARIA-LABEL': 'Elsewhere', 'Aria-Labelledby': 'nowhere' };
    render(<Link href="/a" target="_blank" newWindowLabel={WORDS} {...cast}>Guide</Link>);
    const link = screen.getByRole('link', { name: withWords('Guide') });
    expect(link.hasAttribute('aria-label')).toBe(false);
    expect(link.hasAttribute('aria-labelledby')).toBe(false);
    expectContentName(link, 'Guide');
  });
});

describe('Link reads target as a keyword', () => {
  const link = (target: string, extra: Record<string, string> = {}) => {
    const cast: Record<string, string> = { target, newWindowLabel: WORDS, ...extra };
    const { container } = render(<Link href="/a" {...cast}>Go</Link>);
    return container.querySelector('a');
  };

  for (const value of ['_BLANK', ' _blank', '_blank ', '\t_Blank\n', '_bLaNk']) {
    it(`${JSON.stringify(value)} is _blank: the words, the merged rel and the NORMALISED keyword`, () => {
      const anchor = link(value, { rel: 'author' });
      expect(anchor?.getAttribute('target')).toBe('_blank');
      expect(anchor?.getAttribute('rel')).toBe('author noopener noreferrer');
      expect(anchor?.querySelector('.ds-link__cue')?.textContent).toBe(` ${WORDS}`);
      const cast: Record<string, string> = { target: value, newWindowLabel: WORDS };
      expect(renderToString(<Link href="/a" {...cast}>Go</Link>)).toContain('target="_blank"');
    });
  }

  for (const [value, written] of [['_SELF', '_self'], [' _Parent ', '_parent'], ['_TOP', '_top']] as const) {
    it(`${JSON.stringify(value)} is written as ${written}, with no rel added and no words`, () => {
      const anchor = link(value);
      expect(anchor?.getAttribute('target')).toBe(written);
      expect(anchor?.hasAttribute('rel')).toBe(false);
      expect(anchor?.querySelector('.ds-link__cue')).toBeNull();
    });
  }

  for (const value of ['reports', 'Reports', '_new', '_blank_', '__blank', 'blank', '', '  ', '_blan\u212A', '_blank\u00a0']) {
    it(`${JSON.stringify(value)} names no keyword: treated as absent, the link opens in the same context`, () => {
      const anchor = link(value, { rel: 'author' });
      expect(anchor?.hasAttribute('target')).toBe(false);
      expect(anchor?.getAttribute('rel')).toBe('author');
      expect(anchor?.querySelector('.ds-link__cue')).toBeNull();
    });
  }

  it('a target that is not a string is absent too', () => {
    const cast: Record<string, unknown> = { target: 5 };
    const { container } = render(<Link href="/a" {...cast}>Go</Link>);
    expect(container.querySelector('a')?.hasAttribute('target')).toBe(false);
  });
});

describe('Link with no usable name at run time', () => {
  afterEach(() => {
    vi.unstubAllEnvs();
    vi.restoreAllMocks();
  });
  const spy = () => vi.spyOn(console, 'error').mockImplementation(() => undefined);
  const emptyText: string = '';
  const blank: string = '  ';

  it('reports once with console.error naming the component, and renders what it was given', () => {
    const error = spy();
    const { container, rerender } = render(<Link href="/a" leadingIcon={icon}>{emptyText}</Link>);
    expect(error).toHaveBeenCalledTimes(1);
    const message = String(error.mock.calls[0]?.[0]);
    expect(message).toContain('Link');
    expect(message).toMatch(/no accessible name/);
    expect(message).toMatch(/aria-label/);
    expect(container.querySelector('a')?.getAttribute('href')).toBe('/a');
    rerender(<Link href="/a" leadingIcon={icon}>{emptyText}</Link>);
    expect(error, 'a re-render of the same instance does not report again').toHaveBeenCalledTimes(1);
  });

  it('reports once under StrictMode too: its simulated unmount and remount of the effects does not report a second time', () => {
    const error = spy();
    const { rerender } = render(<StrictMode><Link href="/a" leadingIcon={icon}>{emptyText}</Link></StrictMode>);
    expect(error).toHaveBeenCalledTimes(1);
    expect(String(error.mock.calls[0]?.[0])).toContain('Link');
    rerender(<StrictMode><Link href="/a" leadingIcon={icon}>{emptyText}</Link></StrictMode>);
    expect(error, 'a re-render under StrictMode does not report again').toHaveBeenCalledTimes(1);
  });

  it('an empty or blank aria-label or aria-labelledby is no name; children of spaces are no name', () => {
    const error = spy();
    render(
      <>
        <Link href="/a" leadingIcon={icon} aria-label={emptyText} />
        <Link href="/b" leadingIcon={icon} aria-labelledby={blank} />
        <Link href="/c">{blank}</Link>
      </>,
    );
    expect(error).toHaveBeenCalledTimes(3);
  });

  it('a named link reports nothing: text, aria-label, aria-labelledby, or a blank label next to text', () => {
    const error = spy();
    render(
      <>
        <Link href="/a">Docs</Link>
        <Link href="/b" leadingIcon={icon} aria-label="Home" />
        <Link href="/c" leadingIcon={icon} aria-labelledby="x" />
        <Link href="/d" aria-label={emptyText}>Text</Link>
      </>,
    );
    expect(error).not.toHaveBeenCalled();
  });

  it('is silent in production and never throws', () => {
    vi.stubEnv('NODE_ENV', 'production');
    const error = spy();
    expect(() => render(<Link href="/a" leadingIcon={icon}>{emptyText}</Link>)).not.toThrow();
    expect(error).not.toHaveBeenCalled();
  });

  it('a server render does not report (effects do not run there) and does not throw', () => {
    const error = spy();
    expect(renderToString(<Link href="/a" leadingIcon={icon}>{emptyText}</Link>)).toContain('<a ');
    expect(error).not.toHaveBeenCalled();
  });
});
