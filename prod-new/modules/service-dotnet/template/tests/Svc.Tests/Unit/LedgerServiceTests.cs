// verifies: units_ledger/journal_before_state, units_ledger/single_writer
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

        public IReadOnlyList<LedgerEvent> Load() => [.. _events];

        public void Append(LedgerEvent ev)
        {
            if (Fail)
            {
                throw new InvalidOperationException("journal down");
            }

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
