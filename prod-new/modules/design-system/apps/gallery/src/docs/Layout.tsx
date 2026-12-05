import type { ReactNode } from 'react';
import { Link } from '@ds-scope/ui';
import { pagePath, SECTIONS } from './pages.ts';
import type { DocsPage } from './pages.ts';

/** The docs frame: a skip link, a banner, one navigation landmark listing the three sections, and the page in `main`. `current` is the page shown. */
export function Layout({ pages, current, title, children }: { readonly pages: readonly DocsPage[]; readonly current: DocsPage | undefined; readonly title: string; readonly children: ReactNode }) {
  return (
    <div className="docs-shell">
      <div className="docs-skip">
        <Link href="#docs-main" variant="standalone">
          Skip to content
        </Link>
      </div>
      <header className="docs-banner">
        <p className="docs-brand">Design system docs</p>
      </header>
      <nav aria-label="Documentation" className="docs-nav">
        {SECTIONS.map((s) => (
          <div key={s.id}>
            <p className="docs-nav-title">{s.title}</p>
            <ul aria-label={s.title}>
              {pages
                .filter((p) => p.section === s.id)
                .map((p) => {
                  const here = p === current;
                  return (
                    <li key={p.slug}>
                      <Link href={pagePath(p)} variant="standalone" aria-current={here ? 'page' : undefined}>
                        {p.title}
                      </Link>
                    </li>
                  );
                })}
            </ul>
          </div>
        ))}
        <p>
          <Link href="/" variant="standalone">
            Component rows
          </Link>
        </p>
      </nav>
      <main id="docs-main" tabIndex={-1} className="docs-main">
        <h1>{title}</h1>
        {children}
      </main>
    </div>
  );
}

/** The page branch of the entry point: the layout around a registered page, or the same layout around a not-found state (never a blank page, never a throw). */
export function DocsRoute({ pages, section, slug }: { readonly pages: readonly DocsPage[]; readonly section: string; readonly slug: string }) {
  const page = pages.find((p) => p.section === section && p.slug === slug);
  if (page === undefined) {
    const first = pages[0];
    return (
      <Layout pages={pages} current={undefined} title="Not a page">
        <p role="alert">{`No page ${section}/${slug}.`}</p>
        <p>
          <Link href={first === undefined ? '/' : pagePath(first)}>Back to the documentation</Link>
        </p>
      </Layout>
    );
  }
  return (
    <Layout pages={pages} current={page} title={page.title}>
      {page.render()}
    </Layout>
  );
}
