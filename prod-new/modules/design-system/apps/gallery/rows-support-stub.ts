import type { Plugin } from 'vite';

// The rows files of the ui package (`packages/ui/test/rows/*.rows.tsx`) are the catalogue of states the package maintains. They are test files, and the
// package's test tree (`packages/<name>/test/`) is not browser code: its helpers pull in the unit test runner and a DOM testing library. This plugin keeps
// all of that out of the gallery's bundle, with three rules:
//   1. ONE helper is provided, and only to a rows file: `declareCallbacks` from `test/support/rendered.ts`, an identity function whose only job is a compile-time
//      check. It is inert for rendering, so it is STUBBED (answered here with the identity function).
//   2. Every other import of a file in a package's test tree, from a rows file or from anything the test tree itself imports, FAILS THE BUILD, naming the file and the
//      import. That covers `test/support/form.ts` (`inputOf`, `descriptionOf`: they read a rendered element for an assertion, which a rows file does not need and
//      the gallery does not do: REFUSED), `test/support/a11y.ts` (`roleOf`, `expectAccessibleName`: the testing library and the test runner: REFUSED), the rest of
//      `test/support/rendered.ts` (the render and click probes: REFUSED, a rows file takes only the one stubbed value), `test/roles.ts`, `test/css.ts`, fixtures
//      and sibling rows files. Type-only imports are erased before resolution and never reach this rule.
//   3. Imports from a package's `src/` (the public code) and from node_modules are allowed.
// Rule 2 is the plugin's resolve step. The bundle check does not depend on it: whatever the route, a built bundle that contains a module of the test tree, of the unit
// test runner or of the testing library fails the build (`generateBundle`), so a leak through `src/` or through an alias is caught as well.
const STUB_ID = '\0ds-gallery-rows-support';

