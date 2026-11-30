// provenance: candidate; ttl: 2027-06-30; subject: Switch is a native checkbox with role switch inside its label, whose state is the input's checked, toggled by click on the label and by Space, with forwarded refs and controlled and uncontrolled use; pinning: true
import { render, screen } from '@testing-library/react';
import { userEvent } from '@testing-library/user-event';
import { StrictMode, createRef, useState } from 'react';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { expectAccessibleName } from '../../../test/support/a11y.ts';
import { inputOf } from '../../../test/support/form.ts';
import { Switch } from './Switch.tsx';

describe('Switch element', () => {
  it('is a native checkbox input exposing the switch role, named by its label', () => {
    render(<Switch>Notifications</Switch>);
    const control = inputOf(screen.getByRole('switch', { name: 'Notifications' }));
    expect(control.getAttribute('type')).toBe('checkbox');
    expect(control.getAttribute('role')).toBe('switch');
    expectAccessibleName(control, 'Notifications');
    expect(screen.queryByRole('checkbox')).toBeNull();
  });

  it('keeps its state in the native checked and puts no aria-checked on the native checkbox', async () => {
    const user = userEvent.setup();
    render(<Switch>Notifications</Switch>);
    const control = inputOf(screen.getByRole('switch'));
    expect(control.hasAttribute('aria-checked')).toBe(false);
    expect(screen.getByRole('switch', { checked: false })).toBe(control);
    await user.click(control);
    expect(control.hasAttribute('aria-checked')).toBe(false);
    expect(screen.getByRole('switch', { checked: true })).toBe(control);
  });

  it('owns its role and type: a caller cannot turn it into a plain checkbox', () => {
    const fromJavaScript = { role: 'checkbox', type: 'text' };
    render(<Switch {...fromJavaScript}>Notifications</Switch>);
    const control = screen.getByRole('switch');
    expect(control.getAttribute('role')).toBe('switch');
    expect(control.getAttribute('type')).toBe('checkbox');
  });

  it('is named by aria-label when it has no visible label', () => {
    render(<Switch aria-label="Dark mode" />);
    expectAccessibleName(screen.getByRole('switch'), 'Dark mode');
    expect(document.querySelector('.ds-switch__label')).toBeNull();
  });

  it('hides the drawn track and thumb from assistive technology and writes no inline style', () => {
    render(<Switch>Notifications</Switch>);
    expect(document.querySelector('.ds-switch__track')?.getAttribute('aria-hidden')).toBe('true');
    expect(document.querySelectorAll('[style]')).toHaveLength(0);
  });

  it('is ds-switch on the label and ds-switch__control on the input, with a caller class last, on the input', () => {
    const { container } = render(<Switch className="extra">Notifications</Switch>);
    expect(container.firstElementChild?.tagName).toBe('LABEL');
    expect(container.firstElementChild?.className).toBe('ds-switch');
    expect(screen.getByRole('switch').className).toBe('ds-switch__control extra');
  });

  it('passes native attributes through', () => {
    render(
      <Switch name="alerts" value="on" form="f1" data-probe="yes">
        Alerts
      </Switch>,
    );
    const control = screen.getByRole('switch');
    expect(control.getAttribute('name')).toBe('alerts');
    expect(control.getAttribute('value')).toBe('on');
    expect(control.getAttribute('form')).toBe('f1');
    expect(control.getAttribute('data-probe')).toBe('yes');
  });
});

describe('Switch activation', () => {
  it('toggles by click on the label text and by Space; Enter does not toggle (the pattern makes it optional, a form keeps it for submit)', async () => {
    const user = userEvent.setup();
    const onChange = vi.fn();
    render(<Switch onChange={onChange}>Notifications</Switch>);
    const control = inputOf(screen.getByRole('switch'));
    await user.tab();
    expect(document.activeElement).toBe(control);
    await user.keyboard(' ');
    expect(control.checked).toBe(true);
    await user.keyboard('{Enter}');
    expect(control.checked).toBe(true);
    await user.click(screen.getByText('Notifications'));
    expect(control.checked).toBe(false);
    expect(onChange).toHaveBeenCalledTimes(2);
  });

  it('Enter in a form with a submit button still submits it, and does not flip the switch', async () => {
    const user = userEvent.setup();
    const onSubmit = vi.fn((event: { preventDefault: () => void }) => {
      event.preventDefault();
    });
    render(
      <form onSubmit={onSubmit}>
        <Switch>Notifications</Switch>
        <button type="submit">Save</button>
      </form>,
    );
    await user.tab();
    await user.keyboard('{Enter}');
    expect(onSubmit).toHaveBeenCalledTimes(1);
    expect(screen.getByRole('switch', { checked: false })).not.toBeNull();
  });

  it('a disabled switch is natively disabled, not focusable, and ignores the label click', async () => {
    const user = userEvent.setup();
    const onChange = vi.fn();
    render(
      <Switch disabled onChange={onChange}>
        Notifications
      </Switch>,
    );
    const control = inputOf(screen.getByRole('switch'));
    await user.click(screen.getByText('Notifications'));
    await user.tab();
    await user.keyboard(' ');
    expect(control.disabled).toBe(true);
    expect(control.checked).toBe(false);
    expect(document.activeElement).not.toBe(control);
    expect(onChange).not.toHaveBeenCalled();
    expect(document.querySelector('.ds-switch--disabled')).not.toBeNull();
  });
});

