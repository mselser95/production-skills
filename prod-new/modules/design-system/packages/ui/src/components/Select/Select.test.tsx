// provenance: candidate; ttl: 2027-06-30; subject: Select is a native single-select with an associated label, hint and error wired by aria-describedby, aria-invalid only while invalid, an owned role, multiple and size, a placeholder option that makes required validation fire, and both controlled and uncontrolled use; pinning: true
import { render, screen } from '@testing-library/react';
import { userEvent } from '@testing-library/user-event';
import { StrictMode, createRef, useState } from 'react';
import { describe, expect, it, vi } from 'vitest';
import { expectAccessibleName } from '../../../test/support/a11y.ts';
import { descriptionOf } from '../../../test/support/form.ts';
import { Select } from './Select.tsx';

/** The element as the native select it must be: fails loudly when a control is built from anything else. */
function selectOf(element: HTMLElement): HTMLSelectElement {
  if (!(element instanceof HTMLSelectElement)) throw new Error(`expected a native <select>, found <${element.localName}>`);
  return element;
}

const fruit = (
  <>
    <option value="apple">Apple</option>
    <option value="pear">Pear</option>
    <option value="plum">Plum</option>
  </>
);

describe('Select label', () => {
  it('is a native single select with the combobox role, whose accessible name is its visible label', () => {
    render(<Select label="Fruit">{fruit}</Select>);
    const select = selectOf(screen.getByRole('combobox', { name: 'Fruit' }));
    expect(select.multiple).toBe(false);
    expectAccessibleName(select, 'Fruit');
  });

  it('ties the label to the select by for and id, and clicking the label focuses the select', async () => {
    const user = userEvent.setup();
    const { container } = render(<Select label="Fruit">{fruit}</Select>);
    const select = selectOf(screen.getByRole('combobox'));
    expect(container.querySelector('label')?.getAttribute('for')).toBe(select.id);
    expect(select.id).not.toBe('');
    await user.click(screen.getByText('Fruit'));
    expect(document.activeElement).toBe(select);
  });

  it('takes no hard-coded id: two selects get different ids, and a caller id is used by the label', () => {
    const { container } = render(
      <>
        <Select label="One">{fruit}</Select>
        <Select label="Two">{fruit}</Select>
        <Select label="Three" id="mine">{fruit}</Select>
      </>,
    );
    const [one, two] = screen.getAllByRole('combobox');
    expect(one?.id).not.toBe(two?.id);
    expect(screen.getByRole('combobox', { name: 'Three' }).id).toBe('mine');
    expect(container.querySelector('label[for="mine"]')).not.toBeNull();
  });

  it('marks a required select natively and keeps the asterisk out of the name', () => {
    render(<Select label="Fruit" required>{fruit}</Select>);
    const select = selectOf(screen.getByRole('combobox', { name: 'Fruit' }));
    expect(select.required).toBe(true);
    expect(document.querySelector('.ds-select__required')?.getAttribute('aria-hidden')).toBe('true');
  });

  it('has no asterisk and is not required by default', () => {
    render(<Select label="Fruit">{fruit}</Select>);
    expect(selectOf(screen.getByRole('combobox')).required).toBe(false);
    expect(document.querySelector('.ds-select__required')).toBeNull();
  });
});

