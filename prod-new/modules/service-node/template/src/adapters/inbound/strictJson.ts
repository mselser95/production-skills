// A strict JSON reader for request bodies: duplicate keys, nesting beyond MAX_JSON_DEPTH,
// trailing data and every non-JSON token (NaN, Infinity, comments) are refused. JSON.parse alone
// keeps the last duplicate silently, which lets two parsers disagree about one body.
export const MAX_JSON_DEPTH = 4;

export class JsonError extends Error {
  override name = "JsonError";
}

type Json = null | boolean | number | string | Json[] | { [key: string]: Json };

const NUMBER = /^-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?/;

class Reader {
  #at = 0;
  readonly #text: string;

  constructor(text: string) {
    this.#text = text;
  }

  parse(): Json {
    const value = this.#value(1);
    this.#space();
    if (this.#at !== this.#text.length) {
      throw new JsonError("trailing data");
    }
    return value;
  }

  #space(): void {
    while (" \t\n\r".includes(this.#text.charAt(this.#at)) && this.#at < this.#text.length) {
      this.#at += 1;
    }
  }

  #value(depth: number): Json {
    this.#space();
    const c = this.#text.charAt(this.#at);
    if (c === "{") return this.#object(depth);
    if (c === "[") return this.#array(depth);
    if (c === '"') return this.#string();
    for (const [word, value] of [
      ["true", true],
      ["false", false],
      ["null", null],
    ] as const) {
      if (this.#text.startsWith(word, this.#at)) {
        this.#at += word.length;
        return value;
      }
    }
    const number = NUMBER.exec(this.#text.slice(this.#at));
    if (number === null) throw new JsonError("unexpected token");
    this.#at += number[0].length;
    return Number(number[0]);
  }

  #string(): string {
    const start = this.#at;
    this.#at += 1;
    for (;;) {
      const c = this.#text.charAt(this.#at);
      if (c === "") throw new JsonError("unterminated string");
      if (c === "\\") this.#at += 2;
      else {
        this.#at += 1;
        if (c === '"') break;
      }
    }
    try {
      const parsed: unknown = JSON.parse(this.#text.slice(start, this.#at));
      if (typeof parsed === "string") return parsed;
    } catch {
      // fall through: control characters or a bad escape
    }
    throw new JsonError("bad string");
  }

  #array(depth: number): Json[] {
    if (depth > MAX_JSON_DEPTH) throw new JsonError("nested too deep");
    this.#at += 1;
    const items: Json[] = [];
    this.#space();
    if (this.#text.charAt(this.#at) === "]") {
      this.#at += 1;
      return items;
    }
    for (;;) {
      items.push(this.#value(depth + 1));
      this.#space();
      const c = this.#text.charAt(this.#at);
      this.#at += 1;
      if (c === "]") return items;
      if (c !== ",") throw new JsonError("expected , or ]");
    }
  }

  #object(depth: number): Json {
    if (depth > MAX_JSON_DEPTH) throw new JsonError("nested too deep");
    this.#at += 1;
    const entries = new Map<string, Json>();
    this.#space();
    if (this.#text.charAt(this.#at) === "}") {
      this.#at += 1;
      return {};
    }
    for (;;) {
      this.#space();
      if (this.#text.charAt(this.#at) !== '"') throw new JsonError("expected a key");
      const key = this.#string();
      if (entries.has(key)) throw new JsonError("duplicate key");
      this.#space();
      if (this.#text.charAt(this.#at) !== ":") throw new JsonError("expected :");
      this.#at += 1;
      entries.set(key, this.#value(depth + 1));
      this.#space();
      const c = this.#text.charAt(this.#at);
      this.#at += 1;
      if (c === "}") return Object.fromEntries(entries); // own properties: "__proto__" stays data
      if (c !== ",") throw new JsonError("expected , or }");
    }
  }
}

export function parseStrictJson(bytes: Uint8Array): unknown {
  let text: string;
  try {
    text = new TextDecoder("utf-8", { fatal: true, ignoreBOM: false }).decode(bytes);
  } catch {
    throw new JsonError("invalid UTF-8");
  }
  return new Reader(text).parse();
}
