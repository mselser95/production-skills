<?php

declare(strict_types=1);

namespace App\Orchestration;

use App\Core\LedgerEvent;

/** Port: the durable journal. Appending must be atomic: it either holds the event or throws. */
interface EventLog
{
    public function append(LedgerEvent $event): void;

    /** @return list<LedgerEvent> in admission order */
    public function all(): array;
}
