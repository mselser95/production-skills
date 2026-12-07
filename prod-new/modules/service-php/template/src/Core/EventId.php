<?php

declare(strict_types=1);

namespace App\Core;

/** The idempotency key of one command: 1 to 64 characters of [A-Za-z0-9._-]. */
final readonly class EventId
{
    private function __construct(public string $value) {}

    public static function of(string $value): self
    {
        if (1 !== preg_match('/\A[A-Za-z0-9._-]{1,64}\z/', $value)) {
            throw new InvalidInput('event id must be 1 to 64 characters of [A-Za-z0-9._-]');
        }

        return new self($value);
    }
}
