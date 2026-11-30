// provenance: candidate; ttl: 2027-06-30; subject: the IconButton types require an accessible name (aria-label or aria-labelledby) and an icon child, refuse the Button slots it replaces, and a wrapper that removes a key keeps the requirement through DistributiveOmit; compile-time facts, checked by tsc in this repo's typecheck and by running the renders
// These live outside src/ on purpose: the source guard refuses `@ts-expect-error` under src/, and a type-level refusal needs one.
import { render, screen } from '@testing-library/react';
import { describe, expect, it } from 'vitest';
import { IconButton } from '../src/index.ts';
import type { DistributiveOmit, IconButtonProps } from '../src/index.ts';

const icon = <svg focusable="false" />;

describe('what the IconButton types refuse', () => {
  it('a nameless IconButton does not compile; aria-label or aria-labelledby does', () => {
    // @ts-expect-error a nameless icon button does not compile
    render(<IconButton>{icon}</IconButton>);
    // @ts-expect-error a title is not an accessible name here
    render(<IconButton title="Close">{icon}</IconButton>);
    render(<IconButton aria-label="One">{icon}</IconButton>);
    render(
      <>
        <span id="lbl">Two</span>
        <IconButton aria-labelledby="lbl">{icon}</IconButton>
      </>,
    );
    expect(screen.getAllByRole('button')).toHaveLength(4);
  });

  it('the icon is the child, and the Button slots it replaces are refused', () => {
    // @ts-expect-error an icon button without its icon does not compile
    render(<IconButton aria-label="Three" />);
    // @ts-expect-error the icon is the child: there is no leadingIcon slot
    render(<IconButton aria-label="Four" leadingIcon={icon}>{icon}</IconButton>);
    // @ts-expect-error the icon is the child: there is no trailingIcon slot
    render(<IconButton aria-label="Five" trailingIcon={icon}>{icon}</IconButton>);
    expect(screen.getAllByRole('button')).toHaveLength(3);
  });

  it('wrappers: DistributiveOmit keeps the name requirement, so a wrapper that removes a key compiles; plain Omit does not', () => {
    type NoClass = DistributiveOmit<IconButtonProps, 'className'>;
    function Wrapped(props: NoClass) {
      return <IconButton {...props} className="x" />;
    }
    type PlainOmit = Omit<IconButtonProps, 'className'>;
    function PlainWrapper(props: PlainOmit) {
      // @ts-expect-error plain Omit on the union drops the name requirement: the spread fits no member
      return <IconButton {...props} className="x" />;
    }
    render(
      <>
        <Wrapped aria-label="One">{icon}</Wrapped>
        <PlainWrapper aria-label="Two">{icon}</PlainWrapper>
      </>,
    );
    // @ts-expect-error the wrapper still demands a name
    render(<Wrapped>{icon}</Wrapped>);
    expect(screen.getAllByRole('button')).toHaveLength(3);
  });

  it('an empty or optional label is not a name: aria-label="", aria-labelledby="" and a string | undefined do not compile', () => {
    const maybeLabel = ((): string | undefined => 'Close')();
    // @ts-expect-error an empty label is not a name
    render(<IconButton aria-label="">{icon}</IconButton>);
    // @ts-expect-error an empty labelledby is not a name
    render(<IconButton aria-labelledby="">{icon}</IconButton>);
    // @ts-expect-error an optional label must be handled first
    render(<IconButton aria-label={maybeLabel}>{icon}</IconButton>);
    render(<IconButton aria-label={maybeLabel ?? 'Close'}>{icon}</IconButton>);
    expect(screen.getAllByRole('button')).toHaveLength(4);
  });
});
