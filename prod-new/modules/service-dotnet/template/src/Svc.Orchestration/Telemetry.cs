using System.Diagnostics;

namespace Svc.Orchestration;

/// <summary>Names every signal the service emits; observability/*.yaml declares the same set.</summary>
public static class Telemetry
{
    public const string Name = "Svc";

    public static ActivitySource Source { get; } = new(Name);
}
