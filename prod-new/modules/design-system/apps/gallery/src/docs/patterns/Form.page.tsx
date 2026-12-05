import { useEffect, useId, useRef, useState } from 'react';
import type { FormEvent } from 'react';
import { Button, Checkbox, Link, Input, RadioGroup, Radio, Select } from '@ds-scope/ui';

interface Values {
  readonly name: string;
  readonly email: string;
  readonly role: string;
  readonly plan: string;
  readonly terms: boolean;
}
type Errors = Partial<Record<keyof Values, string>>;

const EMPTY: Values = { name: '', email: '', role: '', plan: '', terms: false };

function validate(v: Values): Errors {
  const out: Errors = {};
  if (v.name.trim() === '') out.name = 'Enter your full name.';
  if (!v.email.includes('@')) out.email = 'Enter an email address, like name@example.com.';
  if (v.role === '') out.role = 'Choose a role.';
  if (v.plan === '') out.plan = 'Choose a plan.';
  if (!v.terms) out.terms = 'Accept the terms to continue.';
  return out;
}

/** The sample form. <code>attempted</code> starts the page in the state after a first failed submit, so the errors are on show. */
export function SignupForm({ attempted = false }: { readonly attempted?: boolean }) {
  const [values, setValues] = useState<Values>(EMPTY);
  const [shown, setShown] = useState<boolean>(attempted);
  const [sent, setSent] = useState(false);
  const base = useId();
  const summary = useRef<HTMLDivElement>(null);
  const [focusTick, setFocusTick] = useState(0);
  const errors = shown ? validate(values) : {};
  const fieldId: Record<keyof Values, string> = { name: `${base}-name`, email: `${base}-email`, role: `${base}-role`, plan: `${base}-plan-free`, terms: `${base}-terms` };
  const termsErrorId = `${base}-terms-error`;
  const failed = (Object.keys(errors) as (keyof Values)[]).filter((k) => errors[k] !== undefined);
  // On a failed submit the focus moves to the summary, so the person hears one heading and reaches every error from its list.
  useEffect(() => {
    if (focusTick > 0) summary.current?.focus();
  }, [focusTick]);
  const onSubmit = (e: FormEvent<HTMLFormElement>): void => {
    e.preventDefault();
    const next = validate(values);
    setShown(true);
    setSent(Object.keys(next).length === 0);
    if (Object.keys(next).length > 0) setFocusTick((n) => n + 1);
  };
  return (
    <form aria-label="Create account" noValidate onSubmit={onSubmit}>
      {failed.length === 0 ? null : (
        <div ref={summary} className="docs-error-summary" tabIndex={-1} aria-labelledby={`${base}-summary-title`} role="group" data-testid="error-summary">
          <h2 id={`${base}-summary-title`}>{failed.length === 1 ? 'There is 1 problem' : `There are ${failed.length} problems`}</h2>
          <ul>
            {failed.map((k) => (
              <li key={k}>
                <Link href={`#${fieldId[k]}`}>{errors[k] ?? ''}</Link>
              </li>
            ))}
          </ul>
        </div>
      )}
      <Input id={fieldId.name} label="Full name" name="name" required autoComplete="name" value={values.name} error={errors.name} onChange={(e) => setValues({ ...values, name: e.target.value })} />
      <Input id={fieldId.email} label="Email" name="email" type="email" required autoComplete="email" hint="We send the receipt here." value={values.email} error={errors.email} onChange={(e) => setValues({ ...values, email: e.target.value })} />
      <Select id={fieldId.role} label="Role" name="role" required placeholder="Choose a role" value={values.role} error={errors.role} onChange={(e) => setValues({ ...values, role: e.target.value })}>
        <option value="engineer">Engineer</option>
        <option value="designer">Designer</option>
        <option value="manager">Manager</option>
      </Select>
      <RadioGroup legend="Plan" name="plan" required value={values.plan} error={errors.plan} onChange={(e) => setValues({ ...values, plan: e.target.value })}>
        <Radio id={fieldId.plan} value="free">Free</Radio>
        <Radio value="team">Team</Radio>
      </RadioGroup>
      <Checkbox
        id={fieldId.terms}
        name="terms"
        required
        checked={values.terms}
        aria-invalid={errors.terms === undefined ? undefined : true}
        aria-describedby={errors.terms === undefined ? undefined : termsErrorId}
        onChange={(e) => setValues({ ...values, terms: e.target.checked })}
      >
        I accept the terms
      </Checkbox>
      {errors.terms === undefined ? null : (
        <p id={termsErrorId} role="alert">
          {errors.terms}
        </p>
      )}
      <Button type="submit">Create account</Button>
      {sent ? <p role="status">Account created.</p> : null}
    </form>
  );
}

export function FormPage() {
  return (
    <div>
      <p>
        Use this pattern for any screen where a person enters data and submits it once: sign-up, settings, a filter that needs several fields. A
        single field that applies as you type is not a form.
      </p>
      <h2>The accessibility contract</h2>
      <ul>
        <li>Every control has a visible label that is also its accessible name: Input and Select take a required <code>label</code>, RadioGroup a required <code>legend</code>, Checkbox its children.</li>
        <li>An <code>error</code> on Input, Select or RadioGroup marks the control <code>aria-invalid</code>, is tied to it by <code>aria-describedby</code> and sits in a <code>role="alert"</code> element, so it is announced when it appears while focus stays where it was.</li>
        <li>Checkbox has no <code>error</code> prop: the page writes the message, gives it an id and points the checkbox at it with <code>aria-describedby</code>, as this example does.</li>
        <li>A <code>hint</code> is tied to its control the same way, by <code>aria-describedby</code>.</li>
        <li>On a failed submit the page moves focus to an error summary: a heading with the count and a list of links, each to its field, so one heading is announced and every error is one link away. The field errors keep their own <code>role="alert"</code> from the components, so they are announced too; focus moving to the summary is the page's choice, not the components'.</li>
        <li>The submit is a real <code>type="submit"</code> Button, so Enter in a field submits. The form is named by <code>aria-label</code>; <code>noValidate</code> hands the messages to the components, which is why validation here runs in code.</li>
      </ul>
      <h2>Example, after a failed submit</h2>
      <SignupForm attempted />
    </div>
  );
}
