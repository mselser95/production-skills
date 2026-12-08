// provenance: candidate; ttl: 2027-06-30; subject: the SafeTarget brand makes the type system refuse what the syntactic rules refuse: a plain string, a concatenation, a template literal, safeTarget(x) ?? y and an unchecked value do not reach a navigation wrapper (each line below is a compile error, proven by an @ts-expect-error that typecheck would report as unused if it compiled)
import { describe, expect, it } from 'vitest';
import { navigate, openWindow, pushHistory, replaceHistory, replaceWith } from '../src/navigation.ts';
import { appTarget, linkTarget, safeTarget } from '../src/safeTarget.ts';
import type { SafeTarget } from '../src/safeTarget.ts';

declare const input: string;
declare const response: Response;
/** `any`, spelled without the word: what JSON.parse and Response.json() return. */
type Anything = ReturnType<typeof JSON.parse>;
declare const anything: Anything;
declare const manyAnything: Anything[];
declare const oneAny: [Anything];
declare const other: string;

/** Never called: it exists to be COMPILED. Every `@ts-expect-error` below must sit on a real type error, or typecheck fails ("unused directive"). */
export function typeProofs(): void {
  const nav = { assign: (_: string) => undefined, replace: (_: string) => undefined };
  // @ts-expect-error a plain string is not a SafeTarget
  navigate(input, nav);
  // @ts-expect-error a literal string is not a SafeTarget either: build it with appTarget
  navigate('/accounts', nav);
  // @ts-expect-error a concatenation (`/` + `/evil.test` is protocol-relative) is a string
  navigate(appTarget('/') + other, nav);
  // @ts-expect-error a template literal is a string
  navigate(`${appTarget('/')}${other}`, nav);
  // @ts-expect-error `?? x` leaves the unchecked input as the result type
  openWindow(safeTarget(input) ?? input);
  // @ts-expect-error `|| x` too
  replaceWith(safeTarget(input) || input, nav);
  // @ts-expect-error `null` is the refusal: it must be handled, not passed on
  pushHistory(safeTarget(input));
  // @ts-expect-error widening the checked result to `string` loses the brand (the OPPOSITE cast, `x as SafeTarget`, compiles: ESLint and the guard refuse it, the type system cannot)
  replaceHistory(safeTarget(input) as string);
  // @ts-expect-error a number is not a target
  openWindow(1);
  // @ts-expect-error `any` (JSON.parse, a loose library) is assignable to everything, so the wrappers collapse its parameter to never
  navigate(JSON.parse(input), nav);
  // @ts-expect-error an `any` variable
  openWindow(anything);
  // @ts-expect-error an explicit type argument of `any` still collapses the parameter
  navigate<Anything>(anything, nav);
  // @ts-expect-error ... and so does an `any` argument under that type argument
  pushHistory<Anything>(anything);
  // @ts-expect-error a spread of a one-element tuple of `any` (so the only error left is the `any` one, not the spread)
  replaceWith(...oneAny, nav);
  // @ts-expect-error a wrapper handed to a callback receives `any` values
  manyAnything.forEach(openWindow);
  // the accepted forms compile:
  navigate(appTarget('/accounts/{id}', { id: input }), nav);
  navigate(linkTarget(input), nav);
  openWindow(safeTarget(input) ?? appTarget('/'));
  const ok: SafeTarget = linkTarget(input);
  pushHistory(ok);
}

/** The async form (`await response.json()`): compiled, never called. */
export async function asyncProof(): Promise<void> {
  // @ts-expect-error the awaited body of a response is `any`
  openWindow(await response.json());
}

describe('the brand', () => {
  it('is compiled by `pnpm run typecheck`: typeProofs holds the @ts-expect-error lines (it is never called)', () => {
    expect(typeof typeProofs).toBe('function');
  });
  it('appTarget and linkTarget return a checked target, and `/` when a value is refused', () => {
    expect(appTarget('/accounts/{id}', { id: 'a b' })).toBe('/accounts/a%20b');
    expect(linkTarget('javascript:alert(1)')).toBe('/');
    expect(linkTarget('//evil.test')).toBe('/');
    expect(linkTarget('/ok?x=1')).toBe('/ok?x=1');
  });
});
