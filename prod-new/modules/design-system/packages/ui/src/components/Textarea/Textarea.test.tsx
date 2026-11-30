// provenance: candidate; ttl: 2027-06-30; subject: Textarea is a native textarea with an associated label, hint and error wired by aria-describedby, aria-invalid only while invalid, a default of three rows, and both controlled and uncontrolled use; pinning: true
import { render, screen } from '@testing-library/react';
import { userEvent } from '@testing-library/user-event';
import { StrictMode, createRef, useState } from 'react';
import { describe, expect, it, vi } from 'vitest';
import { expectAccessibleName } from '../../../test/support/a11y.ts';
import { descriptionOf, textareaOf } from '../../../test/support/form.ts';
import { TEXTAREA_DEFAULT_ROWS, Textarea } from './Textarea.tsx';

describe('Textarea label', () => {
  it('is a native <textarea> with the textbox role whose accessible name is its visible label', () => {
    render(<Textarea label="Email" />);
    const input = textareaOf(screen.getByRole('textbox', { name: 'Email' }));
    expect(input.localName).toBe('textarea');
    expect(input.hasAttribute('type')).toBe(false);
    expectAccessibleName(input, 'Email');
  });

  it('ties the label to the input by for and id, and clicking the label focuses the input', async () => {
    const user = userEvent.setup();
    const { container } = render(<Textarea label="Email" />);
    const input = textareaOf(screen.getByRole('textbox'));
    const label = container.querySelector('label');
    expect(label?.getAttribute('for')).toBe(input.id);
    expect(input.id).not.toBe('');
    await user.click(screen.getByText('Email'));
    expect(document.activeElement).toBe(input);
  });

  it('takes no hard-coded id: two inputs get different ids, and a caller id is used by the label', () => {
    const { container } = render(
      <>
        <Textarea label="One" />
        <Textarea label="Two" />
        <Textarea label="Three" id="mine" />
      </>,
    );
    const [one, two] = screen.getAllByRole('textbox');
    expect(one?.id).not.toBe(two?.id);
    expect(screen.getByRole('textbox', { name: 'Three' }).id).toBe('mine');
    expect(container.querySelector('label[for="mine"]')).not.toBeNull();
  });

  it('marks a required field natively and keeps the asterisk out of the name', () => {
    render(<Textarea label="Name" required />);
    const input = textareaOf(screen.getByRole('textbox', { name: 'Name' }));
    expect(input.required).toBe(true);
    expect(document.querySelector('.ds-textarea__required')?.getAttribute('aria-hidden')).toBe('true');
  });

  it('has no asterisk and is not required by default', () => {
    render(<Textarea label="Name" />);
    expect(textareaOf(screen.getByRole('textbox')).required).toBe(false);
    expect(document.querySelector('.ds-textarea__required')).toBeNull();
  });
});

