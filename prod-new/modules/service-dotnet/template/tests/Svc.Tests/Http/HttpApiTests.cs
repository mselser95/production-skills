// verifies: units_ledger/http_surface, units_ledger/write_authn, units_ledger/http_hardening, units_ledger/trace_propagation
using System.Diagnostics;
using System.Net;

namespace Svc.Tests.Http;

public class HttpApiTests
{
    [Fact]
    public async Task Health_ready_deposit_then_read_the_balance()
    {
        await using var h = await Harness.StartAsync();
        Assert.Equal(HttpStatusCode.OK, (await h.Client.GetAsync("/healthz")).StatusCode);
        Assert.Equal(HttpStatusCode.OK, (await h.Client.GetAsync("/readyz")).StatusCode);
        var dep = await h.Client.SendAsync(h.Post("/deposit", """{"id":"a","amount":250}"""));
        Assert.Equal(HttpStatusCode.OK, dep.StatusCode);
        Assert.Contains("\"balance_minor\":250", await h.Client.GetStringAsync("/balance"), StringComparison.Ordinal);
        var over = await h.Client.SendAsync(h.Post("/withdraw", """{"id":"b","amount":251}"""));
        Assert.Equal(HttpStatusCode.Conflict, over.StatusCode);
        var bad = await h.Client.SendAsync(h.Post("/deposit", """{"id":"","amount":1}"""));
        Assert.Equal(HttpStatusCode.BadRequest, bad.StatusCode);
    }

    [Theory]
    [InlineData(null)]
    [InlineData("wrong-token-0123456")]
    public async Task Writes_without_the_exact_bearer_token_are_refused_and_do_nothing(string? token)
    {
        await using var h = await Harness.StartAsync();
        var res = await h.Client.SendAsync(h.Post("/deposit", """{"id":"a","amount":5}""", token));
        Assert.Equal(HttpStatusCode.Unauthorized, res.StatusCode);
        Assert.Contains("\"balance_minor\":0", await h.Client.GetStringAsync("/balance"), StringComparison.Ordinal);
    }

    [Fact]
    public async Task An_oversized_body_is_refused()
    {
        await using var h = await Harness.StartAsync();
        var res = await h.Client.SendAsync(h.Post("/deposit", "{\"id\":\"" + new string('a', 20000) + "\",\"amount\":1}"));
        Assert.Equal(HttpStatusCode.RequestEntityTooLarge, res.StatusCode);
    }

    [Fact]
    public async Task An_incoming_traceparent_is_continued_by_the_use_case_span()
    {
        var spans = new List<Activity>();
        using var listener = new ActivityListener
        {
            ShouldListenTo = static s => s.Name == "Svc",
            Sample = static (ref ActivityCreationOptions<ActivityContext> _) => ActivitySamplingResult.AllData,
            ActivityStopped = a => { lock (spans) { spans.Add(a); } },
        };
        ActivitySource.AddActivityListener(listener);
        await using var h = await Harness.StartAsync();
        var req = h.Post("/deposit", """{"id":"t","amount":1}""");
        req.Headers.TryAddWithoutValidation("traceparent", "00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01");
        using (OpenTelemetry.SuppressInstrumentationScope.Begin())
        {
            // The in-process client is itself instrumented and would replace the traceparent under test.
            Assert.Equal(HttpStatusCode.OK, (await h.Client.SendAsync(req)).StatusCode);
        }

        Activity span;
        lock (spans)
        {
            span = Assert.Single(spans, static a => a.OperationName == "svc.deposit" && a.TraceId.ToHexString() == "0af7651916cd43dd8448eb211c80319c");
        }

        Assert.Equal("0af7651916cd43dd8448eb211c80319c", span.TraceId.ToHexString());
    }
}
