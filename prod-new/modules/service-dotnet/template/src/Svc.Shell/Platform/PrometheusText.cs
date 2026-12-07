using System.Diagnostics.Metrics;
using System.Globalization;
using System.Text;

namespace Svc.Shell.Platform;

/// <summary>
/// Renders ONE meter as Prometheus text (0.0.4) from an in-process MeterListener, with no pre-release package.
/// Counter and UpDownCounter deltas accumulate; observable instruments report their current value, which REPLACES
/// the stored one (never summed across scrapes); histograms keep cumulative buckets, sum and count. Nothing is
/// cleared on render, so concurrent scrapes see the same monotonic state.
/// </summary>
internal sealed class PrometheusText : IDisposable
{
    private static readonly double[] Bounds = [0, 5, 10, 25, 50, 75, 100, 250, 500, 750, 1000, 2500, 5000, 7500, 10000];

    private readonly Lock _gate = new();
    private readonly MeterListener _listener = new();
    private readonly SortedDictionary<string, Family> _families = new(StringComparer.Ordinal);

    public PrometheusText(Meter meter)
    {
        ArgumentNullException.ThrowIfNull(meter);
        _listener.InstrumentPublished = (instrument, listener) =>
        {
            if (!ReferenceEquals(instrument.Meter, meter) || Classify(instrument) is not { } kind)
            {
                return;
            }

            lock (_gate)
            {
                var name = Sanitize(instrument.Name);
                _families[name] = new Family(name, instrument.Description ?? string.Empty, kind);
            }

            listener.EnableMeasurementEvents(instrument);
        };
        _listener.SetMeasurementEventCallback<byte>((i, v, t, _) => Record(i, v, t));
        _listener.SetMeasurementEventCallback<short>((i, v, t, _) => Record(i, v, t));
        _listener.SetMeasurementEventCallback<int>((i, v, t, _) => Record(i, v, t));
        _listener.SetMeasurementEventCallback<long>((i, v, t, _) => Record(i, v, t));
        _listener.SetMeasurementEventCallback<float>((i, v, t, _) => Record(i, v, t));
        _listener.SetMeasurementEventCallback<double>((i, v, t, _) => Record(i, v, t));
        _listener.SetMeasurementEventCallback<decimal>((i, v, t, _) => Record(i, (double)v, t));
        _listener.Start();
    }

    public string Render()
    {
        lock (_gate)
        {
            _listener.RecordObservableInstruments();
            var sb = new StringBuilder();
            foreach (var family in _families.Values)
            {
                family.Write(sb);
            }

            return sb.ToString();
        }
    }

    public void Dispose() => _listener.Dispose();

    internal static string Escape(string value) =>
        value.Replace("\\", "\\\\", StringComparison.Ordinal).Replace("\"", "\\\"", StringComparison.Ordinal).Replace("\n", "\\n", StringComparison.Ordinal);

    private static Kind? Classify(Instrument instrument)
    {
        if (!instrument.GetType().IsGenericType)
        {
            return null;
        }

        var def = instrument.GetType().GetGenericTypeDefinition();
        if (def == typeof(Counter<>))
        {
            return Kind.Counter;
        }

        if (def == typeof(ObservableCounter<>))
        {
            return Kind.ObservedCounter;
        }

        if (def == typeof(UpDownCounter<>))
        {
            return Kind.UpDown;
        }

        if (def == typeof(ObservableUpDownCounter<>) || def == typeof(ObservableGauge<>) || def == typeof(Gauge<>))
        {
            return Kind.Gauge;
        }

        return def == typeof(Histogram<>) ? Kind.Histogram : null;
    }

    private static string Labels(ReadOnlySpan<KeyValuePair<string, object?>> tags)
    {
        if (tags.IsEmpty)
        {
            return string.Empty;
        }

        return string.Join(
            ',',
            tags.ToArray()
                .OrderBy(static t => t.Key, StringComparer.Ordinal)
                .Select(static t => $"{Sanitize(t.Key)}=\"{Escape(Convert.ToString(t.Value, CultureInfo.InvariantCulture) ?? string.Empty)}\""));
    }