describe('Textarea hint and error', () => {
  it('describes the field by its hint', () => {
    render(<Textarea label="Email" hint="We never share it" />);
    expect(descriptionOf(screen.getByRole('textbox'))).toEqual(['We never share it']);
  });

  it('describes the field by its error, marks it invalid and announces the error as an alert', () => {
    render(<Textarea label="Email" error="Enter a valid address" />);
    const input = screen.getByRole('textbox', { name: 'Email' });
    expect(input.getAttribute('aria-invalid')).toBe('true');
    expect(descriptionOf(input)).toEqual(['Enter a valid address']);
    expect(screen.getByRole('alert').textContent).toBe('Enter a valid address');
  });

  it('describes the field by hint and error together, in that order, after a caller description', () => {
    render(
      <>
        <p id="note">Note</p>
        <Textarea label="Email" aria-describedby="note" hint="Hint" error="Error" />
      </>,
    );
    expect(descriptionOf(screen.getByRole('textbox'))).toEqual(['Note', 'Hint', 'Error']);
  });

  it('keeps the error wired when the field is invalid and the message arrives later', () => {
    const { rerender } = render(<Textarea label="Email" hint="Hint" />);
    expect(descriptionOf(screen.getByRole('textbox'))).toEqual(['Hint']);
    rerender(<Textarea label="Email" hint="Hint" error="Bad" />);
    expect(descriptionOf(screen.getByRole('textbox'))).toEqual(['Hint', 'Bad']);
  });

  it('carries no aria-invalid and no aria-describedby while valid, and never aria-invalid="false"', () => {
    const { rerender } = render(<Textarea label="Email" />);
    const input = screen.getByRole('textbox');
    expect(input.hasAttribute('aria-invalid')).toBe(false);
    expect(input.hasAttribute('aria-describedby')).toBe(false);
    rerender(<Textarea label="Email" error="Bad" />);
    expect(input.getAttribute('aria-invalid')).toBe('true');
    rerender(<Textarea label="Email" />);
    expect(input.hasAttribute('aria-invalid')).toBe(false);
    expect(input.hasAttribute('aria-describedby')).toBe(false);
    expect(screen.queryByRole('alert')).toBeNull();
  });

  it('invalid with no message sets aria-invalid and no alert', () => {
    render(<Textarea label="Email" invalid />);
    expect(screen.getByRole('textbox').getAttribute('aria-invalid')).toBe('true');
    expect(screen.queryByRole('alert')).toBeNull();
  });

  it('announcing an error does not move focus', async () => {
    const user = userEvent.setup();
    const { rerender } = render(
      <>
        <button type="button">Elsewhere</button>
        <Textarea label="Email" />
      </>,
    );
    await user.click(screen.getByRole('button', { name: 'Elsewhere' }));
    rerender(
      <>
        <button type="button">Elsewhere</button>
        <Textarea label="Email" error="Bad" />
      </>,
    );
    expect(document.activeElement).toBe(screen.getByRole('button', { name: 'Elsewhere' }));
  });

  it('an empty error string is no error', () => {
    render(<Textarea label="Email" error="" />);
    expect(screen.getByRole('textbox').hasAttribute('aria-invalid')).toBe(false);
    expect(screen.queryByRole('alert')).toBeNull();
  });
});

describe('Textarea owned attributes', () => {
  it('a caller cannot fake an invalid state or drop the wiring', () => {
    render(<Textarea label="Email" aria-invalid="true" hint="Hint" />);
    const input = screen.getByRole('textbox');
    expect(input.hasAttribute('aria-invalid')).toBe(false);
    expect(descriptionOf(input)).toEqual(['Hint']);
  });

  it('passes autocomplete and other native attributes through', () => {
    render(<Textarea label="Email" autoComplete="email" name="mail" placeholder="you@example" maxLength={40} data-probe="yes" />);
    const input = screen.getByRole('textbox');
    expect(input.getAttribute('autocomplete')).toBe('email');
    expect(input.getAttribute('name')).toBe('mail');
    expect(input.getAttribute('placeholder')).toBe('you@example');
    expect(input.getAttribute('maxlength')).toBe('40');
    expect(input.getAttribute('data-probe')).toBe('yes');
  });

  it('forwards ref to the native input (object and callback refs)', () => {
    const objectRef = createRef<HTMLTextAreaElement>();
    const callback = vi.fn();
    render(
      <>
        <Textarea label="One" ref={objectRef} />
        <Textarea label="Two" ref={callback} />
      </>,
    );
    expect(objectRef.current).toBe(screen.getByRole('textbox', { name: 'One' }));
    expect(callback).toHaveBeenCalledWith(screen.getByRole('textbox', { name: 'Two' }));
  });

  it('writes no inline style', () => {
    render(<Textarea label="Email" hint="Hint" error="Bad" required />);
    expect(document.querySelectorAll('[style]')).toHaveLength(0);
  });
});

