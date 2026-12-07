using Svc.Core;
using Svc.Orchestration;

namespace Svc.Shell.Adapters;

/// <summary>Process-lifetime journal behind the ILedgerLog port. A real service swaps in a durable adapter here.</summary>
internal sealed class MemoryLog : ILedgerLog
{
    private readonly List<LedgerEvent> _events = [];
    private readonly Lock _gate = new();

    public IReadOnlyList<LedgerEvent> Load()
    {
        lock (_gate)
        {
            return [.. _events];
        }
    }

    public void Append(LedgerEvent ev)
    {
        lock (_gate)
        {
            _events.Add(ev);
        }
    }
}
