namespace Svc.Shell.Platform;

/// <summary>
/// Runs in the host's "stopping" phase, BEFORE any hosted service (Kestrel included) is stopped:
/// not-ready first, then the drain, then the listener closes.
/// </summary>
internal sealed class DrainOnStop(Readiness readiness, int drainMs) : IHostedLifecycleService
{
    public Task StartingAsync(CancellationToken cancellationToken) => Task.CompletedTask;

    public Task StartAsync(CancellationToken cancellationToken) => Task.CompletedTask;

    public Task StartedAsync(CancellationToken cancellationToken) => Task.CompletedTask;

    public async Task StoppingAsync(CancellationToken cancellationToken)
    {
        readiness.MarkNotReady();
        if (drainMs > 0)
        {
            try
            {
                await Task.Delay(drainMs, cancellationToken);
            }
            catch (OperationCanceledException)
            {
                // the host budget ran out: stop draining, never block the shutdown
            }
        }
    }

    public Task StopAsync(CancellationToken cancellationToken) => Task.CompletedTask;

    public Task StoppedAsync(CancellationToken cancellationToken) => Task.CompletedTask;
}