/** A module of a package's test tree: `.../packages/<name>/test/...`. */
export const inTestTree = (path: string): boolean => /[\\/]packages[\\/][^\\/]+[\\/]test[\\/]/.test(path.replace(/[?#].*$/, ''));
const isRowsFile = (path: string): boolean => /[\\/]test[\\/]rows[\\/][^\\/]+\.rows\.tsx$/.test(path.replace(/[?#].*$/, ''));
const isRenderedHelper = (path: string): boolean => /[\\/]test[\\/]support[\\/]rendered\.ts$/.test(path.replace(/[?#].*$/, ''));

/** The unit test runner and its helpers, the DOM testing library and the DOM emulations: never in a browser bundle. */
const TEST_TOOLING = /[\\/]node_modules[\\/](?:\.pnpm[\\/][^\\/]+[\\/]node_modules[\\/])?(?:vitest|@vitest|@testing-library|jsdom|happy-dom|chai)[\\/]/;

/** Which of these module ids a browser bundle must not contain: the test tooling, and any file of a package's test tree other than a rows file itself (the catalogue the gallery renders). */
export const forbiddenModules = (ids: readonly string[]): string[] => ids.filter((id) => !id.startsWith('\0') && (TEST_TOOLING.test(id) || (inTestTree(id) && !isRowsFile(id))));

interface ChunkLike {
  readonly type: string;
  readonly fileName?: string;
  readonly moduleIds?: readonly string[];
  readonly modules?: Readonly<Record<string, unknown>>;
}

/** The module ids of every chunk of a built bundle (the bundler's own list, not a scan of minified text). */
export const bundleModuleIds = (bundle: Readonly<Record<string, ChunkLike>>): string[] =>
  Object.values(bundle)
    .filter((c) => c.type === 'chunk')
    .flatMap((c) => [...(c.moduleIds ?? Object.keys(c.modules ?? {}))]);

export function rowsSupportStub(): Plugin[] {
  const stub: Plugin = {
    name: 'ds-gallery-rows-support-stub',
    enforce: 'pre',
    async resolveId(source, importer, options) {
      if (importer === undefined || importer.startsWith('\0') || !inTestTree(importer)) return null;
      const resolved = await this.resolve(source, importer, { ...options, skipSelf: true });
      if (resolved === null || resolved.external === true || !inTestTree(resolved.id)) return null;
      if (isRowsFile(importer) && isRenderedHelper(resolved.id)) return STUB_ID;
      const from = importer.slice(importer.search(/[^\\/]+$/));
      return this.error(
        `gallery: ${from} imports '${source}' (${resolved.id.replace(/[?#].*$/, '')}), a file of the package's test tree, which is not browser code (it pulls in the unit test runner or the testing library). ` +
          `A rows file may take only \`declareCallbacks\` from the test support's rendered.ts (stubbed, see apps/gallery/rows-support-stub.ts); anything it needs to render belongs in the package's src/.`,
      );
    },
    load(id) {
      return id === STUB_ID ? 'export const declareCallbacks = () => (names) => names;' : null;
    },
    generateBundle(_options, bundle) {
      const leaked = forbiddenModules(bundleModuleIds(bundle as unknown as Record<string, ChunkLike>));
      if (leaked.length > 0) this.error(`gallery: the bundle contains ${leaked.length} module(s) that are not browser code: ${leaked.slice(0, 3).join(', ')}`);
    },
  };
  // A second plugin, after the bundler's own transforms (a rows file is JavaScript by then, which `this.parse` reads): the one stubbed helper may be imported ONLY as
  // `import { declareCallbacks } from ...`. Every import or export declaration with a source, and every `import()` expression with a literal source, is resolved by the
  // bundler (`this.resolve`, so `.ts`, `.js` and extensionless spellings are all the same file) and its RESOLVED id is compared with the stub's: the spelling is never read.
  // A namespace import or a default import of the stub would take other members that are merely `undefined` at run time (the bundler warns, it does not fail), an
  // export-from would re-export them, and `import()` would hand over the whole namespace: all refused. An `import()` whose source is not a literal cannot be resolved here
  // and is not judged (the resolve step and the bundle check still apply to whatever it loads).
  const shape: Plugin = {
    name: 'ds-gallery-rows-support-shape',
    enforce: 'post',
    async transform(code, id) {
      if (!isRowsFile(id)) return null;
      const ast = this.parse(code) as unknown as AstNode;
      const found: { node: AstNode; source: string }[] = [];
      const walk = (n: unknown): void => {
        if (Array.isArray(n)) return n.forEach(walk);
        if (typeof n !== 'object' || n === null) return;
        const node = n as AstNode;
        const value = node.source?.value;
        if ((node.type === 'ImportDeclaration' || node.type === 'ExportNamedDeclaration' || node.type === 'ExportAllDeclaration' || node.type === 'ImportExpression') && typeof value === 'string') found.push({ node, source: value });
        for (const v of Object.values(node)) walk(v);
      };
      walk(ast);
      for (const { node, source } of found) {
        const resolved = await this.resolve(source, id, { skipSelf: true });
        if (resolved?.id !== STUB_ID) continue;
        const only = node.type === 'ImportDeclaration' && (node.specifiers ?? []).every((sp) => sp.type === 'ImportSpecifier' && sp.imported?.name === 'declareCallbacks');
        if (only) continue;
        const taken =
          node.type === 'ImportExpression'
            ? 'the whole module with import()'
            : node.type !== 'ImportDeclaration'
              ? 'an export-from'
              : (node.specifiers ?? []).map((sp) => (sp.type === 'ImportSpecifier' ? (sp.imported?.name ?? '?') : sp.type === 'ImportNamespaceSpecifier' ? 'a namespace import (*)' : 'a default import')).join(', ');
        this.error(`gallery: ${id.slice(id.search(/[^\\/]+$/))} takes ${taken} from '${source}', and the rows support provides only the named value \`declareCallbacks\``);
      }
      return null;
    },
  };
  return [stub, shape];
}

interface AstNode {
  readonly type: string;
  readonly body?: readonly AstNode[];
  readonly source?: { readonly value?: unknown };
  readonly specifiers?: readonly { readonly type: string; readonly imported?: { readonly name?: string } }[];
}
