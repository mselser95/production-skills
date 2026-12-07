namespace Svc.Core;

public sealed record LedgerEvent(string Id, CommandKind Kind, long Amount);
