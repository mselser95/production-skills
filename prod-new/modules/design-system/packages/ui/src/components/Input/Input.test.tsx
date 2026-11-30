// provenance: candidate; ttl: 2027-06-30; subject: Input is a native text input with an associated label, hint and error wired by aria-describedby, aria-invalid only while invalid, and both controlled and uncontrolled use; pinning: true
import { render, screen } from '@testing-library/react';
import { userEvent } from '@testing-library/user-event';
import { StrictMode, createRef, useState } from 'react';
import { describe, expect, it, vi } from 'vitest';
import { expectAccessibleName } from '../../../test/support/a11y.ts';
import { descriptionOf, inputOf } from '../../../test/support/form.ts';
import { Input } from './Input.tsx';

describe('Input label', () => {
  it('is a native text input whose accessible name is its visible label', () => {
    render(<Input label="Email" />);
    const input = inputOf(screen.getByRole('textbox', { name: 'Email' }));
    expect(input.getAttribute('type')).toBe('text');
    expectAccessibleName(input, 'Email');
  });

  it('ties the label to the input by for and id, and clicking the label focuses the input', async () => {
    const user = userEvent.setup();
    const { container } = render(<Input label="Email" />);
    const input = inputOf(screen.getByRole('textbox'));
    const label = container.querySelector('label');
    expect(label?.getAttribute('for')).toBe(input.id);
    expect(input.id).not.toBe('');
    await user.click(screen.getByText('Email'));
    expect(document.activeElement).toBe(input);
  });

  it('takes no hard-coded id: two inputs get different ids, and a caller id is used by the label', () => {
    const { container } = render(
      <>
        <Input label="One" />
        <Input label="Two" />
        <Input label="Three" id="mine" />
      </>,
    );
    const [one, two] = screen.getAllByRole('textbox');
    expect(one?.id).not.toBe(two?.id);
    expect(screen.getByRole('textbox', { name: 'Three' }).id).toBe('mine');
    expect(container.querySelector('label[for="mine"]')).not.toBeNull();
  });

  it('marks a required field natively and keeps the asterisk out of the name', () => {
    render(<Input label="Name" required />);
    const input = inputOf(screen.getByRole('textbox', { name: 'Name' }));
    expect(input.required).toBe(true);
    expect(document.querySelector('.ds-input__required')?.getAttribute('aria-hidden')).toBe('true');
  });

  it('has no asterisk and is not required by default', () => {
    render(<Input label="Name" />);
    expect(inputOf(screen.getByRole('textbox')).required).toBe(false);
    expect(document.querySelector('.ds-input__required')).toBeNull();
  });
});

