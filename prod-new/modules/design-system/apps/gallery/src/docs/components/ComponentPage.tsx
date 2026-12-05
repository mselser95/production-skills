import { Fragment } from 'react';
import type { ReactElement, ReactNode } from 'react';
import type { GalleryRow } from '../../discover.ts';
import type { DocsPage } from '../pages.ts';

// One docs page per ui component, GENERATED from two sources that already exist and are never copied by hand:
//   - the rows of the component (`packages/ui/test/rows/<Name>.rows.tsx`, as discovered for the gallery) are its live examples;
//   - the `## <Name>` section of the ui README gives its description (the first paragraph) and its props table (the first table).
// A component whose section is missing, has no description or has no props table is an ERROR here, not an empty page.

export interface ReadmeSection {
  readonly description: string;
  readonly header: readonly string[];
  readonly rows: readonly (readonly string[])[];
}

const FENCE_OPEN = /^ {0,3}(`{3,}|~{3,})(.*)$/;

/** The README lines with every line of a fenced code block (fences included) blanked: a fence opens with 3+ backticks or tildes and closes only with the SAME character, at least as many, and nothing else on the line. */
function outsideFences(lines: readonly string[]): string[] {
  let open: string | undefined;
  return lines.map((line) => {
    if (open === undefined) {
      const m = FENCE_OPEN.exec(line);
      const marker = m?.[1];
      if (marker === undefined || (marker.startsWith('`') && (m?.[2] ?? '').includes('`'))) return line;
      open = marker;
      return '';
    }
    const close = /^ {0,3}(`{3,}|~{3,})\s*$/.exec(line)?.[1];
    if (close !== undefined && close.startsWith(open[0] ?? '') && close.length >= open.length) open = undefined;
    return '';
  });
}

/** The lines of the `## <name>` section (fenced lines blanked): from the heading to the next `## ` heading. `undefined` when there is no such heading; an error when there are two. */
function sectionLines(readme: string, name: string): string[] | undefined {
  const lines = outsideFences(readme.split('\n'));
  const heads = lines.flatMap((l, i) => (l.trimEnd() === `## ${name}` ? [i] : []));
  if (heads.length > 1) throw new Error(`component ${name}: the ui README has ${heads.length} \`## ${name}\` headings`);
  const start = heads[0];
  if (start === undefined) return undefined;
  const end = lines.findIndex((l, i) => i > start && l.startsWith('## '));
  return lines.slice(start + 1, end < 0 ? undefined : end);
}

const SEPARATOR = /^\|(\s*:?-+:?\s*\|)+\s*$/;

const splitRow = (line: string): string[] =>
  line
    .trim()
    .replace(/^\|/, '')
    .replace(/\|$/, '')
    .split(/(?<!\\)\|/)
    .map((c) => c.trim().replaceAll('\\|', '|'));

/** Parses the section of `name` out of the README text. Throws, naming the component and what is missing. */
export function parseReadmeSection(readme: string, name: string): ReadmeSection {
  const lines = sectionLines(readme, name);
  if (lines === undefined) throw new Error(`component ${name}: the ui README has no \`## ${name}\` section`);
  const para: string[] = [];
  let i = 0;
  while (i < lines.length && (lines[i] ?? '').trim() === '') i++;
  while (i < lines.length && (lines[i] ?? '').trim() !== '') para.push((lines[i++] ?? '').trim());
  if (para.length === 0 || para[0]?.startsWith('|')) throw new Error(`component ${name}: its README section has no first paragraph`);
  const tableAt = lines.findIndex((l) => l.startsWith('|'));
  if (tableAt < 0) throw new Error(`component ${name}: its README section has no props table`);
  const table: string[] = [];
  for (let j = tableAt; j < lines.length && (lines[j] ?? '').startsWith('|'); j++) table.push(lines[j] ?? '');
  const [header, separator, ...body] = table;
  if (separator === undefined || !SEPARATOR.test(separator.trim())) throw new Error(`component ${name}: its README props table has no separator row after the header`);
  if (header === undefined || body.length === 0) throw new Error(`component ${name}: its README props table has no rows`);
  return { description: para.join(' '), header: splitRow(header), rows: body.map(splitRow) };
}

/** Inline code (`like this`) becomes `<code>`; the rest is text. */
export function inline(text: string): ReactNode {
  return text.split('`').map((part, i) => (i % 2 === 1 ? <code key={i}>{part}</code> : <Fragment key={i}>{part}</Fragment>));
}

export function ComponentPage({ name, section, rows }: { readonly name: string; readonly section: ReadmeSection; readonly rows: readonly GalleryRow[] }) {
  return (
    <div className="docs-component">
      <p className="docs-lead">{inline(section.description)}</p>
      <h2>Examples</h2>
      {rows.map((r) => (
        <figure key={r.id} aria-label={`${r.component}: ${r.state}`}>
          <div className="docs-example">{r.render()}</div>
          <figcaption>{r.state}</figcaption>
        </figure>
      ))}
      <h2>Props</h2>
      <table>
        <thead>
          <tr>
            {section.header.map((h, i) => (
              <th key={i} scope="col">
                {h}
              </th>
            ))}
          </tr>
        </thead>
        <tbody>
          {section.rows.map((cells, i) => (
            <tr key={i}>
              {cells.map((c, j) => (
                <td key={j}>{inline(c)}</td>
              ))}
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

/** The name a rows file stands for: `Button.rows.tsx` is `Button`. A file may hold the rows of a part too (`RadioGroup.rows.tsx` holds `Radio`), which stay on the page of the file. */
export const componentOfFile = (file: string): string => file.replace(/\.rows\.tsx$/, '');

/** The component names of a row list: one per rows file, in order. */
export const componentsOf = (rows: readonly GalleryRow[]): string[] => [...new Set(rows.map((r) => componentOfFile(r.file)))];

/** The page of ONE component (`name` is a rows file's component), its section read from `readme`. Throws when the component has no rows or no section. */
export function buildComponentPage(rows: readonly GalleryRow[], readme: string, name: string): DocsPage {
  const own = rows.filter((r) => componentOfFile(r.file) === name);
  if (own.length === 0) throw new Error(`component ${name}: no rows file of that name`);
  const section = parseReadmeSection(readme, name);
  return { section: 'components', slug: name, title: name, render: (): ReactElement => <ComponentPage name={name} section={section} rows={own} /> };
}

/** One page per component of `rows`, its section read from `readme`. */
export const buildComponentPages = (rows: readonly GalleryRow[], readme: string): DocsPage[] => componentsOf(rows).map((name) => buildComponentPage(rows, readme, name));
