// provenance: candidate; ttl: 2027-06-30; subject: the type of Num ties currency to the currency format and unit to the unit format, and refuses an inline style; compile-time facts checked by tsc in this repo's typecheck and by running the renders
// These live outside src/ on purpose: the source guard refuses `@ts-expect-error` under src/, and a type-level refusal needs one.
import { render } from '@testing-library/react';
import { describe, expect, it, vi } from 'vitest';
import { Num } from '../src/components/Num/Num.tsx';

describe('what the Num type refuses', () => {
  it('currency needs the currency format, unit the unit format, and an inline style is not a prop', () => {
    const types = () => (
      <>
        {/* @ts-expect-error currency is required with format="currency" */}
        <Num value={1} format="currency" />
        {/* @ts-expect-error unit is required with format="unit" */}
        <Num value={1} format="unit" />
        {/* @ts-expect-error currency is not allowed with format="percent" */}
        <Num value={1} format="percent" currency="USD" />
        {/* @ts-expect-error currency is not allowed with format="decimal" */}
        <Num value={1} format="decimal" currency="USD" />
        {/* @ts-expect-error currency without a format is not allowed */}
        <Num value={1} currency="USD" />
        {/* @ts-expect-error an inline style is not a Num prop */}
        <Num value={1} style={{ color: 'red' }} />
        {/* @ts-expect-error unit is not allowed together with currency */}
        <Num value={1} format="currency" currency="EUR" unit="meter" />
        {/* @ts-expect-error currency is not allowed with format="unit" */}
        <Num value={1} format="unit" unit="meter" currency="EUR" />
        {/* @ts-expect-error unit is not allowed with format="decimal" */}
        <Num value={1} format="decimal" unit="meter" />
        {/* @ts-expect-error unit is not allowed with format="percent" */}
        <Num value={1} format="percent" unit="meter" />
        <Num value={1} format="currency" currency="USD" />
      </>
    );
    expect(typeof types).toBe('function');
    render(<Num value={1} format="unit" unit="meter" />);
  });

  it('a currency missing at run time (a plain-JS caller) falls back and reports', () => {
    const spy = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    // @ts-expect-error the types refuse this; a caller without them can still send it
    const { container } = render(<Num value={5} format="currency" />);
    expect(container.querySelector('data')?.textContent).toBe('–');
    expect(spy).toHaveBeenCalledTimes(1);
    spy.mockRestore();
  });
});
