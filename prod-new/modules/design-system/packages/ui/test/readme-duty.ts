// The one exemption from "every component has a README section": the README's own walk-through example, and only while the
// component's DIRECTORY holds exactly the files the walk-through creates for it, each byte for byte as its README block. A real
// component that shares the name differs, and so does one with an extra file next to the example, so neither is exempt.

const STEP_ONE = /<!-- file: src\/components\/(\w+)\/\1\.tsx step: 1 -->\n```tsx\n/;
const BLOCK = /<!-- file: src\/components\/(\w+)\/([^\s/]+) step: \d+ -->\n```\w*\n([\s\S]*?)```/g;

/** The name of the step-1 component and, per file of its directory, the exact text of its README block; undefined when there is none. */
export function workedExample(readme: string): { name: string; files: ReadonlyMap<string, string> } | undefined {
  const name = STEP_ONE.exec(readme)?.[1];
  if (name === undefined) return undefined;
  const files = new Map<string, string>();
  for (const m of readme.matchAll(BLOCK)) if (m[1] === name && m[2] !== undefined) files.set(m[2], m[3] ?? '');
  return { name, files };
}

/** True when the component directory `name`, read as file name to text, is the README's example unchanged and complete: nothing missing, nothing extra. */
export function isWorkedExample(name: string, files: ReadonlyMap<string, string>, readme: string): boolean {
  const example = workedExample(readme);
  if (example === undefined || example.name !== name || example.files.size !== files.size) return false;
  for (const [file, text] of example.files) if (files.get(file) !== text) return false;
  return true;
}
