<?php

declare(strict_types=1);

namespace App\Core;

/** One admitted command, the unit of the journal. */
final readonly class LedgerEvent
{
    public function __construct(
        public EventId $id,
        public Kind $kind,
        public Amount $amount,
    ) {}
}
