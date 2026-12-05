// verifies: units_ledger/amount_exactness
import { describe, expect, it } from "vitest";

import { AmountLimitExceeded, InsufficientFunds, InvalidAmount } from "../../src/domain/errors.ts";
import { Amount, MAX_MINOR } from "../../src/domain/money.ts";

describe("Amount", () => {
  it("parses plain decimals into minor units", () => {
    expect(Amount.parse("12").minor).toBe(1200n);
    expect(Amount.parse("12.3").minor).toBe(1230n);
    expect(Amount.parse("0.05").minor).toBe(5n);
  });

  it.each([
    "",
    "-1",
    "+1",
    "1e3",
    "1,5",
    "1.234",
    ".5",
    "5.",
    " 1",
    "1 ",
    "1\n",
    "0x10",
    "١٢",
    "NaN",
  ])("refuses %j instead of rounding or guessing", (text) => {
    expect(() => Amount.parse(text)).toThrow(InvalidAmount);
  });

  it("refuses a non-string", () => {
    expect(() => Amount.parse(12)).toThrow(InvalidAmount);
  });

  it("formats with exactly two fraction digits", () => {
    expect(new Amount(5n).format()).toBe("0.05");
    expect(new Amount(MAX_MINOR).format()).toBe("999999999999999.99");
  });

  it("holds the one upper bound in the constructor and in arithmetic", () => {
    expect(() => new Amount(MAX_MINOR + 1n)).toThrow(AmountLimitExceeded);
    expect(() => new Amount(MAX_MINOR).plus(new Amount(1n))).toThrow(AmountLimitExceeded);
    expect(() => new Amount(1n).minus(new Amount(2n))).toThrow(InsufficientFunds);
    expect(() => new Amount(-1n)).toThrow(InvalidAmount);
  });
});
