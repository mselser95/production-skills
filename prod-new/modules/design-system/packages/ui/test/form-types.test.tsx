// provenance: candidate; ttl: 2027-06-30; subject: the types of Input, Checkbox and Switch refuse what the components own (role, aria-checked, a type outside the list) and the nameless form of a Checkbox or Switch; compile-time facts, checked by tsc in this repo's typecheck and by running the renders
// These live outside src/ on purpose: the source guard refuses `@ts-expect-error` under src/, and a type-level refusal needs one.
import { render, screen } from '@testing-library/react';
import { describe, expect, it } from 'vitest';
import { Checkbox, Input, Switch } from '../src/index.ts';
import type { CheckboxProps, DistributiveOmit, SwitchProps } from '../src/index.ts';

describe('what the form-control types refuse', () => {
  it('Checkbox: a role is refused, and so is a checkbox with no children, aria-label or aria-labelledby', () => {
    // @ts-expect-error role is owned by the component
    render(<Checkbox role="switch">One</Checkbox>);
    // @ts-expect-error a nameless checkbox does not compile
    render(<Checkbox />);
    // @ts-expect-error indeterminate alone is no name
    render(<Checkbox indeterminate />);
    render(<Checkbox aria-label="Row 1" />);
    render(
      <>
        <span id="lbl">Row 2</span>
        <Checkbox aria-labelledby="lbl" />
      </>,
    );
    expect(screen.getAllByRole('checkbox')).toHaveLength(5);
  });

  it('Switch: aria-checked and role are refused, and a switch with no name does not compile', () => {
    // JSX never checks a hyphenated attribute name, so the refusal of aria-checked is shown on the props type itself
    // @ts-expect-error aria-checked is owned: the state is the input's checked
    const refused: SwitchProps = { 'aria-checked': 'true', children: 'One' };
    render(<Switch {...refused} />);
    // @ts-expect-error role is owned by the component
    render(<Switch role="checkbox">Two</Switch>);
    // @ts-expect-error a nameless switch does not compile
    render(<Switch />);
    render(<Switch aria-label="Three" />);
    render(
      <>
        <span id="lbl">Four</span>
        <Switch aria-labelledby="lbl" />
      </>,
    );
    expect(screen.getAllByRole('switch')).toHaveLength(5);
  });

  it('Input: role and a type outside the list are errors', () => {
    // @ts-expect-error role is owned by the component
    render(<Input label="One" role="button" />);
    // @ts-expect-error password is not an allowed type yet
    render(<Input label="Two" type="password" />);
    // @ts-expect-error a checkbox is not a text field
    render(<Input label="Three" type="checkbox" />);
    render(<Input label="Four" type="email" />);
    expect(screen.getAllByRole('textbox')).toHaveLength(4);
  });

  it('wrappers: DistributiveOmit keeps the union, so a wrapper that removes a key compiles; plain Omit is the documented form that does not', () => {
    type NoClassCheckbox = DistributiveOmit<CheckboxProps, 'className'>;
    function WrappedCheckbox(props: NoClassCheckbox) {
      return <Checkbox {...props} className="x" />;
    }
    type NoClassSwitch = DistributiveOmit<SwitchProps, 'className'>;
    function WrappedSwitch(props: NoClassSwitch) {
      return <Switch {...props} className="x" />;
    }
    type PlainOmit = Omit<CheckboxProps, 'className'>;
    function PlainWrapper(props: PlainOmit) {
      // @ts-expect-error plain Omit on the union drops the name requirement: the spread fits no member
      return <Checkbox {...props} className="x" />;
    }
    render(
      <>
        <WrappedCheckbox>One</WrappedCheckbox>
        <WrappedCheckbox aria-label="Two" />
        <WrappedSwitch>Three</WrappedSwitch>
        <PlainWrapper>Four</PlainWrapper>
      </>,
    );
    // @ts-expect-error the wrapper still demands a name
    render(<WrappedCheckbox />);
    expect(screen.getAllByRole('checkbox')).toHaveLength(4);
    expect(screen.getAllByRole('switch')).toHaveLength(1);
  });

  it('Checkbox and Switch: an optional title, null, a boolean and an empty aria-label are not names', () => {
    const maybeTitle = ((): string | undefined => 'Row')();
    // @ts-expect-error an optional title is not a name
    render(<Checkbox>{maybeTitle}</Checkbox>);
    // @ts-expect-error null is not content
    render(<Checkbox>{null}</Checkbox>);
    // @ts-expect-error an empty label is not a name
    render(<Checkbox aria-label="" />);
    // @ts-expect-error an empty labelledby is not a name
    render(<Checkbox aria-labelledby="" />);
    // @ts-expect-error an optional title is not a name
    render(<Switch>{maybeTitle}</Switch>);
    // @ts-expect-error a boolean draws nothing
    render(<Switch>{false}</Switch>);
    // @ts-expect-error an empty label is not a name
    render(<Switch aria-label="" />);
    // @ts-expect-error an empty labelledby is not a name
    render(<Switch aria-labelledby="" />);
    render(<Checkbox>{maybeTitle ?? 'Row'}</Checkbox>);
    expect(screen.getAllByRole('checkbox')).toHaveLength(5);
  });
});
