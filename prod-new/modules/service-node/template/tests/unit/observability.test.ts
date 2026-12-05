// verifies: implemented/platform_config
import { describe, expect, it } from "vitest";

import { MetricsRecorder } from "../../src/platform/observability.ts";

describe("MetricsRecorder", () => {
  it("renders counters and gauges with escaped label values", () => {
    const r = new MetricsRecorder();
    r.counter("a_total", { k: 'x"y\n' });
    r.counter("a_total", { k: 'x"y\n' });
    r.gauge("g", 7n);
    expect(r.render()).toBe(
      '# TYPE a_total counter\na_total{k="x\\"y\\n"} 2\n# TYPE g gauge\ng 7\n',
    );
  });

  it("a name keeps its type", () => {
    const r = new MetricsRecorder();
    r.counter("m");
    expect(() => {
      r.gauge("m", 1);
    }).toThrow(TypeError);
  });

  it("span returns the function result", () => {
    expect(new MetricsRecorder().span("s", {}, () => 42)).toBe(42);
  });
});