describe('Textarea class contract', () => {
  it('is ds-textarea on the wrapper and ds-textarea__control on the input, with a caller class last, on the input', () => {
    const { container } = render(<Textarea label="Email" className="extra" />);
    expect(container.firstElementChild?.className).toBe('ds-textarea');
    expect(screen.getByRole('textbox').className).toBe('ds-textarea__control extra');
  });

  it('marks a disabled field on the wrapper', () => {
    const { container } = render(<Textarea label="Email" disabled />);
    expect(container.firstElementChild?.className).toBe('ds-textarea ds-textarea--disabled');
  });
});

describe('Textarea disabled and read-only', () => {
  it('a disabled input is natively disabled, not focusable and takes no typing', async () => {
    const user = userEvent.setup();
    const onChange = vi.fn();
    render(<Textarea label="Email" disabled onChange={onChange} />);
    const input = textareaOf(screen.getByRole('textbox'));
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
    render(<Textarea label="Email" readOnly defaultValue="fixed" onChange={onChange} />);
    const input = textareaOf(screen.getByRole('textbox'));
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
        <Textarea label="Kept" name="kept" readOnly defaultValue="a" />
        <Textarea label="Dropped" name="dropped" disabled defaultValue="b" />
      </form>,
    );
    const form = document.querySelector('form');
    expect(form === null ? [] : [...new FormData(form).keys()]).toEqual(['kept']);
  });
});

describe('Textarea controlled and uncontrolled', () => {
  it('uncontrolled: starts from defaultValue and follows typing', async () => {
    const user = userEvent.setup();
    const onChange = vi.fn();
    render(<Textarea label="Name" defaultValue="Ada" onChange={onChange} />);
    const input = textareaOf(screen.getByRole('textbox'));
    expect(input.value).toBe('Ada');
    await user.type(input, ' L');
    expect(input.value).toBe('Ada L');
    expect(onChange).toHaveBeenCalledTimes(2);
  });

  it('controlled: shows the value it is given, and only a parent update changes it', async () => {
    const user = userEvent.setup();
    function Parent() {
      const [value, setValue] = useState('x');
      return <Textarea label="Name" value={value} onChange={(event) => setValue(event.target.value.toUpperCase())} />;
    }
    render(<Parent />);
    const input = textareaOf(screen.getByRole('textbox'));
    expect(input.value).toBe('x');
    await user.type(input, 'yz');
    expect(input.value).toBe('XYZ');
  });

  it('controlled with a parent that never updates: the value does not move', async () => {
    const user = userEvent.setup();
    render(<Textarea label="Name" value="fixed" onChange={() => undefined} />);
    const input = textareaOf(screen.getByRole('textbox'));
    await user.type(input, 'abc');
    expect(input.value).toBe('fixed');
  });
});

describe('Textarea role and rows', () => {
  it('a role passed through a cast is dropped: the textbox role stays', () => {
    const stray: Record<string, string> = { role: 'button' };
    render(<Textarea label="Field" {...stray} />);
    expect(screen.queryByRole('button')).toBeNull();
    expect(textareaOf(screen.getByRole('textbox')).getAttribute('role')).toBeNull();
  });

  it('shows TEXTAREA_DEFAULT_ROWS lines when no rows are passed, and passes a caller rows through', () => {
    render(
      <>
        <Textarea label="Default" />
        <Textarea label="Tall" rows={8} />
        <Textarea label="Undefined" rows={undefined} />
      </>,
    );
    expect(TEXTAREA_DEFAULT_ROWS).toBe(3);
    expect(textareaOf(screen.getByRole('textbox', { name: 'Default' })).rows).toBe(3);
    expect(textareaOf(screen.getByRole('textbox', { name: 'Tall' })).rows).toBe(8);
    expect(textareaOf(screen.getByRole('textbox', { name: 'Undefined' })).rows).toBe(3);
  });

  it('takes several lines: Enter adds a line break to the value and does not submit the form', async () => {
    const user = userEvent.setup();
    const onSubmit = vi.fn((event: { preventDefault: () => void }) => event.preventDefault());
    render(
      <form onSubmit={onSubmit}>
        <Textarea label="Notes" />
      </form>,
    );
    const field = textareaOf(screen.getByRole('textbox'));
    await user.type(field, 'one{Enter}two');
    expect(field.value).toBe('one\ntwo');
    expect(onSubmit).not.toHaveBeenCalled();
  });

  it('long content stays in the control and is not clipped by a fixed size: no inline style, the value is whole', () => {
    const long = Array.from({ length: 60 }, (_, index) => `line ${String(index)}`).join('\n');
    render(<Textarea label="Notes" defaultValue={long} rows={3} />);
    const field = textareaOf(screen.getByRole('textbox'));
    expect(field.value).toBe(long);
    expect(field.hasAttribute('style')).toBe(false);
  });

  it('has no character counter and no live region of its own: only the error is an alert', () => {
    render(<Textarea label="Notes" maxLength={100} hint="Hint" error="Bad" />);
    expect(document.querySelectorAll('[aria-live]')).toHaveLength(0);
    expect(screen.getAllByRole('alert')).toHaveLength(1);
    expect(screen.queryByRole('status')).toBeNull();
  });
});

