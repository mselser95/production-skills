// provenance: candidate; ttl: 2027-06-30; subject: the types of RadioGroup and Radio refuse a group with no legend, a role, and an option with no value or name; pinning: true
// These live outside src/ on purpose: the source guard refuses `@ts-expect-error` under src/, and a type-level refusal needs one.
import { render, screen } from '@testing-library/react';
import { describe, expect, it } from 'vitest';
import { Radio, RadioGroup } from '../src/index.ts';
import type { RadioGroupProps, RadioProps } from '../src/index.ts';

describe('what the radio-group types refuse', () => {
  it('a group with no legend does not compile; the legend may be any node', () => {
    render(
      // @ts-expect-error the group's name is mandatory
      <RadioGroup>
        <Radio value="a">A</Radio>
      </RadioGroup>,
    );
    render(
      // @ts-expect-error aria-label is not a way to name the group: the legend is the name
      <RadioGroup aria-label="Plan">
        <Radio value="a">A</Radio>
      </RadioGroup>,
    );
    render(
      <RadioGroup legend={<em>Plan</em>}>
        <Radio value="b">B</Radio>
      </RadioGroup>,
    );
    expect(screen.getAllByRole('radiogroup')).toHaveLength(3);
  });

  it('the group refuses the attributes it owns, and an option refuses the ones the group owns', () => {
    render(
      // @ts-expect-error role is owned by the component
      <RadioGroup legend="One" role="group">
        <Radio value="a">A</Radio>
      </RadioGroup>,
    );
    // JSX never checks a hyphenated attribute name, so the refusal of aria-invalid is shown on the props type itself
    // @ts-expect-error aria-invalid is owned: the error prop sets it
    const refused: RadioGroupProps = { legend: 'Two', 'aria-invalid': true, children: <Radio value="a">A</Radio> };
    render(<RadioGroup {...refused} />);
    render(
      <RadioGroup legend="Three">
        {/* @ts-expect-error the name is the group's */}
        <Radio value="a" name="x">
          A
        </Radio>
        {/* @ts-expect-error the selection is the group's */}
        <Radio value="b" checked>
          B
        </Radio>
        {/* @ts-expect-error required is the group's */}
        <Radio value="c" required>
          C
        </Radio>
      </RadioGroup>,
    );
    expect(screen.getAllByRole('radio').length).toBeGreaterThan(0);
  });

  it('an option needs a value and a name (children, aria-label or aria-labelledby)', () => {
    render(
      <RadioGroup legend="Four">
        {/* @ts-expect-error a radio without a value submits "on": the value is mandatory */}
        <Radio>A</Radio>
        {/* @ts-expect-error a nameless option does not compile */}
        <Radio value="b" />
        <Radio value="c" aria-label="C" />
      </RadioGroup>,
    );
    expect(screen.getAllByRole('radio')).toHaveLength(3);
  });

  it('an option refuses aria-invalid and aria-required: the group carries them', () => {
    // JSX never checks a hyphenated attribute name, so the refusal is shown on the props type itself
    // @ts-expect-error aria-invalid belongs to the group (the error prop sets it there)
    const invalid: RadioProps = { value: 'a', children: 'A', 'aria-invalid': true };
    // @ts-expect-error aria-required belongs to the group (the required prop writes it as the native attribute)
    const required: RadioProps = { value: 'b', children: 'B', 'aria-required': true };
    render(
      <RadioGroup legend="Five">
        <Radio {...invalid} />
        <Radio {...required} />
      </RadioGroup>,
    );
    expect(screen.getAllByRole('radio')).toHaveLength(2);
  });

  it('an option: an optional title, null and an empty aria-label are not names', () => {
    const maybeTitle = ((): string | undefined => 'A')();
    render(
      <RadioGroup legend="Plan">
        {/* @ts-expect-error an optional title is not a name */}
        <Radio value="a">{maybeTitle}</Radio>
        {/* @ts-expect-error null is not content */}
        <Radio value="b">{null}</Radio>
        {/* @ts-expect-error an empty label is not a name */}
        <Radio value="c" aria-label="" />
        {/* @ts-expect-error an empty labelledby is not a name */}
        <Radio value="d" aria-labelledby="" />
        <Radio value="e">{maybeTitle ?? 'E'}</Radio>
      </RadioGroup>,
    );
    expect(screen.getAllByRole('radio')).toHaveLength(5);
  });
});