describe('Switch controlled and uncontrolled', () => {
  it('uncontrolled: starts from defaultChecked and follows the user', async () => {
    const user = userEvent.setup();
    render(<Switch defaultChecked>Notifications</Switch>);
    const control = inputOf(screen.getByRole('switch'));
    expect(screen.getByRole('switch', { checked: true })).toBe(control);
    await user.click(control);
    expect(screen.getByRole('switch', { checked: false })).toBe(control);
  });

  it('controlled: follows the checked prop, and only a parent update changes it', async () => {
    const user = userEvent.setup();
    function Parent() {
      const [on, setOn] = useState(false);
      return (
        <Switch checked={on} onChange={(event) => setOn(event.target.checked)}>
          Notifications
        </Switch>
      );
    }
    render(<Parent />);
    const control = screen.getByRole('switch');
    expect(screen.getByRole('switch', { checked: false })).toBe(control);
    await user.keyboard('{Tab} ');
    expect(screen.getByRole('switch', { checked: true })).toBe(control);
  });

  it('controlled with a parent that never updates: the switch does not move', async () => {
    const user = userEvent.setup();
    render(
      <Switch checked onChange={() => undefined}>
        Notifications
      </Switch>,
    );
    await user.click(screen.getByRole('switch'));
    expect(screen.getByRole('switch', { checked: true })).not.toBeNull();
  });
});

describe('Switch ref', () => {
  it('forwards ref to the native input (object and callback refs)', () => {
    const objectRef = createRef<HTMLInputElement>();
    const callback = vi.fn();
    render(
      <>
        <Switch ref={objectRef}>One</Switch>
        <Switch ref={callback}>Two</Switch>
      </>,
    );
    expect(objectRef.current).toBe(screen.getByRole('switch', { name: 'One' }));
    expect(callback).toHaveBeenCalledWith(screen.getByRole('switch', { name: 'Two' }));
  });
});

describe('Switch owns role and aria-checked and needs a name from its types', () => {
  it('a caller aria-checked and role passed through a cast are not forwarded', () => {
    const stray: Record<string, string> = { 'aria-checked': 'true', role: 'checkbox' };
    render(<Switch {...stray}>Alerts</Switch>);
    const control = screen.getByRole('switch', { name: 'Alerts' });
    expect(control.getAttribute('aria-checked')).toBeNull();
    expect(control.getAttribute('role')).toBe('switch');
    expect(inputOf(control).checked).toBe(false);
  });
});

describe('Switch with no usable name at run time', () => {
  afterEach(() => {
    vi.unstubAllEnvs();
    vi.restoreAllMocks();
  });
  const spy = () => vi.spyOn(console, 'error').mockImplementation(() => undefined);
  const emptyText: string = '';
  const blank: string = '  ';

  it('reports once with console.error naming the component, and renders what it was given', () => {
    const error = spy();
    const { container, rerender } = render(<Switch>{emptyText}</Switch>);
    expect(error).toHaveBeenCalledTimes(1);
    const message = String(error.mock.calls[0]?.[0]);
    expect(message).toContain('Switch');
    expect(message).toMatch(/no accessible name/);
    expect(message).toMatch(/aria-label/);
    expect(container.querySelector('input')).not.toBeNull();
    rerender(<Switch>{emptyText}</Switch>);
    expect(error, 'a re-render of the same instance does not report again').toHaveBeenCalledTimes(1);
  });

  it('reports once under StrictMode too: its simulated unmount and remount of the effects does not report a second time', () => {
    const error = spy();
    const { rerender } = render(<StrictMode><Switch>{emptyText}</Switch></StrictMode>);
    expect(error).toHaveBeenCalledTimes(1);
    expect(String(error.mock.calls[0]?.[0])).toContain('Switch');
    rerender(<StrictMode><Switch>{emptyText}</Switch></StrictMode>);
    expect(error, 'a re-render under StrictMode does not report again').toHaveBeenCalledTimes(1);
  });

  it('an empty or blank aria-label or aria-labelledby is no name', () => {
    const error = spy();
    render(<><Switch aria-label={emptyText} /><Switch aria-labelledby={blank} /></>);
    expect(error).toHaveBeenCalledTimes(2);
  });

  it('a named control reports nothing', () => {
    const error = spy();
    render(<><Switch>Alerts</Switch><Switch aria-label="Row" /><Switch aria-labelledby="x" /><Switch aria-label={emptyText}>Text</Switch></>);
    expect(error).not.toHaveBeenCalled();
  });

  it('is silent in production and never throws', () => {
    vi.stubEnv('NODE_ENV', 'production');
    const error = spy();
    expect(() => render(<Switch>{emptyText}</Switch>)).not.toThrow();
    expect(error).not.toHaveBeenCalled();
  });
});
