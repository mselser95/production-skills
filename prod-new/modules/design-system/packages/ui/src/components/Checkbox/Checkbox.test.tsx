// provenance: candidate; ttl: 2027-06-30; subject: Checkbox is a native checkbox inside its label, toggled by click on the label and by Space, with the mixed state set as a DOM property, forwarded refs, and controlled and uncontrolled use; pinning: true
import { render, screen } from '@testing-library/react';
import { userEvent } from '@testing-library/user-event';
import { StrictMode, createRef, useState } from 'react';
import { renderToString } from 'react-dom/server';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { expectAccessibleName } from '../../../test/support/a11y.ts';
import { inputOf } from '../../../test/support/form.ts';
import { Checkbox } from './Checkbox.tsx';

describe('Checkbox element', () => {
  it('is a native <input type="checkbox">, never a div with a role, named by its label', () => {
    const { container } = render(<Checkbox>Accept terms</Checkbox>);
    const box = inputOf(screen.getByRole('checkbox', { name: 'Accept terms' }));
    expect(box.getAttribute('type')).toBe('checkbox');
    expect(container.querySelector('div[role="checkbox"]')).toBeNull();
    expect(container.querySelector('[role="checkbox"]')).toBeNull();
    expectAccessibleName(box, 'Accept terms');
  });

  it('is named by aria-label when it has no visible label', () => {
    render(<Checkbox aria-label="Select row 3" />);
    expectAccessibleName(screen.getByRole('checkbox'), 'Select row 3');
    expect(document.querySelector('.ds-checkbox__label')).toBeNull();
  });

  it('passes native attributes through and writes no inline style', () => {
    render(
      <Checkbox name="terms" value="yes" required form="f1" data-probe="yes">
        Accept
      </Checkbox>,
    );
    const box = inputOf(screen.getByRole('checkbox'));
    expect(box.getAttribute('name')).toBe('terms');
    expect(box.getAttribute('value')).toBe('yes');
    expect(box.required).toBe(true);
    expect(box.getAttribute('form')).toBe('f1');
    expect(box.getAttribute('data-probe')).toBe('yes');
    expect(document.querySelectorAll('[style]')).toHaveLength(0);
  });

  it('owns its type: a caller cannot turn it into another kind of input', () => {
    const fromJavaScript = { type: 'text' };
    render(<Checkbox {...fromJavaScript}>Accept</Checkbox>);
    expect(screen.getByRole('checkbox').getAttribute('type')).toBe('checkbox');
  });

  it('is ds-checkbox on the label and ds-checkbox__control on the input, with a caller class last, on the input', () => {
    const { container } = render(<Checkbox className="extra">Accept</Checkbox>);
    expect(container.firstElementChild?.tagName).toBe('LABEL');
    expect(container.firstElementChild?.className).toBe('ds-checkbox');
    expect(screen.getByRole('checkbox').className).toBe('ds-checkbox__control extra');
  });
});

describe('Checkbox activation', () => {
  it('toggles by click on the box, click on the label text, and Space; Enter does not toggle', async () => {
    const user = userEvent.setup();
    const onChange = vi.fn();
    render(<Checkbox onChange={onChange}>Accept terms</Checkbox>);
    const box = inputOf(screen.getByRole('checkbox'));
    await user.tab();
    expect(document.activeElement).toBe(box);
    await user.keyboard(' ');
    expect(box.checked).toBe(true);
    await user.keyboard('{Enter}');
    expect(box.checked).toBe(true);
    await user.click(screen.getByText('Accept terms'));
    expect(box.checked).toBe(false);
    await user.click(box);
    expect(box.checked).toBe(true);
    expect(onChange).toHaveBeenCalledTimes(3);
  });

  it('a disabled checkbox is natively disabled, not focusable, and ignores the label click', async () => {
    const user = userEvent.setup();
    const onChange = vi.fn();
    render(
      <Checkbox disabled onChange={onChange}>
        Accept terms
      </Checkbox>,
    );
    const box = inputOf(screen.getByRole('checkbox'));
    await user.click(screen.getByText('Accept terms'));
    await user.tab();
    await user.keyboard(' ');
    expect(box.disabled).toBe(true);
    expect(box.checked).toBe(false);
    expect(document.activeElement).not.toBe(box);
    expect(onChange).not.toHaveBeenCalled();
    expect(document.querySelector('.ds-checkbox--disabled')).not.toBeNull();
  });
});

