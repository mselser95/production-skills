import { built, cssVarName, declarations } from '@ds-scope/tokens';
import type { ResolvedToken } from '@ds-scope/tokens';

const SAMPLE = 'The quick brown fox jumps over the lazy dog';

/** The CSS properties of a typography composite, as the inline style object its declarations give. */
function sampleStyle(t: ResolvedToken): Record<string, string> {
  const out: Record<string, string> = {};
  for (const [name, value] of declarations(t)) {
    const prop = name.slice(cssVarName(t.path).length + 1).replace(/-(\w)/g, (_m, c: string) => c.toUpperCase());
    out[prop] = value;
  }
  return out;
}

/** Every named text style, generated from the typography tokens, each set in its own sample. */
export function TypePage() {
  const styles = Object.values(built.shared).filter((t) => t.layer === 'typography');
  return (
    <div>
      <p>Every named text style, read from the tokens package. The sample is set with the style&apos;s own declarations.</p>
      <table>
        <thead>
          <tr>
            <th scope="col">Style</th>
            <th scope="col">Declarations</th>
            <th scope="col">Sample</th>
          </tr>
        </thead>
        <tbody>
          {styles.map((t) => (
            <tr key={t.path}>
              <th scope="row">{t.path}</th>
              <td>
                {declarations(t).map(([name, value]) => (
                  <div key={name}>
                    <code>{`${name}: ${value}`}</code>
                  </div>
                ))}
              </td>
              <td>
                {/* A live swatch: client-only (the CSSOM applies it). If the docs are ever rendered on a server, switch these to CSS variables. */}
                <span data-sample={t.path} style={sampleStyle(t)}>
                  {SAMPLE}
                </span>
              </td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}
