// The one exemption from "every component has a README section": the README's own walk-through example, and only while the
// component's source file IS that example, byte for byte. A real component that happens to share the name differs, so it is not exempt.

const STEP_ONE = /<!-- file: src\/components\/(\w+)\/\1\.tsx step: 1 -->\n```tsx\n([\s\S]*?)```/;

/** The name and the exact source of the component the README's walk-through adds in step 1, or undefined when there is none. */
export function workedExample(readme: string): { name: string; source: string } | undefined {
  const m = STEP_ONE.exec(readme);
  return m?.[1] === undefined || m[2] === undefined ? undefined : { name: m[1], source: m[2] };
}

/** True when the component directory `name` holds the README's step-1 example unchanged: the only component that needs no section. */
export function isWorkedExample(name: string, source: string, readme: string): boolean {
  const example = workedExample(readme);
  return example !== undefined && example.name === name && example.source === source;
}
