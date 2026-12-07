// verifies: units_ledger/graceful_drain, units_ledger/clean_shutdown, units_ledger/inflight_survives_shutdown
using System.Diagnostics;
using System.Net;
using Svc.Shell.Platform;

namespace Svc.Tests.Http;

public class ShutdownTests
{
    [Fact]
    public async Task Readiness_flips_first_then_the_listener_closes_after_the_drain()
    {
        const int drainMs = 1500;
        await using var h = await Harness.StartAsync(drainMs);
        var readiness = h.App.Services.GetRequiredService<Readiness>();
        var clock = Stopwatch.StartNew();
        var stop = h.App.StopAsync();
        var deadline = Stopwatch.StartNew();
        while (readiness.IsReady && deadline.ElapsedMilliseconds < 1000)
        {
            await Task.Delay(10);
        }

        Assert.False(readiness.IsReady);
        var during = await h.Client.GetAsync("/readyz");
        Assert.Equal(HttpStatusCode.ServiceUnavailable, during.StatusCode);
        Assert.Equal(HttpStatusCode.OK, (await h.Client.GetAsync("/healthz")).StatusCode);
        await stop;
        Assert.True(clock.ElapsedMilliseconds >= drainMs - 100, $"stopped after {clock.ElapsedMilliseconds} ms");
        await Assert.ThrowsAsync<HttpRequestException>(() => h.Client.GetAsync("/healthz"));
    }

    private sealed class GateLog : Svc.Orchestration.ILedgerLog, IDisposable
    {
        private readonly SemaphoreSlim _release = new(0);

        public TaskCompletionSource Entered { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);

        public IReadOnlyList<Svc.Core.LedgerEvent> Load() => [];

        public void Append(Svc.Core.LedgerEvent ev)
        {
            Entered.SetResult();
            Assert.True(_release.Wait(TimeSpan.FromSeconds(10)));
        }

        public void Release() => _release.Release();

        public void Dispose() => _release.Dispose();
    }

    [Fact]
    public async Task A_request_in_flight_across_the_shutdown_completes()
    {
        using var log = new GateLog();
        await using var h = await Harness.StartAsync(drainMs: 200, log: log);
        var inflight = h.Client.SendAsync(h.Post("/deposit", """{"id":"slow","amount":9}"""));
        await log.Entered.Task.WaitAsync(TimeSpan.FromSeconds(5));
        var stop = h.App.StopAsync();
        var probe = new HttpClient { BaseAddress = h.Client.BaseAddress };
        var deadline = Stopwatch.StartNew();
        var closed = false;
        while (!closed && deadline.ElapsedMilliseconds < 5000)
        {
            try
            {
                await probe.GetAsync("/healthz");
                await Task.Delay(20);
            }
            catch (HttpRequestException)
            {
                closed = true;
            }
        }

        Assert.True(closed, "the listener never closed");
        Assert.False(inflight.IsCompleted);
        log.Release();
        var res = await inflight.WaitAsync(TimeSpan.FromSeconds(5));
        Assert.Equal(HttpStatusCode.OK, res.StatusCode);
        Assert.Contains("\"applied\"", await res.Content.ReadAsStringAsync(), StringComparison.Ordinal);
        await stop;
    }
}
