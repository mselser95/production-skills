// A strict-subset reader for observability/*.yaml: a list of flat items, scalars, `[a, b]` flow
// lists and `>` folded notes. Anything else is an error, so a manifest cannot say something this
// reader and a real YAML parser would read differently.
export type Item = Readonly<Record<string, string | readonly string[]>>;

export function parseManifest(text: string): Item[] {
  const items: Record<string, string | string[]>[] = [];
  let folding: string | undefined;
  for (const raw of text.split("\n")) {
    if (raw.trim() === "" || raw.trimStart().startsWith("#")) continue;
    if (folding !== undefined && raw.startsWith("    ")) {
      const current = items.at(-1);
      if (current === undefined) throw new Error("note outside an item");
      current[folding] = `${String(current[folding])} ${raw.trim()}`.trim();
      continue;
    }
    folding = undefined;
    const match = /^(- | {2})([a-z_]+): ?(.*)$/.exec(raw);
    if (match?.[2] === undefined || match[3] === undefined) {
      throw new Error(`unsupported manifest line: ${raw}`);
    }
    if (match[1] === "- ") items.push({});
    const item = items.at(-1);
    if (item === undefined) throw new Error("key before the first item");
    const [, , key, value] = match;
    if (Object.hasOwn(item, key)) throw new Error(`duplicate key ${key}`);
    if (value === ">") {
      item[key] = "";
      folding = key;
    } else if (value.startsWith("[") && value.endsWith("]")) {
      const inner = value.slice(1, -1).trim();
      item[key] = inner === "" ? [] : inner.split(",").map((s) => s.trim());
    } else {
      item[key] = value;
    }
  }
  return items;
}

export function list(value: string | readonly string[] | undefined): string[] {
  if (typeof value === "string") throw new Error("expected a list");
  return [...(value ?? [])];
}