describe('Checkbox controlled and uncontrolled', () => {
  it('uncontrolled: starts from defaultChecked and follows the user', async () => {
    const user = userEvent.setup();
    render(<Checkbox defaultChecked>Accept</Checkbox>);
    const box = inputOf(screen.getByRole('checkbox'));
    expect(box.checked).toBe(true);
    await user.click(box);
    expect(box.checked).toBe(false);
  });

  it('controlled: follows the checked prop, and only a parent update changes it', async () => {
    const user = userEvent.setup();
    function Parent() {
      const [on, setOn] = useState(false);
      return (
        <Checkbox checked={on} onChange={(event) => setOn(event.target.checked)}>
          Accept
        </Checkbox>
      );
    }
    render(<Parent />);
    const box = inputOf(screen.getByRole('checkbox'));
    expect(screen.getByRole('checkbox', { checked: false })).toBe(box);
    await user.click(box);
    expect(screen.getByRole('checkbox', { checked: true })).toBe(box);
  });

  it('controlled with a parent that never updates: the box does not move', async () => {
    const user = userEvent.setup();
    render(
      <Checkbox checked={false} onChange={() => undefined}>
        Accept
      </Checkbox>,
    );
    const box = inputOf(screen.getByRole('checkbox'));
    await user.click(box);
    expect(box.checked).toBe(false);
  });
});

describe('Checkbox indeterminate', () => {
  it('is the DOM property, not an attribute', () => {
    render(<Checkbox indeterminate>Select all</Checkbox>);
    const box = inputOf(screen.getByRole('checkbox'));
    expect(box.indeterminate).toBe(true);
    expect(box.hasAttribute('indeterminate')).toBe(false);
  });

  it('is off by default, follows the prop both ways, and does not change checked', () => {
    const { rerender } = render(<Checkbox>Select all</Checkbox>);
    const box = inputOf(screen.getByRole('checkbox'));
    expect(box.indeterminate).toBe(false);
    rerender(<Checkbox indeterminate>Select all</Checkbox>);
    expect(box.indeterminate).toBe(true);
    expect(box.checked).toBe(false);
    rerender(<Checkbox>Select all</Checkbox>);
    expect(box.indeterminate).toBe(false);
  });

  it('a user click clears it natively when nothing controls it', async () => {
    const user = userEvent.setup();
    render(<Checkbox indeterminate>Select all</Checkbox>);
    const box = inputOf(screen.getByRole('checkbox'));
    await user.click(box);
    expect(box.indeterminate).toBe(false);
    expect(box.checked).toBe(true);
  });

  it('a controlled parent that still says indeterminate gets it back after the click', async () => {
    const user = userEvent.setup();
    function Parent() {
      const [count, setCount] = useState(0);
      return (
        <Checkbox indeterminate checked={false} onChange={() => setCount(count + 1)}>
          Select all ({count})
        </Checkbox>
      );
    }
    render(<Parent />);
    const box = inputOf(screen.getByRole('checkbox'));
    await user.click(box);
    expect(screen.getByRole('checkbox', { name: 'Select all (1)' })).toBe(box);
    expect(box.indeterminate).toBe(true);
  });
});

