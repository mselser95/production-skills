// verifies: units_ledger/journal_before_state, units_ledger/single_writer, units_ledger/recovery_rebuild_from_log
using System.Diagnostics.Metrics;
using Svc.Core;
using Svc.Orchestration;

namespace Svc.Tests.Unit;

public class LedgerServiceTests
{
    private sealed class ListLog(params LedgerEvent[] seed) : ILedgerLog
    {
        private readonly List<LedgerEvent> _events = [.. seed];

        public bool Fail { get; set; }

        public Action<LedgerEvent>? OnAppend { get; set; }

        public List<LedgerEvent> Events => _events;

        public IReadOnlyList<LedgerEvent> Load() => [.. _events];

        public void Append(LedgerEvent ev)
        {
            if (Fail)
            {
                throw new InvalidOperationException("journal down");
            }

            OnAppend?.Invoke(ev);
            _events.Add(ev);
        }
    }

    [Fact]
    public void Its_collaborators_are_required()
    {
        using var metrics = new LedgerMetrics("t");
        var log = new ListLog();
        Assert.Equal("log", Assert.Throws<ArgumentNullException>(() => new LedgerService(null!, metrics)).ParamName);
        Assert.Equal("metrics", Assert.Throws<ArgumentNullException>(() => new LedgerService(log, null!)).ParamName);
    }

    [Fact]
    public void Rebuilds_its_state_from_the_log_on_construction()
    {
        using var metrics = new LedgerMetrics("t");
        var service = new LedgerService(new ListLog(new LedgerEvent("a", CommandKind.Deposit, 70)), metrics);
        Assert.Equal(70, service.Balance);
    }

    [Fact]
    public void A_failing_journal_leaves_the_state_unchanged()
    {
        using var metrics = new LedgerMetrics("t");
        var log = new ListLog();
        var service = new LedgerService(log, metrics);
        service.Execute(CommandKind.Deposit, "a", 10);
        log.Fail = true;
        Assert.Throws<InvalidOperationException>(() => service.Execute(CommandKind.Deposit, "b", 5));
        Assert.Equal(10, service.Balance);
        log.Fail = false;
        Assert.Equal(Outcome.Applied, service.Execute(CommandKind.Deposit, "b", 5));
        Assert.Equal(15, service.Balance);
    }

    [Fact]
    public void A_new_service_over_the_same_journal_has_its_balance_and_knows_its_ids()
    {
        using var m1 = new LedgerMetrics("t");
        using var m2 = new LedgerMetrics("t");
        var log = new ListLog();
        var first = new LedgerService(log, m1);
        Assert.Equal(Outcome.Applied, first.Execute(CommandKind.Deposit, "a", 70));
        Assert.Equal(Outcome.Applied, first.Execute(CommandKind.Withdraw, "b", 20));
        var second = new LedgerService(log, m2);
        Assert.Equal(50, second.Balance);
        Assert.Equal(Outcome.Duplicate, second.Execute(CommandKind.Deposit, "a", 70));
        Assert.Equal(Outcome.Duplicate, second.Execute(CommandKind.Withdraw, "b", 20));
        Assert.Equal(50, second.Balance);
        Assert.Equal(2, log.Events.Count);
        Assert.Equal(Outcome.Applied, second.Execute(CommandKind.Deposit, "c", 5));
        Assert.Equal(55, new LedgerService(log, m1).Balance);
    }

    [Fact]
    public void The_journal_is_appended_before_the_state_advances()
    {
        using var metrics = new LedgerMetrics("t");
        var log = new ListLog();
        var service = new LedgerService(log, metrics);
        var seenAtAppend = -1L;
        log.OnAppend = _ => seenAtAppend = service.Balance;
        service.Execute(CommandKind.Deposit, "a", 10);
        Assert.Equal(0, seenAtAppend);
        Assert.Equal(10, service.Balance);
    }

    [Fact]
    public void Recovering_again_over_a_journal_that_grew_never_folds_onto_older_state()
    {
        using var metrics = new LedgerMetrics("t");
        var log = new ListLog(new LedgerEvent("a", CommandKind.Deposit, 70));
        var first = new LedgerService(log, metrics);
        first.Execute(CommandKind.Deposit, "b", 5);
        Assert.Equal(75, new LedgerService(log, metrics).Balance);
        Assert.Equal(75, new LedgerService(log, metrics).Balance);
        Assert.Equal(75, first.Balance);
    }

    public static TheoryData<string, LedgerEvent[], string, string[]> CorruptJournals => new()
    {
        { "an invalid event", [new("a", CommandKind.Deposit, 10), new("bad-id", CommandKind.Deposit, -4242)], "entry 1 (id bad-id)", ["4242"] },
        { "an unknown command kind", [new("k", (CommandKind)99, 8484)], "entry 0 (id k)", ["8484"] },
        { "a withdrawal the balance cannot cover", [new("a", CommandKind.Deposit, 5), new("w", CommandKind.Withdraw, 9191)], "entry 1 (id w)", ["9191"] },
        { "a duplicate id", [new("a", CommandKind.Deposit, 5), new("a", CommandKind.Deposit, 3131)], "entry 1 (id a)", ["3131"] },
        { "a null entry", [new("a", CommandKind.Deposit, 5), null!], "entry 1", ["(id"] },
        { "an id that is not a valid id", [new("has space\nx", CommandKind.Deposit, 6262)], "entry 0", ["has space", "6262"] },
    };

    [Theory]
    [MemberData(nameof(CorruptJournals))]
    public void A_journal_entry_the_rules_refuse_fails_recovery_naming_the_entry_and_never_an_amount(string why, LedgerEvent[] entries, string named, string[] never)
    {
        ArgumentNullException.ThrowIfNull(never);
        using var metrics = new LedgerMetrics("t");
        var failure = Assert.Throws<RecoveryException>(() => new LedgerService(new ListLog(entries), metrics));
        Assert.Contains(named, failure.Message, StringComparison.Ordinal);
        foreach (var secret in never)
        {
            Assert.DoesNotContain(secret, failure.Message, StringComparison.Ordinal);
        }

        Assert.NotEmpty(why);
    }

    [Fact]
    public void Every_command_is_counted_by_command_and_outcome()
    {
        var seen = new List<string>();
        using var metrics = new LedgerMetrics("t");
        using var listener = new MeterListener();
        listener.InstrumentPublished = (i, l) =>
        {
            if (i.Name == "svc_commands_total")
            {
                l.EnableMeasurementEvents(i);
            }
        };
        listener.SetMeasurementEventCallback<long>((_, v, tags, _) =>
            seen.Add(string.Join(',', tags.ToArray().Select(t => $"{t.Key}={t.Value}")) + $":{v}"));
        listener.Start();
        var service = new LedgerService(new ListLog(), metrics);
        service.Execute(CommandKind.Deposit, "a", 10);
        service.Execute(CommandKind.Withdraw, "b", 99);
        service.Execute(CommandKind.Deposit, "a", 10);
        service.Execute(CommandKind.Deposit, "", 1);
        Assert.Equal(
            ["command=deposit,outcome=applied:1", "command=withdraw,outcome=rejected:1", "command=deposit,outcome=duplicate:1", "command=deposit,outcome=invalid:1"],
            seen);
    }
}
