using System.Diagnostics.Metrics;

namespace Svc.Orchestration;

public sealed class LedgerMetrics : IDisposable
{
    private readonly Meter _meter = new(Telemetry.Name);
    private readonly Counter<long> _commands;
    private Func<long> _balance = static () => 0;

    public Meter Meter => _meter;

    public LedgerMetrics(string revision)
    {
        _commands = _meter.CreateCounter<long>("svc_commands_total", description: "Ledger commands by command and outcome.");
        _meter.CreateObservableGauge("svc_ledger_balance_minor", () => _balance(), description: "The ledger balance in minor units.");
        _meter.CreateObservableGauge(
            "svc_build_info",
            () => new Measurement<long>(1, new KeyValuePair<string, object?>("revision", revision)),
            description: "Build info; the value is always 1.");
    }

    public void BindBalance(Func<long> balance) => _balance = balance;

    public void Command(string command, string outcome) =>
        _commands.Add(
            1,
            new KeyValuePair<string, object?>("command", command),
            new KeyValuePair<string, object?>("outcome", outcome));

    public void Dispose() => _meter.Dispose();
}
