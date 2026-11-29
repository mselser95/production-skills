// Test-only component: the form idiom the README documents (several checkboxes that answer one question, in a fieldset with a
// legend and a group error). NOT exported from src/: test/form-idioms.test.tsx renders it through the checks a real component's rows
// go through, so the idiom is the documented one and not a paragraph.
import { useId } from 'react';
import { Checkbox } from '../../src/index.ts';

export interface CheckboxGroupProps {
  legend: string;
  options: readonly string[];
  /** A group error: a role="alert" element that the fieldset points at, so the whole group is described by it. */
  error?: string;
}

export function CheckboxGroup({ legend, options, error }: CheckboxGroupProps) {
  const errorId = useId();
  return (
    <fieldset aria-describedby={error === undefined ? undefined : errorId}>
      <legend>{legend}</legend>
      {options.map((option) => (
        <Checkbox key={option} name="topics" value={option}>
          {option}
        </Checkbox>
      ))}
      {error === undefined ? null : (
        <p id={errorId} role="alert">
          {error}
        </p>
      )}
    </fieldset>
  );
}
