import type { Plugin } from 'vite';

// The rows files of the ui package (`packages/ui/test/rows/*.rows.tsx`) are the catalogue of states the package maintains. They are test
// files, and each one takes ONE value from the package's test helpers: `declareCallbacks` from `test/support/rendered.ts`, an identity
// function whose only job is a compile-time check (the helpers file also pulls in the unit test runner and a DOM testing library, which
// have no place in a browser bundle). This plugin answers that one import, and only from a rows file, with the identity function.
// Every other value a rows file might take from that helper is NOT provided: the bundle then fails to build naming it, so a rows file
// that starts to need more is a loud change here, never a silent one.
const STUB_ID = '\0ds-gallery-rows-support';

export function rowsSupportStub(): Plugin {
  return {
    name: 'ds-gallery-rows-support-stub',
    enforce: 'pre',
    resolveId(source, importer) {
      if (importer !== undefined && /[\\/]test[\\/]rows[\\/][^\\/]+\.rows\.tsx$/.test(importer) && /(^|[\\/])support[\\/]rendered\.ts$/.test(source)) return STUB_ID;
      return null;
    },
    load(id) {
      return id === STUB_ID ? 'export const declareCallbacks = () => (names) => names;' : null;
    },
  };
}