describe('Input hint and error', () => {
  it('describes the field by its hint', () => {
    render(<Input label="Email" hint="We never share it" />);
    expect(descriptionOf(screen.getByRole('textbox'))).toEqual(['We never share it']);
  });

  it('describes the field by its error, marks it invalid and announces the error as an alert', () => {
    render(<Input label="Email" error="Enter a valid address" />);
    const input = screen.getByRole('textbox', { name: 'Email' });
    expect(input.getAttribute('aria-invalid')).toBe('true');
    expect(descriptionOf(input)).toEqual(['Enter a valid address']);
    expect(screen.getByRole('alert').textContent).toBe('Enter a valid address');
  });

  it('describes the field by hint and error together, in that order, after a caller description', () => {
    render(
      <>
        <p id="note">Note</p>
        <Input label="Email" aria-describedby="note" hint="Hint" error="Error" />
      </>,
    );
    expect(descriptionOf(screen.getByRole('textbox'))).toEqual(['Note', 'Hint', 'Error']);
  });

  it('keeps the error wired when the field is invalid and the message arrives later', () => {
    const { rerender } = render(<Input label="Email" hint="Hint" />);
    expect(descriptionOf(screen.getByRole('textbox'))).toEqual(['Hint']);
    rerender(<Input label="Email" hint="Hint" error="Bad" />);
    expect(descriptionOf(screen.getByRole('textbox'))).toEqual(['Hint', 'Bad']);
  });

  it('carries no aria-invalid and no aria-describedby while valid, and never aria-invalid="false"', () => {
    const { rerender } = render(<Input label="Email" />);
    const input = screen.getByRole('textbox');
    expect(input.hasAttribute('aria-invalid')).toBe(false);
    expect(input.hasAttribute('aria-describedby')).toBe(false);
    rerender(<Input label="Email" error="Bad" />);
    expect(input.getAttribute('aria-invalid')).toBe('true');
    rerender(<Input label="Email" />);
    expect(input.hasAttribute('aria-invalid')).toBe(false);
    expect(input.hasAttribute('aria-describedby')).toBe(false);
    expect(screen.queryByRole('alert')).toBeNull();
  });

  it('invalid with no message sets aria-invalid and no alert', () => {
    render(<Input label="Email" invalid />);
    expect(screen.getByRole('textbox').getAttribute('aria-invalid')).toBe('true');
    expect(screen.queryByRole('alert')).toBeNull();
  });

  it('announcing an error does not move focus', async () => {
    const user = userEvent.setup();
    const { rerender } = render(
      <>
        <button type="button">Elsewhere</button>
        <Input label="Email" />
      </>,
    );
    await user.click(screen.getByRole('button', { name: 'Elsewhere' }));
    rerender(
      <>
        <button type="button">Elsewhere</button>
        <Input label="Email" error="Bad" />
      </>,
    );
    expect(document.activeElement).toBe(screen.getByRole('button', { name: 'Elsewhere' }));
  });

  it('an empty error string is no error', () => {
    render(<Input label="Email" error="" />);
    expect(screen.getByRole('textbox').hasAttribute('aria-invalid')).toBe(false);
    expect(screen.queryByRole('alert')).toBeNull();
  });
});

describe('Input owned attributes', () => {
  it('a caller cannot change the type, fake an invalid state, or drop the wiring', () => {
    const fromJavaScript: Record<string, string> = { type: 'password' };
    render(<Input label="Email" {...fromJavaScript} aria-invalid="true" hint="Hint" />);
    const input = screen.getByRole('textbox');
    expect(input.getAttribute('type')).toBe('text');
    expect(input.hasAttribute('aria-invalid')).toBe(false);
    expect(descriptionOf(input)).toEqual(['Hint']);
  });

  it('passes autocomplete and other native attributes through', () => {
    render(<Input label="Email" autoComplete="email" inputMode="email" name="mail" placeholder="you@example" maxLength={40} data-probe="yes" />);
    const input = screen.getByRole('textbox');
    expect(input.getAttribute('autocomplete')).toBe('email');
    expect(input.getAttribute('inputmode')).toBe('email');
    expect(input.getAttribute('name')).toBe('mail');
    expect(input.getAttribute('placeholder')).toBe('you@example');
    expect(input.getAttribute('maxlength')).toBe('40');
    expect(input.getAttribute('data-probe')).toBe('yes');
  });

  it('forwards ref to the native input (object and callback refs)', () => {
    const objectRef = createRef<HTMLInputElement>();
    const callback = vi.fn();
    render(
      <>
        <Input label="One" ref={objectRef} />
        <Input label="Two" ref={callback} />
      </>,
    );
    expect(objectRef.current).toBe(screen.getByRole('textbox', { name: 'One' }));
    expect(callback).toHaveBeenCalledWith(screen.getByRole('textbox', { name: 'Two' }));
  });

  it('writes no inline style', () => {
    render(<Input label="Email" hint="Hint" error="Bad" required />);
    expect(document.querySelectorAll('[style]')).toHaveLength(0);
  });
});

