// provenance: candidate; ttl: 2027-06-30; subject: the README's checkbox-group idiom (a fieldset with a legend and a group error) is exposed as a named group, described by its error, and passes the rendered checks a real component passes
import { render, screen } from '@testing-library/react';
import { userEvent } from '@testing-library/user-event';
import { describe, expect, it } from 'vitest';
import { Checkbox } from '../src/index.ts';
import { CheckboxGroup } from './fixtures/form-idioms.tsx';
import { expectAccessibleName } from './support/a11y.ts';
import { descriptionOf, inputOf } from './support/form.ts';
import { ownedFindings, renderedCheck } from './support/rendered.ts';
import type { AnyComponent } from './support/rendered.ts';

const as = (c: unknown): AnyComponent => c as AnyComponent;
const OPTIONS = ['Replies', 'Mentions', 'Releases'] as const;

describe('a checkbox group is a fieldset with a legend', () => {
  it('is exposed as a group named by its legend, and every box is named by its own label', () => {
    render(<CheckboxGroup legend="Notify me about" options={OPTIONS} />);
    const group = screen.getByRole('group', { name: 'Notify me about' });
    expect(group.tagName).toBe('FIELDSET');
    for (const option of OPTIONS) expectAccessibleName(screen.getByRole('checkbox', { name: option }), option);
    expect(screen.getAllByRole('checkbox')).toHaveLength(OPTIONS.length);
  });

  it('a group error is an alert the whole group is described by, and the boxes are not marked invalid one by one', () => {
    render(<CheckboxGroup legend="Notify me about" options={OPTIONS} error="Pick at least one" />);
    expect(screen.getByRole('alert').textContent).toBe('Pick at least one');
    expect(descriptionOf(screen.getByRole('group'))).toEqual(['Pick at least one']);
    for (const box of screen.getAllByRole('checkbox')) expect(box.hasAttribute('aria-invalid')).toBe(false);
  });

  it('has no description and no alert while valid', () => {
    render(<CheckboxGroup legend="Notify me about" options={OPTIONS} />);
    expect(screen.getByRole('group').hasAttribute('aria-describedby')).toBe(false);
    expect(screen.queryByRole('alert')).toBeNull();
  });

  it('Tab walks the boxes in order, Space toggles the focused one, and the others stay as they were', async () => {
    const user = userEvent.setup();
    render(<CheckboxGroup legend="Notify me about" options={OPTIONS} />);
    const boxes = screen.getAllByRole('checkbox').map(inputOf);
    await user.tab();
    expect(document.activeElement).toBe(boxes[0]);
    await user.tab();
    await user.keyboard(' ');
    expect(boxes.map((b) => b.checked)).toEqual([false, true, false]);
    await user.tab();
    expect(document.activeElement).toBe(boxes[2]);
  });

  it('passes the rendered checks, and each checkbox in it keeps the attributes it owns', async () => {
    const make = () => <CheckboxGroup legend="Notify me about" options={OPTIONS} error="Pick at least one" />;
    expect(await renderedCheck(make)).toEqual([]);
    expect(ownedFindings(make(), as(Checkbox))).toEqual([]);
  });
});