describe('Checkbox ref', () => {
  it('forwards ref to the native input (object and callback refs), also while indeterminate', () => {
    const objectRef = createRef<HTMLInputElement>();
    const callback = vi.fn();
    render(
      <>
        <Checkbox ref={objectRef} indeterminate>
          One
        </Checkbox>
        <Checkbox ref={callback}>Two</Checkbox>
      </>,
    );
    expect(objectRef.current).toBe(screen.getByRole('checkbox', { name: 'One' }));
    expect(objectRef.current?.indeterminate).toBe(true);
    expect(callback).toHaveBeenCalledWith(screen.getByRole('checkbox', { name: 'Two' }));
  });

  it('lets go of the refs on unmount: an object ref is emptied, a plain callback ref gets null, a cleanup is called once', () => {
    const objectRef = createRef<HTMLInputElement>();
    const plain = vi.fn();
    const release = vi.fn();
    const withCleanup = vi.fn(() => release);
    const view = render(
      <>
        <Checkbox ref={objectRef}>One</Checkbox>
        <Checkbox ref={plain}>Two</Checkbox>
        <Checkbox ref={withCleanup}>Three</Checkbox>
      </>,
    );
    expect(objectRef.current).not.toBeNull();
    view.unmount();
    expect(objectRef.current).toBeNull();
    expect(plain).toHaveBeenLastCalledWith(null);
    expect(release).toHaveBeenCalledTimes(1);
  });
});

describe('Checkbox mixed state when a click causes no render', () => {
  it('controlled, with a handler that does nothing: the mixed state survives the click', async () => {
    const user = userEvent.setup();
    render(
      <Checkbox indeterminate checked={false} onChange={() => undefined}>
        All
      </Checkbox>,
    );
    const box = inputOf(screen.getByRole('checkbox'));
    expect(box.indeterminate).toBe(true);
    await user.click(box);
    expect(box.indeterminate).toBe(true);
    expect(box.checked).toBe(false);
  });

  it('controlled, with a parent that sets the same state again (no re-render): the mixed state survives', async () => {
    const user = userEvent.setup();
    function Parent() {
      const [checked, setChecked] = useState(false);
      return (
        <Checkbox indeterminate checked={checked} onChange={() => setChecked(false)}>
          All
        </Checkbox>
      );
    }
    render(<Parent />);
    const box = inputOf(screen.getByRole('checkbox'));
    await user.click(box);
    await user.click(box);
    expect(box.indeterminate).toBe(true);
  });

  it('controlled: the caller handler runs before the mixed state is written back, and still receives the event', async () => {
    const user = userEvent.setup();
    const seen: boolean[] = [];
    render(
      <Checkbox indeterminate checked={false} onChange={(e) => seen.push(e.currentTarget.indeterminate)}>
        All
      </Checkbox>,
    );
    await user.click(inputOf(screen.getByRole('checkbox')));
    expect(seen).toEqual([false]);
  });

  it('uncontrolled: the click ends the mixed state and it stays ended until the prop changes', async () => {
    const user = userEvent.setup();
    const view = render(<Checkbox indeterminate>All</Checkbox>);
    const box = inputOf(screen.getByRole('checkbox'));
    expect(box.indeterminate).toBe(true);
    await user.click(box);
    expect(box.indeterminate).toBe(false);
    view.rerender(<Checkbox indeterminate>All</Checkbox>);
    expect(box.indeterminate).toBe(false);
    view.rerender(<Checkbox>All</Checkbox>);
    view.rerender(<Checkbox indeterminate>All</Checkbox>);
    expect(box.indeterminate).toBe(true);
  });

  it('is set before paint: a server render prints no warning, and the client has it right after the first render', () => {
    const errors = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    const warnings = vi.spyOn(console, 'warn').mockImplementation(() => undefined);
    try {
      const html = renderToString(<Checkbox indeterminate>All</Checkbox>);
      expect(html).toContain('type="checkbox"');
      expect(errors).not.toHaveBeenCalled();
      expect(warnings).not.toHaveBeenCalled();
    } finally {
      errors.mockRestore();
      warnings.mockRestore();
    }
    render(<Checkbox indeterminate>All</Checkbox>);
    expect(inputOf(screen.getByRole('checkbox')).indeterminate).toBe(true);
  });
});

describe('Checkbox owns role and needs a name from its types', () => {
  it('a role passed through a cast is dropped: the checkbox role stays', () => {
    const stray: Record<string, string> = { role: 'switch' };
    render(<Checkbox {...stray}>Accept</Checkbox>);
    expect(screen.getByRole('checkbox', { name: 'Accept' }).getAttribute('role')).toBeNull();
    expect(screen.queryByRole('switch')).toBeNull();
  });
});

