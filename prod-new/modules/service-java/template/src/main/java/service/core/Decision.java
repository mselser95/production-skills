package service.core;

/**
 * The outcome of deciding an event and the ledger that results (the same ledger unless APPLIED).
 */
public record Decision(Outcome outcome, Ledger next) {}