    private static string Sanitize(string name)
    {
        var text = new string([.. name.Select(static c => c is (>= 'a' and <= 'z') or (>= 'A' and <= 'Z') or (>= '0' and <= '9') or '_' or ':' ? c : '_')]);
        return text.Length > 0 && char.IsAsciiDigit(text[0]) ? "_" + text : text;
    }

    private static string Number(double v)
    {
        if (double.IsNaN(v))
        {
            return "NaN";
        }

        if (double.IsInfinity(v))
        {
            return v > 0 ? "+Inf" : "-Inf";
        }

        return v == Math.Floor(v) && Math.Abs(v) < 1e15
            ? ((long)v).ToString(CultureInfo.InvariantCulture)
            : v.ToString("R", CultureInfo.InvariantCulture);
    }

    private void Record(Instrument instrument, double value, ReadOnlySpan<KeyValuePair<string, object?>> tags)
    {
        var labels = Labels(tags);
        lock (_gate)
        {
            if (_families.TryGetValue(Sanitize(instrument.Name), out var family))
            {
                family.Record(labels, value);
            }
        }
    }

    private enum Kind
    {
        Counter,
        ObservedCounter,
        UpDown,
        Gauge,
        Histogram,
    }

    private sealed class Hist
    {
        public long[] Counts { get; } = new long[Bounds.Length];

        public long Count { get; set; }

        public double Sum { get; set; }
    }

    private sealed class Family(string name, string help, Kind kind)
    {
        private readonly SortedDictionary<string, double> _values = new(StringComparer.Ordinal);
        private readonly SortedDictionary<string, Hist> _hists = new(StringComparer.Ordinal);

        public void Record(string labels, double value)
        {
            switch (kind)
            {
                case Kind.Counter:
                case Kind.UpDown:
                    _values[labels] = _values.GetValueOrDefault(labels) + value;
                    break;
                case Kind.ObservedCounter:
                case Kind.Gauge:
                    _values[labels] = value;
                    break;
                case Kind.Histogram:
                default:
                    if (!_hists.TryGetValue(labels, out var h))
                    {
                        h = new Hist();
                        _hists[labels] = h;
                    }

                    h.Count++;
                    h.Sum += value;
                    var slot = Array.FindIndex(Bounds, b => value <= b);
                    if (slot >= 0)
                    {
                        h.Counts[slot]++;
                    }

                    break;
            }
        }

        public void Write(StringBuilder sb)
        {
            var type = kind switch
            {
                Kind.Counter or Kind.ObservedCounter => "counter",
                Kind.Histogram => "histogram",
                _ => "gauge",
            };
            var text = string.IsNullOrEmpty(help) ? name : help.Replace("\\", "\\\\", StringComparison.Ordinal).Replace("\n", "\\n", StringComparison.Ordinal);
            sb.Append("# HELP ").Append(name).Append(' ').Append(text).Append('\n');
            sb.Append("# TYPE ").Append(name).Append(' ').Append(type).Append('\n');
            foreach (var (labels, value) in _values)
            {
                sb.Append(name).Append(Braces(labels)).Append(' ').Append(Number(value)).Append('\n');
            }

            foreach (var (labels, h) in _hists)
            {
                long cumulative = 0;
                for (var i = 0; i < Bounds.Length; i++)
                {
                    cumulative += h.Counts[i];
                    sb.Append(name).Append("_bucket").Append(Braces(Join(labels, "le=\"" + Number(Bounds[i]) + "\""))).Append(' ').Append(cumulative.ToString(CultureInfo.InvariantCulture)).Append('\n');
                }

                sb.Append(name).Append("_bucket").Append(Braces(Join(labels, "le=\"+Inf\""))).Append(' ').Append(h.Count.ToString(CultureInfo.InvariantCulture)).Append('\n');
                sb.Append(name).Append("_sum").Append(Braces(labels)).Append(' ').Append(Number(h.Sum)).Append('\n');
                sb.Append(name).Append("_count").Append(Braces(labels)).Append(' ').Append(h.Count.ToString(CultureInfo.InvariantCulture)).Append('\n');
            }
        }

        private static string Join(string labels, string extra) => labels.Length == 0 ? extra : labels + "," + extra;

        private static string Braces(string labels) => labels.Length == 0 ? string.Empty : "{" + labels + "}";
    }
}
