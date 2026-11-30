// provenance: candidate; ttl: 2027-06-30; subject: Link renders a native anchor with an href and no role, merges rel and adds the new-window words when target is _blank, refuses a javascript: URL at run time and has the class contract
import { render, screen } from '@testing-library/react';
import { userEvent } from '@testing-library/user-event';
import { createRef } from 'react';
import type { MouseEvent } from 'react';
import { describe, expect, it, vi } from 'vitest';
import { expectAccessibleName } from '../../../test/support/a11y.ts';
import { LINK_VARIANTS, Link } from './Link.tsx';

const icon = <svg aria-hidden="true" focusable="false" />;
const WORDS = '(opens in a new window)';
/** The name is the text, then the words: the space between them is the browser's to keep or collapse, so it is optional here. */
const withWords = (text: string): RegExp => new RegExp(`^${text}\\s*\\(opens in a new window\\)$`);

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
    expect(screen.getByRole('link', { name: withWords('Example') })).toBeTruthy();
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
  const refused = ['javascript:alert(1)', 'JavaScript:alert(1)', '  javascript:alert(1)', '\u0001javascript:alert(1)', 'java\nscript:alert(1)', 'jav\tascript:alert(1)', '\n\tjavascript:alert(1)'];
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
