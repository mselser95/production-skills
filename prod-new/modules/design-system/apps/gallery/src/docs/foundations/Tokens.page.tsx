import { built, declarations, MODES } from '@ds-scope/tokens';
import type { ResolvedToken } from '@ds-scope/tokens';

const byPath = (table: Readonly<Record<string, ResolvedToken>>): readonly ResolvedToken[] => Object.values(table);

/** The complete token inventory, generated: every token of the shared table and of each theme, with its layer, type and CSS declarations. */
export function TokensPage() {
  const groups = [{ id: 'shared', title: 'Theme independent', rows: byPath(built.shared) }, ...MODES.map((m) => ({ id: m, title: `Semantic, ${m} theme`, rows: byPath(built.themes[m]) }))];
  return (
    <div>
      <p>Every design token, read from the tokens package.</p>
      {groups.map((g) => (
        <section key={g.id} aria-labelledby={`tokens-${g.id}`}>
          <h2 id={`tokens-${g.id}`}>{g.title}</h2>
          <table>
            <thead>
              <tr>
                <th scope="col">Token</th>
                <th scope="col">Layer</th>
                <th scope="col">Type</th>
                <th scope="col">Value</th>
              </tr>
            </thead>
            <tbody>
              {g.rows.map((t) => (
                <tr key={t.path}>
                  <th scope="row">{t.path}</th>
                  <td>{t.layer}</td>
                  <td>{t.type}</td>
                  <td>
                    {declarations(t).map(([name, value]) => (
                      <div key={name}>
                        <code>{`${name}: ${value}`}</code>
                      </div>
                    ))}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </section>
      ))}
    </div>
  );
}
