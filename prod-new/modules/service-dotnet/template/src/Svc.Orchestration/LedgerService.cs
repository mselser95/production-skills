using System.Diagnostics;
using Svc.Core;

namespace Svc.Orchestration;

/// <summary>The single writer: decides with the core, journals first, then advances the state.</summary>
public sealed class LedgerService
{
    private readonly Lock _gate = new();
    private readonly ILedgerLog _log;
    private readonly LedgerMetrics _metrics;
    private LedgerState _state;

    public LedgerService(ILedgerLog log, LedgerMetrics metrics)
    {
        ArgumentNullException.ThrowIfNull(log);
        ArgumentNullException.ThrowIfNull(metrics);
        _log = log;
        _metrics = metrics;
        var recovery = LedgerRules.Recover(log.Load());
        if (recovery.Fault is { } f)
        {
            throw new RecoveryException(
                $"journal is corrupt: entry {f.Index}{(f.Id is null ? string.Empty : $" (id {f.Id})")} is refused by the rules ({f.Outcome}); refusing to serve a partial ledger");
        }

        _state = recovery.State!;
        metrics.BindBalance(() => Balance);
    }

    public long Balance
    {
        get
        {
            lock (_gate)
            {
                return _state.Balance;
            }
        }
    }

    public Outcome Execute(CommandKind kind, string id, long amount)
    {
        var (span, label) = kind switch
        {
            CommandKind.Deposit => ("svc.deposit", "deposit"),
            CommandKind.Withdraw => ("svc.withdraw", "withdraw"),
            _ => throw new ArgumentOutOfRangeException(nameof(kind)),
        };
        using var activity = Telemetry.Source.StartActivity(span);
        activity?.SetTag("event_type", label);

        var ev = new LedgerEvent(id, kind, amount);
        Outcome outcome;
        lock (_gate)
        {
            var decision = LedgerRules.Apply(_state, ev);
            if (decision.Outcome == Outcome.Applied)
            {
                _log.Append(ev);
            }

            _state = decision.State;
            outcome = decision.Outcome;
        }

        _metrics.Command(label, OutcomeLabel.Of(outcome));
        return outcome;
    }
}
