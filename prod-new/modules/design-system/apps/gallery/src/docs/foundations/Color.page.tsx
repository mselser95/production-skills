import { built, cssValue, cssVarName, MODES } from '@ds-scope/tokens';
import type { ResolvedToken } from '@ds-scope/tokens';

/** One colour token: a swatch painted with the token's own value, its name, its CSS variable and the value as text. */
function Row({ token }: { readonly token: ResolvedToken }) {
  const value = cssValue(token);
  return (
    <tr>
      <th scope="row">{token.path}</th>
      <td>
        {/* A live swatch: client-only (the CSSOM applies it). If the docs are ever rendered on a server, switch these to CSS variables. */}
        <span role="img" aria-label={`${token.path} swatch`} data-swatch={token.path} style={{ display: 'inline-block', inlineSize: '3rem', blockSize: '1.5rem', background: value }} />
      </td>
      <td>
        <code>{cssVarName(token.path)}</code>
      </td>
      <td>
        <code>{value}</code>
      </td>
    </tr>
  );
}

const colours = (table: Readonly<Record<string, ResolvedToken>>): readonly ResolvedToken[] => Object.values(table).filter((t) => t.type === 'color');

/** Every colour token, generated from the tokens package: the primitive palette, then the semantic colours of each theme. */
export function ColorPage() {
  const groups = [{ id: 'palette', title: 'Palette', rows: colours(built.shared) }, ...MODES.map((m) => ({ id: m, title: `Semantic colours, ${m} theme`, rows: colours(built.themes[m]) }))];
  return (
    <div>
      <p>Every colour token, read from the tokens package. The swatch is painted with the token&apos;s own value.</p>
      {groups.map((g) => (
        <section key={g.id} aria-labelledby={`color-${g.id}`}>
          <h2 id={`color-${g.id}`}>{g.title}</h2>
          <table>
            <thead>
              <tr>
                <th scope="col">Token</th>
                <th scope="col">Swatch</th>
                <th scope="col">Variable</th>
                <th scope="col">Value</th>
              </tr>
            </thead>
            <tbody>
              {g.rows.map((t) => (
                <Row key={t.path} token={t} />
              ))}
            </tbody>
          </table>
        </section>
      ))}
    </div>
  );
}