describe('Select hint and error', () => {
  it('describes the select by its hint', () => {
    render(<Select label="Fruit" hint="Pick one">{fruit}</Select>);
    expect(descriptionOf(screen.getByRole('combobox'))).toEqual(['Pick one']);
  });

  it('describes the select by its error, marks it invalid and announces the error as an alert', () => {
    render(<Select label="Fruit" error="Choose a fruit">{fruit}</Select>);
    const select = screen.getByRole('combobox', { name: 'Fruit' });
    expect(select.getAttribute('aria-invalid')).toBe('true');
    expect(descriptionOf(select)).toEqual(['Choose a fruit']);
    expect(screen.getByRole('alert').textContent).toBe('Choose a fruit');
  });

  it('describes the select by hint and error together, in that order, after a caller description', () => {
    render(
      <>
        <p id="note">Note</p>
        <Select label="Fruit" aria-describedby="note" hint="Hint" error="Error">{fruit}</Select>
      </>,
    );
    expect(descriptionOf(screen.getByRole('combobox'))).toEqual(['Note', 'Hint', 'Error']);
  });

  it('keeps the error wired when the message arrives later', () => {
    const { rerender } = render(<Select label="Fruit" hint="Hint">{fruit}</Select>);
    expect(descriptionOf(screen.getByRole('combobox'))).toEqual(['Hint']);
    rerender(<Select label="Fruit" hint="Hint" error="Bad">{fruit}</Select>);
    expect(descriptionOf(screen.getByRole('combobox'))).toEqual(['Hint', 'Bad']);
  });

  it('carries no aria-invalid and no aria-describedby while valid, and never aria-invalid="false"', () => {
    const { rerender } = render(<Select label="Fruit">{fruit}</Select>);
    const select = screen.getByRole('combobox');
    expect(select.hasAttribute('aria-invalid')).toBe(false);
    expect(select.hasAttribute('aria-describedby')).toBe(false);
    rerender(<Select label="Fruit" error="Bad">{fruit}</Select>);
    expect(select.getAttribute('aria-invalid')).toBe('true');
    rerender(<Select label="Fruit">{fruit}</Select>);
    expect(select.hasAttribute('aria-invalid')).toBe(false);
    expect(select.hasAttribute('aria-describedby')).toBe(false);
    expect(screen.queryByRole('alert')).toBeNull();
  });

  it('invalid with no message sets aria-invalid and no alert', () => {
    render(<Select label="Fruit" invalid>{fruit}</Select>);
    expect(screen.getByRole('combobox').getAttribute('aria-invalid')).toBe('true');
    expect(screen.queryByRole('alert')).toBeNull();
  });

  it('announcing an error does not move focus', async () => {
    const user = userEvent.setup();
    const { rerender } = render(
      <>
        <button type="button">Elsewhere</button>
        <Select label="Fruit">{fruit}</Select>
      </>,
    );
    await user.click(screen.getByRole('button', { name: 'Elsewhere' }));
    rerender(
      <>
        <button type="button">Elsewhere</button>
        <Select label="Fruit" error="Bad">{fruit}</Select>
      </>,
    );
    expect(document.activeElement).toBe(screen.getByRole('button', { name: 'Elsewhere' }));
  });

  it('an empty error string is no error', () => {
    render(<Select label="Fruit" error="">{fruit}</Select>);
    expect(screen.getByRole('combobox').hasAttribute('aria-invalid')).toBe(false);
    expect(screen.queryByRole('alert')).toBeNull();
  });
});

describe('Select owned attributes', () => {
  it('a caller cannot fake an invalid state or drop the wiring', () => {
    render(<Select label="Fruit" aria-invalid="true" hint="Hint">{fruit}</Select>);
    const select = screen.getByRole('combobox');
    expect(select.hasAttribute('aria-invalid')).toBe(false);
    expect(descriptionOf(select)).toEqual(['Hint']);
  });

  it('a role passed through a cast is dropped: the combobox role stays and no role attribute is written', () => {
    const stray: Record<string, string> = { role: 'listbox' };
    render(<Select label="Fruit" {...stray}>{fruit}</Select>);
    expect(screen.queryByRole('listbox')).toBeNull();
    expect(screen.getByRole('combobox').getAttribute('role')).toBeNull();
  });

  it('multiple and size passed through a cast are dropped: the control stays a single select, not a list box', () => {
    const stray: Record<string, string | boolean> = { multiple: true, size: '4' };
    render(<Select label="Fruit" {...stray}>{fruit}</Select>);
    const select = selectOf(screen.getByRole('combobox', { name: 'Fruit' }));
    expect(select.multiple).toBe(false);
    expect(select.hasAttribute('multiple')).toBe(false);
    expect(select.hasAttribute('size')).toBe(false);
    expect(screen.queryByRole('listbox')).toBeNull();
  });

  it('passes name, autocomplete and other native attributes through', () => {
    render(<Select label="Fruit" name="fruit" autoComplete="off" data-probe="yes">{fruit}</Select>);
    const select = screen.getByRole('combobox');
    expect(select.getAttribute('name')).toBe('fruit');
    expect(select.getAttribute('autocomplete')).toBe('off');
    expect(select.getAttribute('data-probe')).toBe('yes');
  });

  it('forwards ref to the native select (object and callback refs)', () => {
    const objectRef = createRef<HTMLSelectElement>();
    const callback = vi.fn();
    render(
      <>
        <Select label="One" ref={objectRef}>{fruit}</Select>
        <Select label="Two" ref={callback}>{fruit}</Select>
      </>,
    );
    expect(objectRef.current).toBe(screen.getByRole('combobox', { name: 'One' }));
    expect(callback).toHaveBeenCalledWith(screen.getByRole('combobox', { name: 'Two' }));
  });

  it('writes no inline style', () => {
    render(<Select label="Fruit" hint="Hint" error="Bad" required placeholder="Choose">{fruit}</Select>);
    expect(document.querySelectorAll('[style]')).toHaveLength(0);
  });
});

