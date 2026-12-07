using System.Collections.Immutable;

namespace Svc.Core;

public sealed record LedgerState(long Balance, ImmutableHashSet<string> Seen)
{
    public static LedgerState Empty { get; } = new(0, ImmutableHashSet<string>.Empty);
}
