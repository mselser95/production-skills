using System.Diagnostics.Metrics;

namespace Svc.Orchestration;

public sealed class LedgerMetrics : IDisposable
{
    private readonly Meter _meter = new(Telemetry.Name);
    private readonly Counter<long> _commands;
    private Func<long> _balance = static () => 0;

    public LedgerMetrics(string revision)
    {
        _commands = _meter.CreateCounter<long>("svc_commands_total");
        _meter.CreateObservableGauge("svc_ledger_balance_minor", () => _balance());
        _meter.CreateObservableGauge(
            "svc_build_info",
            () => new Measurement<long>(1, new KeyValuePair<string, object?>("revision", revision)));
    }

    public void BindBalance(Func<long> balance) => _balance = balance;

    public void Command(string command, string outcome) =>
        _commands.Add(
            1,
            new KeyValuePair<string, object?>("command", command),
            new KeyValuePair<string, object?>("outcome", outcome));

    public void Dispose() => _meter.Dispose();
}
