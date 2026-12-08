namespace Svc.Core;

/// <summary>A rebuilt state, or the fault that made rebuilding impossible; exactly one of the two is set.</summary>
public readonly record struct Recovery(LedgerState? State, RecoveryFault? Fault);