describe('Checkbox write-back edge cases', () => {
  it('a caller onChange that throws does not cost the controlled box its mixed state', async () => {
    const user = userEvent.setup();
    const quiet = (event: ErrorEvent): void => event.preventDefault();
    window.addEventListener('error', quiet);
    try {
      render(
        <Checkbox
          indeterminate
          checked={false}
          onChange={() => {
            throw new Error('handler failed');
          }}
        >
          All
        </Checkbox>,
      );
      const box = inputOf(screen.getByRole('checkbox'));
      await user.click(box);
      expect(box.indeterminate).toBe(true);
    } finally {
      window.removeEventListener('error', quiet);
    }
  });

  it('a controlled box with no indeterminate prop does not overwrite a caller who sets the property in its own handler', async () => {
    const user = userEvent.setup();
    render(
      <Checkbox
        checked={false}
        onChange={(e) => {
          e.currentTarget.indeterminate = true;
        }}
      >
        All
      </Checkbox>,
    );
    const box = inputOf(screen.getByRole('checkbox'));
    await user.click(box);
    expect(box.indeterminate).toBe(true);
  });

  it('a parent that flips the prop from true to false inside the handler ends with a plain box', async () => {
    const user = userEvent.setup();
    function Parent() {
      const [mixed, setMixed] = useState(true);
      return (
        <Checkbox indeterminate={mixed} checked={false} onChange={() => setMixed(false)}>
          All
        </Checkbox>
      );
    }
    render(<Parent />);
    const box = inputOf(screen.getByRole('checkbox'));
    expect(box.indeterminate).toBe(true);
    await user.click(box);
    expect(box.indeterminate).toBe(false);
  });
});

describe('Checkbox with no usable name at run time', () => {
  afterEach(() => {
    vi.unstubAllEnvs();
    vi.restoreAllMocks();
  });
  const spy = () => vi.spyOn(console, 'error').mockImplementation(() => undefined);
  const emptyText: string = '';
  const blank: string = '  ';

  it('reports once with console.error naming the component, and renders what it was given', () => {
    const error = spy();
    const { container, rerender } = render(<Checkbox>{emptyText}</Checkbox>);
    expect(error).toHaveBeenCalledTimes(1);
    const message = String(error.mock.calls[0]?.[0]);
    expect(message).toContain('Checkbox');
    expect(message).toMatch(/no accessible name/);
    expect(message).toMatch(/aria-label/);
    expect(container.querySelector('input')).not.toBeNull();
    rerender(<Checkbox>{emptyText}</Checkbox>);
    expect(error, 'a re-render of the same instance does not report again').toHaveBeenCalledTimes(1);
  });

  it('reports once under StrictMode too: its simulated unmount and remount of the effects does not report a second time', () => {
    const error = spy();
    const { rerender } = render(<StrictMode><Checkbox>{emptyText}</Checkbox></StrictMode>);
    expect(error).toHaveBeenCalledTimes(1);
    expect(String(error.mock.calls[0]?.[0])).toContain('Checkbox');
    rerender(<StrictMode><Checkbox>{emptyText}</Checkbox></StrictMode>);
    expect(error, 'a re-render under StrictMode does not report again').toHaveBeenCalledTimes(1);
  });

  it('an empty or blank aria-label or aria-labelledby is no name', () => {
    const error = spy();
    render(<><Checkbox aria-label={emptyText} /><Checkbox aria-labelledby={blank} /></>);
    expect(error).toHaveBeenCalledTimes(2);
  });

  it('a named control reports nothing', () => {
    const error = spy();
    render(<><Checkbox>Accept</Checkbox><Checkbox aria-label="Row" /><Checkbox aria-labelledby="x" /><Checkbox aria-label={emptyText}>Text</Checkbox></>);
    expect(error).not.toHaveBeenCalled();
  });

  it('is silent in production and never throws', () => {
    vi.stubEnv('NODE_ENV', 'production');
    const error = spy();
    expect(() => render(<Checkbox>{emptyText}</Checkbox>)).not.toThrow();
    expect(error).not.toHaveBeenCalled();
  });
});
