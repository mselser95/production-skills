// verifies: units_ledger/metrics_exposition
using System.Diagnostics.Metrics;
using Svc.Shell.Platform;

namespace Svc.Tests.Unit;

public class PrometheusTextTests
{
    private static string[] Lines(string text) => text.Split('\n', StringSplitOptions.RemoveEmptyEntries);

    [Fact]
    public void Counters_of_every_numeric_type_accumulate_and_print_help_and_type()
    {
        using var meter = new Meter("t.counters");
        var c = meter.CreateCounter<long>("t_long_total", description: "A long counter.");
        var d = meter.CreateCounter<double>("t_double_total");
        using var prom = new PrometheusText(meter);
        c.Add(2);
        c.Add(3);
        d.Add(0.5);
        d.Add(0.25);
        var lines = Lines(prom.Render());
        Assert.Contains("# HELP t_long_total A long counter.", lines);
        Assert.Contains("# TYPE t_long_total counter", lines);
        Assert.Contains("t_long_total 5", lines);
        Assert.Contains("t_double_total 0.75", lines);
        Assert.Contains("# HELP t_double_total t_double_total", lines);
    }

    [Fact]
    public void An_up_down_counter_is_a_gauge_and_goes_down()
    {
        using var meter = new Meter("t.updown");
        var u = meter.CreateUpDownCounter<int>("t_inflight");
        using var prom = new PrometheusText(meter);
        u.Add(5);
        u.Add(-2);
        var lines = Lines(prom.Render());
        Assert.Contains("# TYPE t_inflight gauge", lines);
        Assert.Contains("t_inflight 3", lines);
    }

    [Fact]
    public void Observable_instruments_are_replaced_per_scrape_never_summed()
    {
        using var meter = new Meter("t.observable");
        var value = 7L;
        meter.CreateObservableGauge("t_gauge", () => value);
        meter.CreateObservableCounter("t_obs_total", () => value);
        using var prom = new PrometheusText(meter);
        var first = prom.Render();
        var second = prom.Render();
        Assert.Equal(first, second);
        Assert.Contains("t_gauge 7", Lines(first));
        Assert.Contains("t_obs_total 7", Lines(first));
        Assert.Contains("# TYPE t_obs_total counter", Lines(first));
        value = 9;
        Assert.Contains("t_gauge 9", Lines(prom.Render()));
    }

    [Fact]
    public void A_histogram_prints_cumulative_buckets_the_inf_bucket_sum_and_count()
    {
        using var meter = new Meter("t.hist");
        var h = meter.CreateHistogram<double>("t_latency", "ms");
        using var prom = new PrometheusText(meter);
        h.Record(3, new KeyValuePair<string, object?>("route", "a"));
        h.Record(80, new KeyValuePair<string, object?>("route", "a"));
        h.Record(99999, new KeyValuePair<string, object?>("route", "a"));
        var lines = Lines(prom.Render());
        Assert.Contains("# TYPE t_latency histogram", lines);
        Assert.Contains("t_latency_bucket{route=\"a\",le=\"0\"} 0", lines);
        Assert.Contains("t_latency_bucket{route=\"a\",le=\"5\"} 1", lines);
        Assert.Contains("t_latency_bucket{route=\"a\",le=\"100\"} 2", lines);
        Assert.Contains("t_latency_bucket{route=\"a\",le=\"10000\"} 2", lines);
        Assert.Contains("t_latency_bucket{route=\"a\",le=\"+Inf\"} 3", lines);
        Assert.Contains("t_latency_sum{route=\"a\"} 100082", lines);
        Assert.Contains("t_latency_count{route=\"a\"} 3", lines);
    }

    [Fact]
    public void Label_values_are_escaped_and_labels_sorted()
    {
        using var meter = new Meter("t.labels");
        var c = meter.CreateCounter<long>("t_labels_total");
        using var prom = new PrometheusText(meter);
        c.Add(1, new KeyValuePair<string, object?>("z", "a\"b\\c\nd"), new KeyValuePair<string, object?>("a", "x"));
        Assert.Contains("t_labels_total{a=\"x\",z=\"a\\\"b\\\\c\\nd\"} 1", Lines(prom.Render()));
    }

    [Fact]
    public void Only_the_owned_meter_is_rendered()
    {
        using var mine = new Meter("t.mine");
        using var other = new Meter("t.mine");
        var a = mine.CreateCounter<long>("t_mine_total");
        var b = other.CreateCounter<long>("t_other_total");
        using var prom = new PrometheusText(mine);
        a.Add(1);
        b.Add(1);
        var text = prom.Render();
        Assert.Contains("t_mine_total 1", text, StringComparison.Ordinal);
        Assert.DoesNotContain("t_other_total", text, StringComparison.Ordinal);
    }

    [Fact]
    public void Concurrent_scrapes_and_writes_never_lose_or_clear_state()
    {
        using var meter = new Meter("t.concurrent");
        var c = meter.CreateCounter<long>("t_conc_total");
        meter.CreateObservableGauge("t_conc_gauge", () => 1L);
        using var prom = new PrometheusText(meter);
        Parallel.For(0, 8, i =>
        {
            for (var n = 0; n < 500; n++)
            {
                c.Add(1);
                if (i % 2 == 0)
                {
                    Assert.Contains("t_conc_gauge 1", prom.Render(), StringComparison.Ordinal);
                }
            }
        });
        Assert.Contains("t_conc_total 4000", Lines(prom.Render()));
    }
}
