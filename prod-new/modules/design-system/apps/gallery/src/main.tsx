import '@ds-scope/theme/css';
import './gallery.css';
import { createRoot } from 'react-dom/client';
import { discover } from './discover.ts';
import { parseRoute, rowUrl } from './routes.ts';
import { DocsRoute } from './docs/Layout.tsx';
import { findPage, PAGES } from './docs/pages.ts';

// The entry point. `/` lists every (component, row) as a link; `/?c=..&row=..&dir=..` renders ONE row alone on the page, under the
// requested text direction, so the browser tier can measure it. Tests do not import this file (it touches the document).
const host = document.getElementById('root');
if (host === null) throw new Error('index.html has no #root element');

const rows = discover();
const route = parseRoute(location.search);
document.documentElement.lang = 'en';

function Index() {
  const components = [...new Set(rows.map((r) => r.component))];
  return (
    <main className="gallery-index">
      <h1>Component gallery</h1>
      {components.map((c) => (
        <section key={c}>
          <h2>{c}</h2>
          <ul>
            {rows
              .filter((r) => r.component === c)
              .map((r) => (
                <li key={r.id}>
                  <a href={rowUrl(r.component, r.id)}>{r.state}</a>
                </li>
              ))}
          </ul>
        </section>
      ))}
    </main>
  );
}

function Problem({ text }: { readonly text: string }) {
  return (
    <main>
      <h1>Not a row</h1>
      <p role="alert">{text}</p>
    </main>
  );
}

if (route.kind === 'row') {
  document.documentElement.dir = route.dir;
  const row = rows.find((r) => r.component === route.component && r.id === route.id);
  document.title = `${route.component}: ${row?.state ?? route.id}`;
  createRoot(host).render(row === undefined ? <Problem text={`No row ${route.component}/${route.id}.`} /> : <main data-gallery-row="">{row.render()}</main>);
} else if (route.kind === 'page') {
  const page = findPage(route.section, route.slug);
  document.title = page === undefined ? 'Not a page' : `${page.title} - ${route.section}`;
  createRoot(host).render(<DocsRoute pages={PAGES} section={route.section} slug={route.slug} />);
} else {
  createRoot(host).render(route.kind === 'index' ? <Index /> : <Problem text={route.why} />);
}
