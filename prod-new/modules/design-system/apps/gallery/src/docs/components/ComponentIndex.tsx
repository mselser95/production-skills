import { Link } from '@ds-scope/ui';
import { pageUrl } from '../../routes.ts';
import type { DocsPage } from '../pages.ts';

// The address comes from routes.ts, not from pages.ts: the registry imports this folder, so importing it back is a cycle.
/** The list of the component pages: one link each, to the page's own address, and nothing else. */
export function ComponentIndex({ pages }: { readonly pages: readonly DocsPage[] }) {
  return (
    <ul aria-label="Components">
      {pages.map((p) => (
        <li key={p.slug}>
          <Link href={pageUrl(p.section, p.slug)} variant="standalone">
            {p.title}
          </Link>
        </li>
      ))}
    </ul>
  );
}
