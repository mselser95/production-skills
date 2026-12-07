<?php

declare(strict_types=1);

namespace App\Core;

/** A strictly positive amount in minor units (integer by construction, no floats anywhere). */
final readonly class Amount
{
    public const int MAX = 1_000_000_000_000_000;

    private function __construct(public int $minor) {}

    public static function of(int $minor): self
    {
        if ($minor < 1 || $minor > self::MAX) {
            throw new InvalidInput('amount must be between 1 and ' . self::MAX . ' minor units');
        }

        return new self($minor);
    }
}
