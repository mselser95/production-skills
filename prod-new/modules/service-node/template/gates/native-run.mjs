// Imports every src/**/*.ts through real Node (type stripping, no tsc): a syntax Node cannot strip
// is a failure here even when tsc accepts it. main.ts is imported, not started (import.meta.main).
import { readdirSync } from "node:fs";
import { join } from "node:path";
import { pathToFileURL } from "node:url";

const root = join(import.meta.dirname, "..", "src");
const files = readdirSync(root, { recursive: true, encoding: "utf8" }).filter((p) =>
  p.endsWith(".ts"),
);
for (const file of files.sort()) {
  await import(pathToFileURL(join(root, file)).href);
}
console.log(`native-run: ${String(files.length)} files loaded by node ${process.version}`);
