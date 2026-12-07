<?php

declare(strict_types=1);

namespace App\Shell;

use App\Core\LedgerEvent;
use App\Orchestration\EventLog;

/**
 * Process-lifetime journal. A real service replaces this adapter with a durable one behind the same port;
 * production.yaml says so (durability: none).
 */
final class MemoryEventLog implements EventLog
{
    /** @var list<LedgerEvent> */
    private array $events = [];

    public function append(LedgerEvent $event): void
    {
        $this->events[] = $event;
    }

    public function all(): array
    {
        return $this->events;
    }
}
