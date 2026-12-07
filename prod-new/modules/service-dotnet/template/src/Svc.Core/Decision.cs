namespace Svc.Core;

public readonly record struct Decision(LedgerState State, Outcome Outcome);
