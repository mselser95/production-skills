// verifies: units_ledger/conservation, units_ledger/idempotency, units_ledger/recovery_rebuild_from_log
using CsCheck;
using Svc.Core;

namespace Svc.Tests.Properties;

public class LedgerPropertyTests
{
    private static readonly Gen<LedgerEvent> Events =
        Gen.Select(Gen.Int[0, 20], Gen.Bool, Gen.Long[-5, 500], (id, deposit, amount) =>
            new LedgerEvent("e" + id, deposit ? CommandKind.Deposit : CommandKind.Withdraw, amount));

    [Fact]
    public void Any_sequence_conserves_and_never_goes_negative() =>
        Events.List[0, 60].Sample(events =>
        {
            var state = LedgerState.Empty;
            long expected = 0;
            foreach (var ev in events)
            {
                var d = LedgerRules.Apply(state, ev);
                if (d.Outcome == Outcome.Applied)
                {
                    expected += ev.Kind == CommandKind.Deposit ? ev.Amount : -ev.Amount;
                }

                state = d.State;
                if (state.Balance < 0)
                {
                    return false;
                }
            }

            return state.Balance == expected;
        });

    [Fact]
    public void Reapplying_an_admitted_event_changes_nothing() =>
        Events.List[0, 40].Sample(events =>
        {
            var state = LedgerState.Empty;
            foreach (var ev in events)
            {
                var first = LedgerRules.Apply(state, ev);
                var second = LedgerRules.Apply(first.State, ev);
                if (first.Outcome == Outcome.Applied && (second.Outcome != Outcome.Duplicate || second.State != first.State))
                {
                    return false;
                }

                state = first.State;
            }

            return true;
        });

    [Fact]
    public void Replaying_the_admitted_log_rebuilds_the_state() =>
        Events.List[0, 60].Sample(events =>
        {
            var state = LedgerState.Empty;
            var admitted = new List<LedgerEvent>();
            foreach (var ev in events)
            {
                var d = LedgerRules.Apply(state, ev);
                if (d.Outcome == Outcome.Applied)
                {
                    admitted.Add(ev);
                }

                state = d.State;
            }

            var rebuilt = LedgerRules.Recover(admitted).State;
            return rebuilt is not null && rebuilt.Balance == state.Balance && rebuilt.Seen.SetEquals(state.Seen);
        });
}