describe('Select class contract', () => {
  it('is ds-select on the wrapper and ds-select__control on the select, with a caller class last, on the select', () => {
    const { container } = render(<Select label="Fruit" className="extra">{fruit}</Select>);
    expect(container.firstElementChild?.className).toBe('ds-select');
    expect(screen.getByRole('combobox').className).toBe('ds-select__control extra');
  });

  it('marks a disabled select on the wrapper', () => {
    const { container } = render(<Select label="Fruit" disabled>{fruit}</Select>);
    expect(container.firstElementChild?.className).toBe('ds-select ds-select--disabled');
  });
});

describe('Select options', () => {
  it('renders the caller options and option groups as native option and optgroup elements', () => {
    render(
      <Select label="Food">
        <optgroup label="Fruit">
          <option value="apple">Apple</option>
        </optgroup>
        <optgroup label="Veg">
          <option value="leek">Leek</option>
        </optgroup>
      </Select>,
    );
    const select = selectOf(screen.getByRole('combobox'));
    expect([...select.querySelectorAll('optgroup')].map((g) => g.label)).toEqual(['Fruit', 'Veg']);
    expect([...select.options].map((o) => o.value)).toEqual(['apple', 'leek']);
  });

  it('writes no role on any option and no key or click handler: the browser keeps the keyboard model and the popup', () => {
    const { container } = render(<Select label="Fruit" placeholder="Choose">{fruit}</Select>);
    expect(container.querySelectorAll('[role]').length).toBe(container.querySelectorAll('[role="alert"]').length);
    expect(container.querySelectorAll('[tabindex]')).toHaveLength(0);
  });
});

describe('Select placeholder', () => {
  it('renders the conventional first option: empty value, disabled, a direct child of the select, selected when no value is given', () => {
    render(<Select label="Fruit" placeholder="Choose a fruit">{fruit}</Select>);
    const select = selectOf(screen.getByRole('combobox'));
    const first = select.options[0];
    expect(first?.value).toBe('');
    expect(first?.disabled).toBe(true);
    expect(first?.textContent).toBe('Choose a fruit');
    expect(first?.parentElement).toBe(select);
    expect(select.value).toBe('');
    expect(select.options).toHaveLength(4);
  });

  it('no placeholder, no extra option, and the first option is the browser default', () => {
    render(<Select label="Fruit">{fruit}</Select>);
    const select = selectOf(screen.getByRole('combobox'));
    expect(select.options).toHaveLength(3);
    expect(select.value).toBe('apple');
  });

  it('an empty placeholder string is no placeholder', () => {
    render(<Select label="Fruit" placeholder="">{fruit}</Select>);
    expect(selectOf(screen.getByRole('combobox')).options).toHaveLength(3);
  });

  it('a required select left on the placeholder fails the browser constraint validation, and passes once a value is chosen', async () => {
    const user = userEvent.setup();
    render(<Select label="Fruit" required placeholder="Choose">{fruit}</Select>);
    const select = selectOf(screen.getByRole('combobox'));
    expect(select.validity.valueMissing).toBe(true);
    expect(select.checkValidity()).toBe(false);
    await user.selectOptions(select, 'pear');
    expect(select.validity.valueMissing).toBe(false);
    expect(select.checkValidity()).toBe(true);
  });

  it('a required select with no placeholder is valid at once (the first option is selected)', () => {
    render(<Select label="Fruit" required>{fruit}</Select>);
    expect(selectOf(screen.getByRole('combobox')).checkValidity()).toBe(true);
  });

  it('a defaultValue wins over the placeholder, and so does a controlled value', () => {
    render(
      <>
        <Select label="Uncontrolled" placeholder="Choose" defaultValue="plum">{fruit}</Select>
        <Select label="Controlled" placeholder="Choose" value="pear" onChange={() => undefined}>{fruit}</Select>
      </>,
    );
    expect(selectOf(screen.getByRole('combobox', { name: 'Uncontrolled' })).value).toBe('plum');
    expect(selectOf(screen.getByRole('combobox', { name: 'Controlled' })).value).toBe('pear');
  });
});

