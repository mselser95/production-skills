namespace Svc.Shell.Platform;

/// <summary>Flipped to not-ready the moment shutdown starts, so a balancer stops routing before the listener closes.</summary>
internal sealed class Readiness
{
    private volatile bool _ready = true;

    public bool IsReady => _ready;

    public void MarkNotReady() => _ready = false;
}