describe('Textarea id the caller leaves unusable', () => {
  // An empty id is not "the caller's id": the label's for would point nowhere and the hint id would be "-hint" on every such field.
  // An id with ASCII whitespace is refused the same way: in aria-describedby it would be read as two ids.
  it.each([[''], ['a b'], [' '], ['a\tb']])('id=%j is replaced by a generated id: named, described, unique across two instances', (bad) => {
    const { container } = render(
      <>
        <Textarea label="One" id={bad} hint="Hint one" error="Error one" />
        <Textarea label="Two" id={bad} hint="Hint two" />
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
      const { rerender } = render(<Textarea label="One" id="a b" />);
      expect(error).toHaveBeenCalledTimes(1);
      const message = String(error.mock.calls[0]?.[0]);
      expect(message).toContain('Textarea');
      expect(message).toContain('"a b"');
      rerender(<Textarea label="One" id="a b" />);
      expect(error, 'a re-render of the same instance does not report again').toHaveBeenCalledTimes(1);
      expect(screen.getByRole('textbox', { name: 'One' }).id).not.toBe('a b');
    } finally {
      error.mockRestore();
    }
  });

  it('reports once under StrictMode too, and for an empty id', () => {
    const error = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    try {
      const { rerender } = render(<StrictMode><Textarea label="One" id="" /></StrictMode>);
      expect(error).toHaveBeenCalledTimes(1);
      expect(String(error.mock.calls[0]?.[0])).toContain('""');
      rerender(<StrictMode><Textarea label="One" id="" /></StrictMode>);
      expect(error).toHaveBeenCalledTimes(1);
    } finally {
      error.mockRestore();
    }
  });

  it('reports nothing for a valid or an absent caller id, and nothing in production', () => {
    const error = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    try {
      render(<StrictMode><><Textarea label="One" id="mine" /><Textarea label="One" /></></StrictMode>);
      expect(error).not.toHaveBeenCalled();
      vi.stubEnv('NODE_ENV', 'production');
      render(<Textarea label="One" id="a b" />);
      expect(error).not.toHaveBeenCalled();
    } finally {
      vi.unstubAllEnvs();
      error.mockRestore();
    }
  });

  it('a usable caller id (non-empty, no whitespace) is kept for the control, the hint and the error', () => {
    const { container } = render(<Textarea label="One" id="mine" hint="H" error="E" />);
    expect(screen.getByRole('textbox', { name: 'One' }).id).toBe('mine');
    expect(container.querySelector('#mine-hint')?.textContent).toBe('H');
    expect(container.querySelector('#mine-error')?.textContent).toBe('E');
  });

  it('the hint has no role: only the error is a live region', () => {
    const { container } = render(<Textarea label="One" hint="H" />);
    expect(container.querySelector('.ds-textarea__hint')?.hasAttribute('role')).toBe(false);
    expect(screen.queryByRole('alert')).toBeNull();
    expect(screen.queryByRole('status')).toBeNull();
    expect(screen.queryByRole('log')).toBeNull();
  });
});
