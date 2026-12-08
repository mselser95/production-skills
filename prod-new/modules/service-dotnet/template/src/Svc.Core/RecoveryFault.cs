namespace Svc.Core;

/// <summary>The first journal entry the rules refuse. <c>Id</c> is null when the entry's id is not a valid id (never echoed).</summary>
public readonly record struct RecoveryFault(int Index, string? Id, Outcome Outcome);
