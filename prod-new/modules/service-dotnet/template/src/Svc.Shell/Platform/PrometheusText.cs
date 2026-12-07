using System.Collections.Concurrent;
using System.Diagnostics.Metrics;
using System.Globalization;
using System.Text;
using Svc.Orchestration;

namespace Svc.Shell.Platform;

/// <summary>Renders the service's meter as Prometheus text from an in-process MeterListener, with no pre-release package.</summary>
internal sealed class PrometheusText : IDisposable
{
    private readonly MeterListener _listener = new();
    private readonly ConcurrentDictionary<string, long> _counters = new(StringComparer.Ordinal);
    private readonly ConcurrentDictionary<string, long> _gauges = new(StringComparer.Ordinal);
    private readonly ConcurrentDictionary<string, string> _types = new(StringComparer.Ordinal);

    public PrometheusText()
    {
        _listener.InstrumentPublished = (instrument, listener) =>
        {
            if (string.Equals(instrument.Meter.Name, Telemetry.Name, StringComparison.Ordinal))
            {
                _types[instrument.Name] = instrument is ObservableGauge<long> ? "gauge" : "counter";
                listener.EnableMeasurementEvents(instrument);
            }
        };
        _listener.SetMeasurementEventCallback<long>((instrument, value, tags, _) =>
        {
            var series = Series(instrument.Name, tags);
            if (string.Equals(_types[instrument.Name], "gauge", StringComparison.Ordinal))
            {
                _gauges[series] = value;
            }
            else
            {
                _counters.AddOrUpdate(series, value, (_, old) => old + value);
            }
        });
        _listener.Start();
    }

    public string Render()
    {
        _gauges.Clear();
        _listener.RecordObservableInstruments();
        var sb = new StringBuilder();
        foreach (var (name, type) in _types.OrderBy(static t => t.Key, StringComparer.Ordinal))
        {
            sb.Append("# TYPE ").Append(name).Append(' ').Append(type).Append('\n');
            var source = string.Equals(type, "gauge", StringComparison.Ordinal) ? _gauges : _counters;
            foreach (var (series, value) in source.OrderBy(static s => s.Key, StringComparer.Ordinal))
            {
                if (series.StartsWith(name, StringComparison.Ordinal) && (series.Length == name.Length || series[name.Length] == '{'))
                {
                    sb.Append(series).Append(' ').Append(value.ToString(CultureInfo.InvariantCulture)).Append('\n');
                }
            }
        }

        return sb.ToString();
    }

    public void Dispose() => _listener.Dispose();

    private static string Series(string name, ReadOnlySpan<KeyValuePair<string, object?>> tags)
    {
        if (tags.IsEmpty)
        {
            return name;
        }

        var sorted = tags.ToArray().OrderBy(static t => t.Key, StringComparer.Ordinal);
        var labels = string.Join(',', sorted.Select(static t => $"{t.Key}=\"{Escape(Convert.ToString(t.Value, CultureInfo.InvariantCulture) ?? string.Empty)}\""));
        return $"{name}{{{labels}}}";
    }

    private static string Escape(string v) =>
        v.Replace("\\", "\\\\", StringComparison.Ordinal).Replace("\"", "\\\"", StringComparison.Ordinal).Replace("\n", "\\n", StringComparison.Ordinal);
}
