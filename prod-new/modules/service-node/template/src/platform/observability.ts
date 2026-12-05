// The default Recorder: in-process counters and gauges rendered as Prometheus text exposition
// (no dependency). Satisfies the app's Recorder port structurally (platform never imports app).
// A second adapter over the OpenTelemetry API can replace it behind the same port; spans are
// call-site-checked against observability/spans.yaml and no exporter is wired yet.
type Labels = Readonly<Record<string, string>>;

interface Series {
  readonly type: "counter" | "gauge";
  readonly samples: Map<string, { labels: Labels; value: bigint }>;
}

const escapeLabel = (v: string): string =>
  v.replaceAll("\\", "\\\\").replaceAll("\n", "\\n").replaceAll('"', '\\"');

function labelKey(labels: Labels): string {
  return Object.keys(labels)
    .sort()
    .map((k) => `${k}="${escapeLabel(labels[k] ?? "")}"`)
    .join(",");
}

export class MetricsRecorder {
  readonly #series = new Map<string, Series>();

  #sample(name: string, type: Series["type"], labels: Labels) {
    let series = this.#series.get(name);
    if (series === undefined) {
      series = { type, samples: new Map() };
      this.#series.set(name, series);
    } else if (series.type !== type) {
      throw new TypeError(`metric ${name} is a ${series.type}, not a ${type}`);
    }
    const key = labelKey(labels);
    let sample = series.samples.get(key);
    if (sample === undefined) {
      sample = { labels, value: 0n };
      series.samples.set(key, sample);
    }
    return sample;
  }

  counter(name: string, labels: Labels = {}): void {
    this.#sample(name, "counter", labels).value += 1n;
  }

  gauge(name: string, value: number | bigint, labels: Labels = {}): void {
    this.#sample(name, "gauge", labels).value = BigInt(value);
  }

  span<T>(_name: string, _attrs: Labels, fn: () => T): T {
    return fn();
  }

  /** Prometheus text exposition format 0.0.4. */
  render(): string {
    const lines: string[] = [];
    for (const [name, series] of [...this.#series].sort(([a], [b]) => a.localeCompare(b))) {
      lines.push(`# TYPE ${name} ${series.type}`);
      for (const [key, sample] of [...series.samples].sort(([a], [b]) => a.localeCompare(b))) {
        lines.push(`${name}${key === "" ? "" : `{${key}}`} ${sample.value.toString()}`);
      }
    }
    return `${lines.join("\n")}\n`;
  }
}
