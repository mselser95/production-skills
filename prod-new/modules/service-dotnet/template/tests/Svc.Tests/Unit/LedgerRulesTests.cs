// verifies: units_ledger/no_overdraft, units_ledger/event_validity, units_ledger/idempotency, units_ledger/recovery_rebuild_from_log
using Svc.Core;

namespace Svc.Tests.Unit;

public class LedgerRulesTests
{
    private static LedgerEvent Dep(string id, long amount) => new(id, CommandKind.Deposit, amount);

    private static LedgerEvent Wd(string id, long amount) => new(id, CommandKind.Withdraw, amount);

    [Fact]
    public void A_deposit_then_a_covered_withdrawal_applies_exactly()
    {
        var d = LedgerRules.Apply(LedgerState.Empty, Dep("a", 100));
        Assert.Equal(Outcome.Applied, d.Outcome);
        var w = LedgerRules.Apply(d.State, Wd("b", 100));
        Assert.Equal(Outcome.Applied, w.Outcome);
        Assert.Equal(0, w.State.Balance);
    }

    [Fact]
    public void An_uncovered_withdrawal_is_rejected_and_leaves_the_state_alone()
    {
        var s = LedgerRules.Apply(LedgerState.Empty, Dep("a", 100)).State;
        var w = LedgerRules.Apply(s, Wd("b", 101));
        Assert.Equal(Outcome.Rejected, w.Outcome);
        Assert.Same(s, w.State);
    }

    [Fact]
    public void A_deposit_past_the_balance_ceiling_is_rejected()
    {
        var s = new LedgerState(LedgerRules.MaxBalance, LedgerState.Empty.Seen);
        Assert.Equal(Outcome.Rejected, LedgerRules.Apply(s, Dep("a", 1)).Outcome);
        var below = new LedgerState(LedgerRules.MaxBalance - 1, LedgerState.Empty.Seen);
        Assert.Equal(Outcome.Applied, LedgerRules.Apply(below, Dep("a", 1)).Outcome);
    }

    [Fact]
    public void Reapplying_an_admitted_id_is_a_duplicate_that_changes_nothing()
    {
        var s = LedgerRules.Apply(LedgerState.Empty, Dep("a", 5)).State;
        var again = LedgerRules.Apply(s, Dep("a", 5));
        Assert.Equal(Outcome.Duplicate, again.Outcome);
        Assert.Same(s, again.State);
    }

    [Theory]
    [InlineData("", 1)]
    [InlineData("has space", 1)]
    [InlineData("ok", 0)]
    [InlineData("ok", -1)]
    [InlineData("ok", LedgerRules.MaxAmount + 1)]
    public void Bad_ids_and_amounts_are_invalid(string id, long amount) =>
        Assert.Equal(Outcome.Invalid, LedgerRules.Apply(LedgerState.Empty, Dep(id, amount)).Outcome);

    [Fact]
    public void The_bounds_themselves_are_valid()
    {
        Assert.Equal(Outcome.Applied, LedgerRules.Apply(LedgerState.Empty, Dep(new string('a', LedgerRules.MaxIdLength), LedgerRules.MaxAmount)).Outcome);
        Assert.Equal(Outcome.Invalid, LedgerRules.Apply(LedgerState.Empty, Dep(new string('a', LedgerRules.MaxIdLength + 1), 1)).Outcome);
        Assert.False(LedgerRules.IsValidId(null));
        Assert.True(LedgerRules.IsValidId("aZ09_-."));
    }

    [Fact]
    public void An_unknown_command_kind_is_invalid() =>
        Assert.Equal(Outcome.Invalid, LedgerRules.Apply(LedgerState.Empty, new LedgerEvent("a", (CommandKind)99, 1)).Outcome);

    [Theory]
    [InlineData("a")]
    [InlineData("z")]
    [InlineData("A")]
    [InlineData("Z")]
    [InlineData("0")]
    [InlineData("9")]
    public void The_edges_of_every_allowed_character_class_are_valid(string id) => Assert.True(LedgerRules.IsValidId(id));

    [Theory]
    [InlineData("{")]
    [InlineData("@")]
    [InlineData("[")]
    [InlineData("`")]
    [InlineData("/")]
    [InlineData(":")]
    public void The_characters_just_outside_each_class_are_invalid(string id) => Assert.False(LedgerRules.IsValidId(id));

    [Fact]
    public void Null_arguments_are_refused()
    {
        Assert.Throws<ArgumentNullException>(() => LedgerRules.Apply(null!, Dep("a", 1)));
        Assert.Throws<ArgumentNullException>(() => LedgerRules.Apply(LedgerState.Empty, null!));
        Assert.Throws<ArgumentNullException>(() => LedgerRules.Recover(null!));
    }

    [Fact]
    public void Recovering_a_clean_journal_returns_the_state_and_no_fault()
    {
        var r = LedgerRules.Recover([Dep("a", 100), Wd("b", 40)]);
        Assert.Null(r.Fault);
        Assert.Equal(60, r.State!.Balance);
        Assert.Equal(LedgerState.Empty, LedgerRules.Recover([]).State);
    }

    [Theory]
    [InlineData(Outcome.Invalid)]
    [InlineData(Outcome.Rejected)]
    [InlineData(Outcome.Duplicate)]
    public void Recovering_stops_at_the_first_refused_entry_and_returns_no_state(Outcome refused)
    {
        var bad = refused switch
        {
            Outcome.Invalid => Dep("x", 0),
            Outcome.Rejected => Wd("x", 1_000),
            _ => Dep("a", 1),
        };
        var r = LedgerRules.Recover([Dep("a", 10), bad, Dep("never-reached", 1)]);
        Assert.Null(r.State);
        Assert.Equal(new RecoveryFault(1, bad.Id, refused), r.Fault);
    }

    [Fact]
    public void A_refused_entry_with_an_invalid_id_is_reported_without_the_id()
    {
        var r = LedgerRules.Recover([new LedgerEvent("has space", CommandKind.Deposit, 1)]);
        Assert.Equal(new RecoveryFault(0, null, Outcome.Invalid), r.Fault);
        Assert.Null(LedgerRules.Recover([new LedgerEvent(null!, CommandKind.Deposit, 1)]).Fault!.Value.Id);
    }

    [Fact]
    public void A_null_journal_entry_is_a_fault_at_its_index_with_no_id()
    {
        var r = LedgerRules.Recover([Dep("a", 1), null!, Dep("c", 1)]);
        Assert.Null(r.State);
        Assert.Equal(new RecoveryFault(1, null, Outcome.Invalid), r.Fault);
    }
}
