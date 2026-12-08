namespace Svc.Core;

/// <summary>The units ledger's rules: pure, total, no clock, no I/O. Amounts are integer minor units.</summary>
public static class LedgerRules
{
    public const int MaxIdLength = 64;
    public const long MaxAmount = 1_000_000_000_000;
    public const long MaxBalance = 1_000_000_000_000_000_000;

    public static Decision Apply(LedgerState state, LedgerEvent ev)
    {
        ArgumentNullException.ThrowIfNull(state);
        ArgumentNullException.ThrowIfNull(ev);

        if (!IsValidId(ev.Id) || ev.Amount <= 0 || ev.Amount > MaxAmount)
        {
            return new Decision(state, Outcome.Invalid);
        }

        if (state.Seen.Contains(ev.Id))
        {
            return new Decision(state, Outcome.Duplicate);
        }

        long next;
        switch (ev.Kind)
        {
            case CommandKind.Deposit:
                next = state.Balance + ev.Amount;
                if (next > MaxBalance)
                {
                    return new Decision(state, Outcome.Rejected);
                }

                break;
            case CommandKind.Withdraw:
                if (ev.Amount > state.Balance)
                {
                    return new Decision(state, Outcome.Rejected);
                }

                next = state.Balance - ev.Amount;
                break;
            default:
                return new Decision(state, Outcome.Invalid);
        }

        return new Decision(new LedgerState(next, state.Seen.Add(ev.Id)), Outcome.Applied);
    }

    /// <summary>
    /// Rebuild the state from the journal. Only admitted events are ever journalled, so every entry must apply: the first one the
    /// rules refuse (invalid, uncovered, over the ceiling, or an id already folded) is corruption and fails the recovery with its
    /// index and id, never its amount. No partial state is returned.
    /// </summary>
    public static Recovery Recover(IEnumerable<LedgerEvent> log)
    {
        ArgumentNullException.ThrowIfNull(log);
        var state = LedgerState.Empty;
        var index = 0;
        foreach (var ev in log)
        {
            if (ev is null)
            {
                return new Recovery(null, new RecoveryFault(index, null, Outcome.Invalid));
            }

            var d = Apply(state, ev);
            if (d.Outcome != Outcome.Applied)
            {
                return new Recovery(null, new RecoveryFault(index, IsValidId(ev.Id) ? ev.Id : null, d.Outcome));
            }

            state = d.State;
            index++;
        }

        return new Recovery(state, null);
    }

    public static bool IsValidId(string? id)
    {
        if (string.IsNullOrEmpty(id) || id.Length > MaxIdLength)
        {
            return false;
        }

        foreach (var c in id)
        {
            var ok = c is (>= 'a' and <= 'z') or (>= 'A' and <= 'Z') or (>= '0' and <= '9') or '_' or '-' or '.';
            if (!ok)
            {
                return false;
            }
        }

        return true;
    }
}