describe('Input class contract', () => {
  it('is ds-input on the wrapper and ds-input__control on the input, with a caller class last, on the input', () => {
    const { container } = render(<Input label="Email" className="extra" />);
    expect(container.firstElementChild?.className).toBe('ds-input');
    expect(screen.getByRole('textbox').className).toBe('ds-input__control extra');
  });

  it('marks a disabled field on the wrapper', () => {
    const { container } = render(<Input label="Email" disabled />);
    expect(container.firstElementChild?.className).toBe('ds-input ds-input--disabled');
  });
});

describe('Input disabled and read-only', () => {
  it('a disabled input is natively disabled, not focusable and takes no typing', async () => {
    const user = userEvent.setup();
    const onChange = vi.fn();
    render(<Input label="Email" disabled onChange={onChange} />);
    const input = inputOf(screen.getByRole('textbox'));
    await user.tab();
    await user.type(input, 'abc');
    expect(input.disabled).toBe(true);
    expect(document.activeElement).not.toBe(input);
    expect(onChange).not.toHaveBeenCalled();
    expect(input.value).toBe('');
  });

  it('a read-only input stays focusable and shows its value but takes no typing', async () => {
    const user = userEvent.setup();
    const onChange = vi.fn();
    render(<Input label="Email" readOnly defaultValue="fixed" onChange={onChange} />);
    const input = inputOf(screen.getByRole('textbox'));
    await user.tab();
    expect(document.activeElement).toBe(input);
    await user.keyboard('abc');
    expect(input.readOnly).toBe(true);
    expect(input.value).toBe('fixed');
    expect(onChange).not.toHaveBeenCalled();
  });

  it('a read-only value is submitted with its form, a disabled one is not', () => {
    render(
      <form>
        <Input label="Kept" name="kept" readOnly defaultValue="a" />
        <Input label="Dropped" name="dropped" disabled defaultValue="b" />
      </form>,
    );
    const form = document.querySelector('form');
    expect(form === null ? [] : [...new FormData(form).keys()]).toEqual(['kept']);
  });
});

describe('Input controlled and uncontrolled', () => {
  it('uncontrolled: starts from defaultValue and follows typing', async () => {
    const user = userEvent.setup();
    const onChange = vi.fn();
    render(<Input label="Name" defaultValue="Ada" onChange={onChange} />);
    const input = inputOf(screen.getByRole('textbox'));
    expect(input.value).toBe('Ada');
    await user.type(input, ' L');
    expect(input.value).toBe('Ada L');
    expect(onChange).toHaveBeenCalledTimes(2);
  });

  it('controlled: shows the value it is given, and only a parent update changes it', async () => {
    const user = userEvent.setup();
    function Parent() {
      const [value, setValue] = useState('x');
      return <Input label="Name" value={value} onChange={(event) => setValue(event.target.value.toUpperCase())} />;
    }
    render(<Parent />);
    const input = inputOf(screen.getByRole('textbox'));
    expect(input.value).toBe('x');
    await user.type(input, 'yz');
    expect(input.value).toBe('XYZ');
  });

  it('controlled with a parent that never updates: the value does not move', async () => {
    const user = userEvent.setup();
    render(<Input label="Name" value="fixed" onChange={() => undefined} />);
    const input = inputOf(screen.getByRole('textbox'));
    await user.type(input, 'abc');
    expect(input.value).toBe('fixed');
  });
});

