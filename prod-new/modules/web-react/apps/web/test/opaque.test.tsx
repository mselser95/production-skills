// provenance: candidate; ttl: 2027-06-30; subject: a screen cannot read a remote value, status or error outside DataView, nor the error object inside its error render prop: each bypass does not compile
import { describe, expect, it } from 'vitest';
import type { ErrorInfo } from '../src/DataView.tsx';
import { makeRemote } from '../src/remote.ts';
import type { Remote } from '../src/remote.ts';

// These functions are never called: `tsc -p tsconfig.json` is the test. A line that DID compile would make its
// directive unused, which is itself an error. The public surface of a Remote is exactly `isLoading` and `reload`.
const r: Remote<string[]> = makeRemote({ status: 'ready', value: ['a'] }, () => undefined);
const info: ErrorInfo = { view: 'offline', retry: undefined };

function readsValue() {
  // @ts-expect-error `value` is not public: only DataView opens a Remote
  return r.value;
}
function readsStatus() {
  // @ts-expect-error `status` is not public
  return r.status;
}
function readsError() {
  // @ts-expect-error `error` is not public
  return r.error;
}
function mapsOutsideDataView() {
  // @ts-expect-error a list cannot be mapped outside DataView: the handle is not an array and has no `value`
  return r.value.map((x: string) => x);
}
function readsTheErrorObject() {
  // @ts-expect-error a screen may not touch the error object: ErrorInfo carries the view name and the retry only
  return info.error;
}
function stringifiesTheErrorObject() {
  // @ts-expect-error the same, written as the reviewer's JSON.stringify(info.error)
  return JSON.stringify(info.error);
}
function publicSurface() {
  return [r.isLoading, r.reload, info.view, info.retry];
}

describe('the opaque handle', () => {
  it('seven functions: six bypasses that must not compile and the public surface that does (checked by the typecheck, not at run time)', () => {
    const fns = [readsValue, readsStatus, readsError, mapsOutsideDataView, readsTheErrorObject, stringifiesTheErrorObject, publicSurface];
    expect(fns.map((f) => typeof f)).toEqual(Array(7).fill('function'));
  });

  it('the public surface is exactly isLoading and reload (a string-keyed read finds nothing else)', () => {
    expect(Object.keys(r).sort()).toEqual(['isLoading', 'reload']);
  });
});
