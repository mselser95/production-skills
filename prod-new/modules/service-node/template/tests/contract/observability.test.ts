// verifies: implemented/observability_contract
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

import { Api } from "../../src/adapters/inbound/httpApi.ts";
import { MemoryStore } from "../../src/adapters/outbound/memoryStore.ts";
import { LedgerService } from "../../src/app/ledgerService.ts";
import { SystemClock } from "../../src/platform/clock.ts";
import { UuidGenerator } from "../../src/platform/ids.ts";
import { MetricsRecorder } from "../../src/platform/observability.ts";
import { emissions } from "../support/emissions.ts";
import { type Item, list, parseManifest } from "../support/manifest.ts";

const root = join(import.meta.dirname, "..", "..");
const read = (name: string): Item[] =>
  parseManifest(readFileSync(join(root, "observability", name), "utf8"));
const metrics = read("emitted-metrics.yaml");
const spans = read("spans.yaml");
const { found, problems } = emissions(root);

const names = (kind: string) => new Set(found.filter((e) => e.kind === kind).map((e) => e.name));
const metricNames = new Set([...names("counter"), ...names("gauge")]);

function scrape(): string {
  const recorder = new MetricsRecorder();
  recorder.gauge("svc_build_info", 1, { revision: "test" });
  const service = new LedgerService(
    new MemoryStore(),
    new SystemClock(),
    new UuidGenerator(),
    recorder,
  );
  service.deposit("10.00");
  service.deposit("1.00", "same");
  service.deposit("1.00", "same");
  expect(() => service.withdraw("999.00")).toThrow();
  expect(() => service.withdraw("0")).toThrow();
  return new Api(service, () => recorder.render(), "x".repeat(32)).handle(
    "GET",
    "/metrics",
    {},
    new Uint8Array(),
  ).body;
}

describe("observability contract", () => {
  it("every call site names its signal with literals", () => {
    expect(problems).toEqual([]);
  });

  it("every metric emitted in code is declared in emitted-metrics.yaml", () => {
    const declared = new Set(metrics.map((m) => m.name));
    expect([...metricNames].filter((n) => !declared.has(n))).toEqual([]);
  });

  it("every metric declared in emitted-metrics.yaml is emitted in code", () => {
    expect(
      metrics.map((m) => m.name).filter((n) => typeof n === "string" && !metricNames.has(n)),
    ).toEqual([]);
  });

  it("declared type and closed label set match each call site", () => {
    for (const m of metrics) {
      const sites = found.filter((e) => e.name === m.name);
      expect(sites.length, String(m.name)).toBeGreaterThan(0);
      for (const site of sites) {
        expect(site.kind, `${site.file} ${site.name}`).toBe(m.type);
        expect(site.labels, `${site.file} ${site.name}`).toEqual(list(m.labels).sort());
      }
    }
  });

  it("a real /metrics scrape exposes exactly the declared series and labels", () => {
    const text = scrape();
    const scraped = new Map<string, Set<string>>();
    for (const line of text.split("\n").filter((l) => l !== "" && !l.startsWith("#"))) {
      const match = /^([a-z_]+)(?:\{(.*)\})? -?[0-9]+$/.exec(line);
      expect(match, line).not.toBeNull();
      const labelKeys = [...(match?.[2] ?? "").matchAll(/([a-z_]+)="/g)].map((m) => m[1] ?? "");
      scraped.set(match?.[1] ?? "", new Set(labelKeys));
    }
    expect([...scraped.keys()].sort()).toEqual(metrics.map((m) => String(m.name)).sort());
    for (const m of metrics) {
      expect([...(scraped.get(String(m.name)) ?? [])].sort(), String(m.name)).toEqual(
        list(m.labels).sort(),
      );
    }
    expect(text).toContain('svc_commands_total{command="deposit",outcome="duplicate"} 1');
    expect(text).toContain('svc_commands_total{command="withdraw",outcome="rejected"} 1');
    expect(text).toContain('svc_commands_total{command="withdraw",outcome="invalid_amount"} 1');
  });

  it("spans in code and spans.yaml agree, and emitted_by names a file holding the name", () => {
    expect([...names("span")].sort()).toEqual(spans.map((s) => String(s.name)).sort());
    for (const s of spans) {
      const file = /^(src\/\S+\.ts)/.exec(String(s.emitted_by))?.[1];
      expect(file, String(s.name)).toBeDefined();
      expect(readFileSync(join(root, file ?? ""), "utf8")).toContain(`"${String(s.name)}"`);
      const site = found.find((e) => e.kind === "span" && e.name === s.name);
      expect(site?.labels, String(s.name)).toEqual(list(s.attrs).sort());
    }
  });
});
