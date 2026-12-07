using Svc.Core;

namespace Svc.Orchestration;

/// <summary>The append-only journal the ledger writes BEFORE it advances its state.</summary>
public interface ILedgerLog
{
    IReadOnlyList<LedgerEvent> Load();

    void Append(LedgerEvent ev);
}
