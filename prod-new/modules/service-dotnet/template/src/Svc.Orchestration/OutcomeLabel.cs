using Svc.Core;

namespace Svc.Orchestration;

/// <summary>The one spelling of an outcome on every wire: metrics labels and HTTP bodies.</summary>
public static class OutcomeLabel
{
    public static string Of(Outcome outcome) => outcome switch
    {
        Outcome.Applied => "applied",
        Outcome.Duplicate => "duplicate",
        Outcome.Rejected => "rejected",
        Outcome.Invalid => "invalid",
        _ => throw new ArgumentOutOfRangeException(nameof(outcome)),
    };
}
