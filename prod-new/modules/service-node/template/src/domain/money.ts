// Money as integer minor units (bigint). No float, no division: parsing is integer-only.
// There is one upper bound, MAX_MINOR. The Amount constructor enforces it and so does every
// arithmetic result, so every reachable amount (and balance, which is an Amount) formats to at
// most 15 whole digits and parses back to itself. Client text is never rounded: more fraction
// digits than EXPONENT is refused.
import { AmountLimitExceeded, InsufficientFunds, InvalidAmount } from "./errors.ts";

/** Digits after the decimal point: 1 unit = 10**EXPONENT minor units. */
export const EXPONENT = 2;
const SCALE = 100n;
/** The upper bound of any amount and any balance: 999999999999999.99 at EXPONENT 2. */
export const MAX_MINOR = 99999999999999999n;

const AMOUNT = /^([0-9]{1,15})(?:\.([0-9]{1,2}))?$/;

export class Amount {
  readonly minor: bigint;

  constructor(minor: bigint) {
    if (typeof minor !== "bigint" || minor < 0n) {
      throw new InvalidAmount("an amount is a non-negative integer of minor units");
    }
    if (minor > MAX_MINOR) {
      throw new AmountLimitExceeded("the amount exceeds the upper bound");
    }
    this.minor = minor;
  }

  /** Parse a plain decimal string ("12", "12.34"). Extra fraction digits are refused, never rounded. */
  static parse(text: unknown): Amount {
    const match = typeof text === "string" ? AMOUNT.exec(text) : null;
    if (match?.[1] === undefined) {
      throw new InvalidAmount("an amount is a plain decimal string such as 12.34");
    }
    const fraction = (match[2] ?? "").padEnd(EXPONENT, "0");
    return new Amount(BigInt(match[1]) * SCALE + BigInt(fraction));
  }

  /** Render as a decimal string with exactly EXPONENT fraction digits. */
  format(): string {
    const whole = this.minor / SCALE;
    const fraction = this.minor % SCALE;
    return `${whole.toString()}.${fraction.toString().padStart(EXPONENT, "0")}`;
  }

  /** Add, or throw AmountLimitExceeded if the result would pass MAX_MINOR. */
  plus(other: Amount): Amount {
    const total = this.minor + other.minor;
    if (total > MAX_MINOR) {
      throw new AmountLimitExceeded("the result exceeds the upper bound");
    }
    return new Amount(total);
  }

  /** Subtract, or throw InsufficientFunds if the result would be negative. */
  minus(other: Amount): Amount {
    if (other.minor > this.minor) {
      throw new InsufficientFunds("the amount exceeds the balance");
    }
    return new Amount(this.minor - other.minor);
  }
}
