// Finds every recorder.counter / gauge / span call site under src/ with the TypeScript AST (the
// typescript-eslint toolchain's TypeScript 6). A signal name that is not a string literal, or a
// label that is not a literal key, is a violation: the manifest could not be checked against it.
import { readdirSync, readFileSync } from "node:fs";
import { join, relative } from "node:path";
import ts from "typescript";

export interface Emission {
  readonly kind: "counter" | "gauge" | "span";
  readonly name: string;
  readonly labels: readonly string[];
  readonly file: string;
}

const isKind = (name: string): name is Emission["kind"] =>
  name === "counter" || name === "gauge" || name === "span";

export function sourceFiles(dir: string): string[] {
  return readdirSync(dir, { withFileTypes: true, recursive: true })
    .filter((e) => e.isFile() && e.name.endsWith(".ts"))
    .map((e) => join(e.parentPath, e.name))
    .sort();
}

export function emissions(root: string): { found: Emission[]; problems: string[] } {
  const found: Emission[] = [];
  const problems: string[] = [];
  for (const path of sourceFiles(join(root, "src"))) {
    const file = relative(root, path);
    const source = ts.createSourceFile(
      path,
      readFileSync(path, "utf8"),
      ts.ScriptTarget.ES2023,
      true,
    );
    const visit = (node: ts.Node): void => {
      if (
        ts.isCallExpression(node) &&
        ts.isPropertyAccessExpression(node.expression) &&
        isKind(node.expression.name.text) &&
        /recorder$/i.test(node.expression.expression.getText(source).replace(/^this\.#/, ""))
      ) {
        const kind = node.expression.name.text;
        if (!isKind(kind)) return;
        const [name, second, third] = node.arguments;
        if (name === undefined || !ts.isStringLiteral(name)) {
          problems.push(`${file}: ${kind} name is not a string literal`);
        } else {
          const labelArg = kind === "gauge" ? third : second;
          const keys: string[] = [];
          if (labelArg !== undefined) {
            if (!ts.isObjectLiteralExpression(labelArg)) {
              problems.push(`${file}: ${name.text} labels are not an object literal`);
            } else {
              for (const p of labelArg.properties) {
                if (ts.isPropertyAssignment(p) || ts.isShorthandPropertyAssignment(p)) {
                  keys.push(p.name.getText(source));
                } else problems.push(`${file}: ${name.text} has a spread or computed label`);
              }
            }
          }
          found.push({ kind, name: name.text, labels: keys.sort(), file });
        }
      }
      ts.forEachChild(node, visit);
    };
    visit(source);
  }
  return { found, problems };
}
