// verifies: units_ledger/observability_contract
using System.Diagnostics;
using System.Text.RegularExpressions;

namespace Svc.Tests.Http;

public static partial class ObservabilityContractTests
{
    [GeneratedRegex(@"^- name: (\S+)$", RegexOptions.Multiline | RegexOptions.CultureInvariant, matchTimeoutMilliseconds: 1000)]
    private static partial Regex NameLine();

    [GeneratedRegex(@"^- name: (\S+)\n  help: (.+)$", RegexOptions.Multiline | RegexOptions.CultureInvariant, matchTimeoutMilliseconds: 1000)]
    private static partial Regex HelpLine();

    private static string[] Declared(string file) =>
        [.. NameLine().Matches(File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "observability", file))).Select(static m => m.Groups[1].Value).Order(StringComparer.Ordinal)];

    [Fact]
    public static async Task A_real_scrape_exposes_exactly_the_declared_series()
    {
        await using var h = await Harness.StartAsync();
        await h.Client.SendAsync(h.Post("/deposit", """{"id":"a","amount":5}"""));
        var text = await h.Client.GetStringAsync("/metrics");
        var scraped = text.Split('\n', StringSplitOptions.RemoveEmptyEntries)
            .Where(static l => l.StartsWith("# TYPE ", StringComparison.Ordinal))
            .Select(static l => l.Split(' ')[2]).Order(StringComparer.Ordinal).ToArray();
        Assert.Equal(Declared("emitted-metrics.yaml"), scraped);
        var manifest = await File.ReadAllTextAsync(Path.Combine(AppContext.BaseDirectory, "observability", "emitted-metrics.yaml"));
        foreach (Match m in HelpLine().Matches(manifest))
        {
            Assert.Contains("# HELP " + m.Groups[1].Value + " " + m.Groups[2].Value.Trim() + "\n", text, StringComparison.Ordinal);
        }

        Assert.Contains("svc_commands_total{command=\"deposit\",outcome=\"applied\"} 1", text, StringComparison.Ordinal);
        Assert.Contains("svc_build_info{revision=\"test\"} 1", text, StringComparison.Ordinal);
        Assert.Contains("svc_ledger_balance_minor 5", text, StringComparison.Ordinal);
    }

    [Fact]
    public static async Task The_spans_a_command_emits_are_the_declared_spans()
    {
        var names = new List<string>();
        var tags = new List<string>();
        using var listener = new ActivityListener
        {
            ShouldListenTo = static s => s.Name == "Svc",
            Sample = static (ref ActivityCreationOptions<ActivityContext> _) => ActivitySamplingResult.AllData,
            ActivityStopped = a => { lock (names) { names.Add(a.OperationName); tags.Add(a.OperationName + "=" + a.GetTagItem("event_type")); } },
        };
        ActivitySource.AddActivityListener(listener);
        await using var h = await Harness.StartAsync();
        await h.Client.SendAsync(h.Post("/deposit", """{"id":"a","amount":5}"""));
        await h.Client.SendAsync(h.Post("/withdraw", """{"id":"b","amount":1}"""));
        string[] seen;
        lock (names)
        {
            seen = [.. names.Distinct().Order(StringComparer.Ordinal)];
        }

        Assert.Equal(Declared("spans.yaml"), seen);
        lock (names)
        {
            Assert.Contains("svc.deposit=deposit", tags);
            Assert.Contains("svc.withdraw=withdraw", tags);
        }
    }
}
