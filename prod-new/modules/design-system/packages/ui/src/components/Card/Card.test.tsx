// provenance: candidate; ttl: 2027-06-30; subject: Card is a plain container; with a heading it is an article named by that heading at the level the caller gives, without one a div with no role
import { render, screen } from '@testing-library/react';
import { createRef } from 'react';
import { describe, expect, it, vi } from 'vitest';
import { CARD_HEADING_LEVELS, Card } from './Card.tsx';

describe('Card with a heading', () => {
  it('is an <article> named by its heading, which is an <hN> at the level given', () => {
    render(
      <Card heading="Billing" headingLevel={2}>
        <p>Plan details</p>
      </Card>,
    );
    const card = screen.getByRole('article', { name: 'Billing' });
    expect(card.tagName).toBe('ARTICLE');
    const heading = screen.getByRole('heading', { name: 'Billing', level: 2 });
    expect(heading.tagName).toBe('H2');
    expect(card.contains(heading)).toBe(true);
    expect(card.contains(screen.getByText('Plan details'))).toBe(true);
  });

  it('aria-labelledby points at the heading (an id that exists and belongs to the heading)', () => {
    render(
      <Card heading="Billing" headingLevel={3}>
        x
      </Card>,
    );
    const card = screen.getByRole('article');
    const id = card.getAttribute('aria-labelledby');
    expect(id).not.toBeNull();
    expect(id).not.toBe('');
    const target = id === null ? null : document.getElementById(id);
    expect(target).toBe(screen.getByRole('heading', { name: 'Billing' }));
  });

  it('writes the level the caller gives, for every level, and has no default level', () => {
    for (const level of CARD_HEADING_LEVELS) {
      const { unmount } = render(
        <Card heading="Title" headingLevel={level}>
          x
        </Card>,
      );
      expect(screen.getByRole('heading', { name: 'Title' }).tagName).toBe(`H${String(level)}`);
      unmount();
    }
  });

  it('two cards each point at their own heading', () => {
    render(
      <>
        <Card heading="One" headingLevel={2}>
          a
        </Card>
        <Card heading="Two" headingLevel={2}>
          b
        </Card>
      </>,
    );
    const [first, second] = screen.getAllByRole('article');
    expect(first?.getAttribute('aria-labelledby')).not.toBe(second?.getAttribute('aria-labelledby'));
    expect(screen.getByRole('article', { name: 'One' })).toBe(first);
    expect(screen.getByRole('article', { name: 'Two' })).toBe(second);
  });

  it('owns aria-labelledby, aria-label and role: values passed through a cast are dropped', () => {
    const stray: Record<string, string> = { 'aria-labelledby': 'nothing', 'aria-label': 'Other', role: 'region' };
    render(
      <Card {...stray} heading="Billing" headingLevel={2}>
        x
      </Card>,
    );
    const card = screen.getByRole('article', { name: 'Billing' });
    expect(card.getAttribute('aria-labelledby')).not.toBe('nothing');
    expect(card.hasAttribute('aria-label')).toBe(false);
    expect(card.hasAttribute('role')).toBe(false);
  });
});

describe('Card without a heading', () => {
  it('is a plain <div> with no role and no label', () => {
    const { container } = render(<Card>Just content</Card>);
    const root = container.firstElementChild;
    expect(root?.tagName).toBe('DIV');
    expect(root?.hasAttribute('role')).toBe(false);
    expect(root?.hasAttribute('aria-labelledby')).toBe(false);
    expect(screen.queryByRole('article')).toBeNull();
    expect(screen.queryByRole('region')).toBeNull();
    expect(screen.queryByRole('heading')).toBeNull();
    expect(screen.getByText('Just content')).toBeDefined();
  });

  it('an empty heading counts as none', () => {
    const { container } = render(
      <Card heading="" headingLevel={2}>
        x
      </Card>,
    );
    expect(container.firstElementChild?.tagName).toBe('DIV');
    expect(screen.queryByRole('heading')).toBeNull();
  });
});

describe('Card root element, ref, class and attributes', () => {
  it('forwards ref to the root element, with and without a heading (object and callback)', () => {
    const objectRef = createRef<HTMLElement>();
    const callback = vi.fn();
    render(
      <>
        <Card ref={objectRef} heading="With" headingLevel={2}>
          a
        </Card>
        <Card ref={callback}>b</Card>
      </>,
    );
    expect(objectRef.current).toBe(screen.getByRole('article', { name: 'With' }));
    expect(callback).toHaveBeenCalledTimes(1);
    expect(callback.mock.calls[0]?.[0]).toBe(screen.getByText('b'));
  });

  it('appends a caller class after ds-card and passes native attributes to the root', () => {
    render(
      <>
        <Card className="extra" id="c1" data-probe="yes" heading="H" headingLevel={2}>
          a
        </Card>
        <Card className="extra2" data-probe="no">
          b
        </Card>
      </>,
    );
    const withHeading = screen.getByRole('article');
    expect(withHeading.className).toBe('ds-card extra');
    expect(withHeading.getAttribute('id')).toBe('c1');
    expect(withHeading.getAttribute('data-probe')).toBe('yes');
    const plain = screen.getByText('b');
    expect(plain.className).toBe('ds-card extra2');
    expect(plain.getAttribute('data-probe')).toBe('no');
  });

  it('writes no inline style', () => {
    render(
      <>
        <Card heading="H" headingLevel={4}>
          a
        </Card>
        <Card>b</Card>
      </>,
    );
    expect(document.querySelectorAll('[style]')).toHaveLength(0);
  });
});

describe('Card heading at run time (values the types refuse)', () => {
  // `object` is spread as no known prop, so the call compiles: this is what a cast or an untyped caller does.
  const loose = (props: object) => <Card {...props} />;

  it('a level outside 1 to 6, or one that is not an integer, renders the heading as a <p>: the text stays and names the card, nothing throws', () => {
    for (const level of [0, 7, 2.5, -1, Number.NaN, '2', null]) {
      const { unmount } = render(loose({ heading: 'Billing', headingLevel: level }));
      const card = screen.getByRole('article', { name: 'Billing' });
      expect(screen.queryByRole('heading'), `level ${String(level)}`).toBeNull();
      const heading = screen.getByText('Billing');
      expect(heading.tagName).toBe('P');
      expect(card.getAttribute('aria-labelledby')).toBe(heading.getAttribute('id'));
      unmount();
    }
  });

  it('a heading with no level (a cast) is not dropped either: a <p> that names the article', () => {
    render(loose({ heading: 'Usage', children: <span>Seats</span> }));
    const card = screen.getByRole('article', { name: 'Usage' });
    expect(screen.getByText('Usage').tagName).toBe('P');
    expect(card.contains(screen.getByText('Seats'))).toBe(true);
    expect(screen.queryByRole('heading')).toBeNull();
  });

  it('a valid level is unchanged: h1 to h6', () => {
    for (const level of CARD_HEADING_LEVELS) {
      const { unmount } = render(
        <Card heading="H" headingLevel={level}>
          x
        </Card>,
      );
      expect(screen.getByRole('heading', { name: 'H', level }).tagName).toBe(`H${String(level)}`);
      unmount();
    }
  });
});
