// provenance: candidate; ttl: 2027-06-30; subject: the Link types refuse a link with no href, a role, a new window without its words, the words without a new window, a named browsing context and an unnamed icon-only link; compile-time facts checked by tsc in this repo
// These live outside src/ on purpose: the source guard refuses `@ts-expect-error` under src/, and a type-level refusal needs one.
import { render, screen } from '@testing-library/react';
import { describe, expect, it } from 'vitest';
import { Link } from '../src/index.ts';
import type { DistributiveOmit, LinkProps } from '../src/index.ts';

const icon = <svg aria-hidden="true" focusable="false" />;

describe('what the Link types refuse', () => {
  it('a link with no href does not compile: an anchor without one is not a link', () => {
    // @ts-expect-error href is required
    render(<Link>One</Link>);
    render(<Link href="#a">Two</Link>);
    expect(screen.getAllByRole('link')).toHaveLength(1);
  });

  it('role is owned by the element and is refused', () => {
    // @ts-expect-error a link has the link role already
    render(<Link href="#a" role="button">Three</Link>);
    expect(screen.getAllByRole('link')).toHaveLength(1);
  });

  it('target _blank needs its words, and the words need target _blank', () => {
    // @ts-expect-error a new window without the words that warn of it does not compile
    render(<Link href="https://example.com" target="_blank">Four</Link>);
    // @ts-expect-error the words are for a link that opens a new window
    render(<Link href="#a" newWindowLabel="(opens in a new window)">Five</Link>);
    // @ts-expect-error the words are for a link that opens a new window, not for _self
    render(<Link href="#a" target="_self" newWindowLabel="(opens in a new window)">Six</Link>);
    render(<Link href="https://example.com" target="_blank" newWindowLabel="(opens in a new window)">Seven</Link>);
    render(<Link href="#a" target="_self">Eight</Link>);
    expect(screen.getAllByRole('link')).toHaveLength(5);
  });

  it('a named browsing context is not a target: it opens a window just the same', () => {
    // @ts-expect-error only _self, _parent, _top and _blank are offered
    render(<Link href="#a" target="reports">Nine</Link>);
    expect(screen.getAllByRole('link')).toHaveLength(1);
  });

  it('an icon only link must be named: aria-label or aria-labelledby, or text', () => {
    // @ts-expect-error neither text nor a name
    render(<Link href="#a" leadingIcon={icon} />);
    render(<Link href="#a" leadingIcon={icon} aria-label="Home" />);
    expect(screen.getAllByRole('link')).toHaveLength(2);
  });

  it('wrappers: DistributiveOmit keeps the requirements, so a wrapper that removes a key compiles; plain Omit does not', () => {
    type NoClass = DistributiveOmit<LinkProps, 'className'>;
    function Wrapped(props: NoClass) {
      return <Link {...props} className="x" />;
    }
    type PlainOmit = Omit<LinkProps, 'className'>;
    function PlainWrapper(props: PlainOmit) {
      // @ts-expect-error plain Omit on the union drops the requirements: the spread fits no member
      return <Link {...props} className="x" />;
    }
    render(
      <>
        <Wrapped href="#a">One</Wrapped>
        <Wrapped href="https://example.com" target="_blank" newWindowLabel="(new window)">Two</Wrapped>
        <PlainWrapper href="#b">Three</PlainWrapper>
      </>,
    );
    // @ts-expect-error the wrapper still demands the words for a new window
    render(<Wrapped href="https://example.com" target="_blank">Four</Wrapped>);
    expect(screen.getAllByRole('link')).toHaveLength(4);
  });

  it('a content-system title cannot make a nameless link: undefined, null, a boolean and an empty aria-label do not compile', () => {
    const maybeTitle = ((): string | undefined => 'Docs')();
    // @ts-expect-error an optional title is not a name: the absent case must be handled first
    render(<Link href="#a" leadingIcon={icon}>{maybeTitle}</Link>);
    // @ts-expect-error null is not content
    render(<Link href="#b" leadingIcon={icon}>{null}</Link>);
    // @ts-expect-error undefined is not content
    render(<Link href="#c" leadingIcon={icon}>{undefined}</Link>);
    // @ts-expect-error a boolean draws nothing
    render(<Link href="#d" leadingIcon={icon}>{false}</Link>);
    // @ts-expect-error an empty label is not a name
    render(<Link href="#e" leadingIcon={icon} aria-label="" />);
    // @ts-expect-error an empty labelledby is not a name
    render(<Link href="#f" leadingIcon={icon} aria-labelledby="" />);
    render(<Link href="#g">{maybeTitle ?? 'Docs'}</Link>);
    render(<Link href="#h" leadingIcon={icon} aria-label="Home" />);
    // a general string cannot be proven non-empty by the type: it compiles, and the run time reports it (see Link.test.tsx)
    const anyString: string = '';
    render(<Link href="#i" leadingIcon={icon} aria-label={anyString} />);
    expect(screen.getAllByRole('link')).toHaveLength(9);
  });
});
