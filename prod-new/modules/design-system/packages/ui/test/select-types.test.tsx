// provenance: candidate; ttl: 2027-06-30; subject: the type of Select refuses a list box (multiple, size, an array value), a role, and the nameless form; compile-time facts checked by tsc in this repo's typecheck and by running the renders
// These live outside src/ on purpose: the source guard refuses `@ts-expect-error` under src/, and a type-level refusal needs one.
import { render, screen } from '@testing-library/react';
import { describe, expect, it } from 'vitest';
import { Select } from '../src/index.ts';
import type { SelectProps } from '../src/index.ts';

describe('what the Select type refuses', () => {
  it('multiple, size, an array value and a role are errors; a single value and a placeholder compile', () => {
    // @ts-expect-error multiple renders a list box, a different control
    render(<Select label="One" multiple><option>a</option></Select>);
    // @ts-expect-error size above one renders a list box, a different control
    render(<Select label="Two" size={4}><option>a</option></Select>);
    // the array value belongs to the multiple select (shown on the props type: rendering it would only make React warn)
    // @ts-expect-error an array is not a single value
    const refused: SelectProps = { label: 'Three', defaultValue: ['a'] };
    expect(refused.label).toBe('Three');
    // @ts-expect-error an array is not a single value
    const refusedValue: SelectProps = { label: 'Three', value: ['a'] };
    expect(refusedValue.label).toBe('Three');
    // @ts-expect-error role is owned by the component
    render(<Select label="Four" role="listbox"><option>a</option></Select>);
    // @ts-expect-error a select with no label does not compile
    render(<Select><option>a</option></Select>);
    render(<Select label="Five" placeholder="Choose" defaultValue="a"><option value="a">a</option></Select>);
    expect(screen.getAllByRole('combobox')).toHaveLength(5);
  });
});