describe('Input type and role', () => {
  const cases: readonly (readonly ['text' | 'email' | 'url' | 'tel' | 'search', string])[] = [
    ['text', 'textbox'],
    ['email', 'textbox'],
    ['url', 'textbox'],
    ['tel', 'textbox'],
    ['search', 'searchbox'],
  ];
  for (const [type, role] of cases) {
    it(`type ${type} is the native type and keeps the ${role} role, named by its label`, () => {
      render(<Input label="Field" type={type} />);
      const input = inputOf(screen.getByRole(role, { name: 'Field' }));
      expect(input.getAttribute('type')).toBe(type);
    });
  }

  it('no type is text; a type outside the list (through a cast) falls back to text, password included', () => {
    const { rerender } = render(<Input label="Field" />);
    expect(inputOf(screen.getByRole('textbox')).getAttribute('type')).toBe('text');
    for (const stray of ['password', 'checkbox', 'submit', '']) {
      const props: Record<string, string> = { type: stray };
      rerender(<Input label="Field" {...props} />);
      expect(inputOf(screen.getByRole('textbox')).getAttribute('type'), stray).toBe('text');
    }
  });

  it('a role passed through a cast is dropped: the textbox role stays', () => {
    const stray: Record<string, string> = { role: 'button' };
    render(<Input label="Field" {...stray} />);
    expect(screen.queryByRole('button')).toBeNull();
    expect(inputOf(screen.getByRole('textbox')).getAttribute('role')).toBeNull();
  });
});

describe('Input id the caller leaves unusable', () => {
  // An empty id is not "the caller's id": the label's for would point nowhere and the hint id would be "-hint" on every such field.
  // An id with ASCII whitespace is refused the same way: in aria-describedby it would be read as two ids.
  it.each([[''], ['a b'], [' '], ['a\tb']])('id=%j is replaced by a generated id: named, described, unique across two instances', (bad) => {
    const { container } = render(
      <>
        <Input label="One" id={bad} hint="Hint one" error="Error one" />
        <Input label="Two" id={bad} hint="Hint two" />
      </>,
    );
    const one = screen.getByRole('textbox', { name: 'One' });
    const two = screen.getByRole('textbox', { name: 'Two' });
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
      const { rerender } = render(<Input label="One" id="a b" />);
      expect(error).toHaveBeenCalledTimes(1);
      const message = String(error.mock.calls[0]?.[0]);
      expect(message).toContain('Input');
      expect(message).toContain('"a b"');
      rerender(<Input label="One" id="a b" />);
      expect(error, 'a re-render of the same instance does not report again').toHaveBeenCalledTimes(1);
      expect(screen.getByRole('textbox', { name: 'One' }).id).not.toBe('a b');
    } finally {
      error.mockRestore();
    }
  });

  it('reports once under StrictMode too, and for an empty id', () => {
    const error = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    try {
      const { rerender } = render(<StrictMode><Input label="One" id="" /></StrictMode>);
      expect(error).toHaveBeenCalledTimes(1);
      expect(String(error.mock.calls[0]?.[0])).toContain('""');
      rerender(<StrictMode><Input label="One" id="" /></StrictMode>);
      expect(error).toHaveBeenCalledTimes(1);
    } finally {
      error.mockRestore();
    }
  });

  it('reports nothing for a valid or an absent caller id, and nothing in production', () => {
    const error = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    try {
      render(<StrictMode><><Input label="One" id="mine" /><Input label="One" /></></StrictMode>);
      expect(error).not.toHaveBeenCalled();
      vi.stubEnv('NODE_ENV', 'production');
      render(<Input label="One" id="a b" />);
      expect(error).not.toHaveBeenCalled();
    } finally {
      vi.unstubAllEnvs();
      error.mockRestore();
    }
  });

  it('a usable caller id (non-empty, no whitespace) is kept for the control, the hint and the error', () => {
    const { container } = render(<Input label="One" id="mine" hint="H" error="E" />);
    expect(screen.getByRole('textbox', { name: 'One' }).id).toBe('mine');
    expect(container.querySelector('#mine-hint')?.textContent).toBe('H');
    expect(container.querySelector('#mine-error')?.textContent).toBe('E');
  });

  it('the hint has no role: only the error is a live region', () => {
    const { container } = render(<Input label="One" hint="H" />);
    expect(container.querySelector('.ds-input__hint')?.hasAttribute('role')).toBe(false);
    expect(screen.queryByRole('alert')).toBeNull();
    expect(screen.queryByRole('status')).toBeNull();
    expect(screen.queryByRole('log')).toBeNull();
  });
});