describe('Select disabled', () => {
  it('a disabled select is natively disabled, not focusable, takes no choice and is not submitted', async () => {
    const user = userEvent.setup();
    const onChange = vi.fn();
    render(
      <form>
        <Select label="Fruit" name="fruit" disabled defaultValue="pear" onChange={onChange}>{fruit}</Select>
      </form>,
    );
    const select = selectOf(screen.getByRole('combobox'));
    await user.tab();
    await user.selectOptions(select, 'plum');
    expect(select.disabled).toBe(true);
    expect(document.activeElement).not.toBe(select);
    expect(onChange).not.toHaveBeenCalled();
    expect(select.value).toBe('pear');
    const form = document.querySelector('form');
    expect(form === null ? ['no form'] : [...new FormData(form).keys()]).toEqual([]);
  });
});

describe('Select controlled and uncontrolled', () => {
  it('uncontrolled: starts from defaultValue and follows the choice, and the choice is submitted', async () => {
    const user = userEvent.setup();
    const onChange = vi.fn();
    render(
      <form>
        <Select label="Fruit" name="fruit" defaultValue="pear" onChange={onChange}>{fruit}</Select>
      </form>,
    );
    const select = selectOf(screen.getByRole('combobox'));
    expect(select.value).toBe('pear');
    await user.selectOptions(select, 'plum');
    expect(select.value).toBe('plum');
    expect(onChange).toHaveBeenCalledTimes(1);
    const form = document.querySelector('form');
    expect(form === null ? [] : [...new FormData(form).entries()]).toEqual([['fruit', 'plum']]);
  });

  it('controlled: shows the value it is given, and only a parent update changes it', async () => {
    const user = userEvent.setup();
    function Parent() {
      const [value, setValue] = useState('apple');
      return (
        <Select label="Fruit" value={value} onChange={(event) => setValue(event.target.value === 'plum' ? 'pear' : event.target.value)}>
          {fruit}
        </Select>
      );
    }
    render(<Parent />);
    const select = selectOf(screen.getByRole('combobox'));
    expect(select.value).toBe('apple');
    await user.selectOptions(select, 'plum');
    expect(select.value).toBe('pear');
  });

  it('controlled with a parent that never updates: the value does not move', async () => {
    const user = userEvent.setup();
    render(<Select label="Fruit" value="apple" onChange={() => undefined}>{fruit}</Select>);
    const select = selectOf(screen.getByRole('combobox'));
    await user.selectOptions(select, 'plum');
    expect(select.value).toBe('apple');
  });

  it('never changes context by itself: a choice only calls the caller onChange, and nothing else happens (no submit, no navigation)', async () => {
    const user = userEvent.setup();
    const onSubmit = vi.fn((event: { preventDefault: () => void }) => {
      event.preventDefault();
    });
    const onChange = vi.fn();
    render(
      <form onSubmit={onSubmit}>
        <Select label="Fruit" onChange={onChange}>{fruit}</Select>
      </form>,
    );
    await user.selectOptions(screen.getByRole('combobox'), 'plum');
    expect(onChange).toHaveBeenCalledTimes(1);
    expect(onSubmit).not.toHaveBeenCalled();
  });
});

