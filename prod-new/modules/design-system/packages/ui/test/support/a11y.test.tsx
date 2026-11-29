// provenance: candidate; ttl: 2027-06-30; subject: expectAccessibleName fails an unnamed interactive element and passes a named one
import { render, screen } from '@testing-library/react';
import { describe, expect, it } from 'vitest';
import { expectAccessibleName } from './a11y.ts';

describe('expectAccessibleName', () => {
  it('passes a button named by its text', () => {
    render(<button type="button">Save</button>);
    expectAccessibleName(screen.getByRole('button'));
    expectAccessibleName(screen.getByRole('button'), 'Save');
  });

  it('passes a button named by aria-label and one named by aria-labelledby', () => {
    render(
      <div>
        <button type="button" aria-label="Close" />
        <span id="lbl">Delete</span>
        <button type="button" aria-labelledby="lbl" />
      </div>,
    );
    const [first, second] = screen.getAllByRole('button');
    expect(first).toBeDefined();
    expect(second).toBeDefined();
    if (first === undefined || second === undefined) return;
    expectAccessibleName(first, 'Close');
    expectAccessibleName(second, 'Delete');
  });

  it('fails an icon-only button with no accessible name', () => {
    render(
      <button type="button">
        <span aria-hidden="true">x</span>
      </button>,
    );
    expect(() => expectAccessibleName(screen.getByRole('button'))).toThrow(/must have an accessible name/);
  });

  it('fails an empty button, and a name that is not the expected one', () => {
    render(<button type="button" />);
    expect(() => expectAccessibleName(screen.getByRole('button'))).toThrow();
    render(<button type="button">Other</button>);
    expect(() => expectAccessibleName(screen.getByRole('button', { name: 'Other' }), 'Save')).toThrow();
  });
});
