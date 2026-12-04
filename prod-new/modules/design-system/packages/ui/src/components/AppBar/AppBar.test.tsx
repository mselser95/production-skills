// provenance: candidate; ttl: 2027-06-30; subject: AppBar (the sticky stylesheet test reads the css relative to the package root, where vitest runs) is a native header (the banner landmark unless nested in sectioning content), slots in order start, title, middle, end, a title level with a <p> fallback, owns role, sticky as class and data-position
import { render, screen } from '@testing-library/react';
import { readFileSync } from 'node:fs';
import { createRef } from 'react';
import { describe, expect, it } from 'vitest';
import { APP_BAR_HEADING_LEVELS, APP_BAR_POSITIONS, AppBar } from './AppBar.tsx';

describe('AppBar landmark', () => {
  it('is a <header> and the banner landmark at the top level', () => {
    render(<AppBar>x</AppBar>);
    const banner = screen.getByRole('banner');
    expect(banner.tagName).toBe('HEADER');
  });

  // The testing library maps every <header> to banner and does not apply the nesting rule, so the nesting is pinned by what the
  // browser's rule needs: a native <header> with no explicit role, inside the sectioning element. NOT measured in a browser.
  it('nested in main it is the same native <header> with no explicit role (the browser then does not expose a banner)', () => {
    const { container } = render(
      <main>
        <AppBar>x</AppBar>
      </main>,
    );
    const bar = container.querySelector('main > header');
    expect(bar?.tagName).toBe('HEADER');
    expect(bar?.hasAttribute('role')).toBe(false);
  });

  it('owns role: a value passed through a cast is dropped', () => {
    const stray: Record<string, string> = { role: 'region' };
    render(<AppBar {...stray}>x</AppBar>);
    expect(screen.getByRole('banner').hasAttribute('role')).toBe(false);
  });
});

describe('AppBar slots', () => {
  it('orders start, title, middle, end', () => {
    render(
      <AppBar start={<b>S</b>} heading="T" headingLevel={1} end={<i>E</i>}>
        <span>M</span>
      </AppBar>,
    );
    const text = Array.from(screen.getByRole('banner').children).map((c) => c.textContent);
    expect(text).toEqual(['S', 'T', 'M', 'E']);
  });

  it('renders no start, title or end wrapper when absent', () => {
    render(<AppBar>M</AppBar>);
    expect(screen.getByRole('banner').children).toHaveLength(1);
    expect(screen.queryByRole('heading')).toBeNull();
  });
});

describe('AppBar title level', () => {
  it('writes every level given', () => {
    for (const level of APP_BAR_HEADING_LEVELS) {
      const { unmount } = render(<AppBar heading="T" headingLevel={level} />);
      expect(screen.getByRole('heading', { name: 'T' }).tagName).toBe(`H${String(level)}`);
      unmount();
    }
  });

  it('falls back to a <p> with the text kept when the level is missing or invalid', () => {
    const text: Record<string, string> = { heading: 'T' };
    const bad: Record<string, number> = { headingLevel: 9 };
    for (const bar of [<AppBar key="a" {...text} />, <AppBar key="b" {...text} {...bad} />]) {
      const { container, unmount } = render(bar);
      expect(screen.queryByRole('heading')).toBeNull();
      expect(container.querySelector('p')?.textContent).toBe('T');
      unmount();
    }
  });
});

describe('AppBar position', () => {
  it('lists its positions', () => {
    expect(APP_BAR_POSITIONS).toEqual(['static', 'sticky']);
  });

  it('sticky is a class and data-position; static (the default) is not', () => {
    const { rerender } = render(<AppBar>x</AppBar>);
    const bar = screen.getByRole('banner');
    expect(bar.classList.contains('ds-app-bar--sticky')).toBe(false);
    expect(bar.getAttribute('data-position')).toBe('static');
    rerender(<AppBar position="sticky">x</AppBar>);
    expect(bar.classList.contains('ds-app-bar--sticky')).toBe(true);
    expect(bar.getAttribute('data-position')).toBe('sticky');
  });
});

describe('AppBar sticky stylesheet', () => {
  it('the sticky rule sets position: sticky and a z-index from the sticky token', () => {
    const css = readFileSync('src/components/AppBar/AppBar.css', 'utf8');
    const rule = /\.ds-app-bar--sticky\s*\{([^}]*)\}/.exec(css)?.[1] ?? '';
    expect(rule).toMatch(/position:\s*sticky/);
    expect(rule).toMatch(/z-index:\s*var\(--ds-z-index-sticky\)/);
  });
});

describe('AppBar root', () => {
  it('forwards ref, keeps a caller class and attributes', () => {
    const ref = createRef<HTMLElement>();
    render(
      <AppBar ref={ref} className="extra" aria-label="Top">
        x
      </AppBar>,
    );
    const bar = screen.getByRole('banner');
    expect(ref.current).toBe(bar);
    expect(bar.classList.contains('extra')).toBe(true);
    expect(bar.classList.contains('ds-app-bar')).toBe(true);
    expect(bar.getAttribute('aria-label')).toBe('Top');
  });
});
