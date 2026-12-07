// verifies: units_ledger/graceful_drain, units_ledger/clean_shutdown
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
}