describe('Select id the caller leaves unusable', () => {
  // An empty id is not "the caller's id": the label's for would point nowhere and the hint id would be "-hint" on every such field.
  // An id with ASCII whitespace is refused the same way: in aria-describedby it would be read as two ids.
  it.each([[''], ['a b'], [' '], ['a\tb']])('id=%j is replaced by a generated id: named, described, unique across two instances', (bad) => {
    const { container } = render(
      <>
        <Select label="One" id={bad} hint="Hint one" error="Error one">{fruit}</Select>
        <Select label="Two" id={bad} hint="Hint two">{fruit}</Select>
      </>,
    );
    const one = screen.getByRole('combobox', { name: 'One' });
    const two = screen.getByRole('combobox', { name: 'Two' });
    expect(one.id).not.toBe('');
    expect(one.id).not.toBe(two.id);
    expect(/\s/.test(one.id + two.id)).toBe(false);
    expect(container.querySelector(`label[for="${one.id}"]`)?.textContent).toBe('One');
    expect(descriptionOf(one)).toEqual(['Hint one', 'Error one']);
    expect(descriptionOf(two)).toEqual(['Hint two']);
    const ids = [...container.querySelectorAll('[id]')].map((e) => e.id);
    expect(new Set(ids).size).toBe(ids.length);
    expect(ids.every((id) => id !== '' && !id.startsWith('-'))).toBe(true);
  });

  it('reports once in development, naming the component and the rejected id, when it replaces a caller id', () => {
    const error = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    try {
      const { rerender } = render(<Select label="One" id="a b">{fruit}</Select>);
      expect(error).toHaveBeenCalledTimes(1);
      const message = String(error.mock.calls[0]?.[0]);
      expect(message).toContain('Select');
      expect(message).toContain('"a b"');
      rerender(<Select label="One" id="a b">{fruit}</Select>);
      expect(error, 'a re-render of the same instance does not report again').toHaveBeenCalledTimes(1);
      expect(screen.getByRole('combobox', { name: 'One' }).id).not.toBe('a b');
    } finally {
      error.mockRestore();
    }
  });

  it('reports once under StrictMode too, and for an empty id', () => {
    const error = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    try {
      const { rerender } = render(<StrictMode><Select label="One" id="">{fruit}</Select></StrictMode>);
      expect(error).toHaveBeenCalledTimes(1);
      expect(String(error.mock.calls[0]?.[0])).toContain('""');
      rerender(<StrictMode><Select label="One" id="">{fruit}</Select></StrictMode>);
      expect(error).toHaveBeenCalledTimes(1);
    } finally {
      error.mockRestore();
    }
  });

  it('reports nothing for a valid or an absent caller id, and nothing in production', () => {
    const error = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    try {
      render(<StrictMode><><Select label="One" id="mine">{fruit}</Select><Select label="One">{fruit}</Select></></StrictMode>);
      expect(error).not.toHaveBeenCalled();
      vi.stubEnv('NODE_ENV', 'production');
      render(<Select label="One" id="a b">{fruit}</Select>);
      expect(error).not.toHaveBeenCalled();
    } finally {
      vi.unstubAllEnvs();
      error.mockRestore();
    }
  });

  it('a usable caller id (non-empty, no whitespace) is kept for the control, the hint and the error', () => {
    const { container } = render(<Select label="One" id="mine" hint="H" error="E">{fruit}</Select>);
    expect(screen.getByRole('combobox', { name: 'One' }).id).toBe('mine');
    expect(container.querySelector('#mine-hint')?.textContent).toBe('H');
    expect(container.querySelector('#mine-error')?.textContent).toBe('E');
  });

  it('the hint has no role: only the error is a live region', () => {
    const { container } = render(<Select label="One" hint="H">{fruit}</Select>);
    expect(container.querySelector('.ds-select__hint')?.hasAttribute('role')).toBe(false);
    expect(screen.queryByRole('alert')).toBeNull();
    expect(screen.queryByRole('status')).toBeNull();
    expect(screen.queryByRole('log')).toBeNull();
  });
});
