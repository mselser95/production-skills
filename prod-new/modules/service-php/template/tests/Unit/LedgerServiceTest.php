<?php

declare(strict_types=1);

// verifies: journal_before_state, single_writer

namespace App\Tests\Unit;

use App\Core\LedgerEvent;
use App\Orchestration\EventLog;
use App\Orchestration\LedgerService;
use App\Orchestration\Outcome;
use App\Orchestration\Telemetry;
use PHPUnit\Framework\TestCase;

final class LedgerServiceTest extends TestCase
{
    public function testAFailingJournalLeavesTheStateUnchanged(): void
    {
        $log = new class implements EventLog {
            public bool $fail = false;
            /** @var list<LedgerEvent> */
            public array $events = [];

            public function append(LedgerEvent $event): void
            {
                if ($this->fail) {
                    throw new \RuntimeException('disk full');
                }
                $this->events[] = $event;
            }

            public function all(): array
            {
                return $this->events;
            }
        };
        $service = new LedgerService($log, self::silent());
        self::assertSame(Outcome::Applied, $service->deposit('a', 10));
        $log->fail = true;
        try {
            $service->deposit('b', 5);
            self::fail('the append failure must surface');
        } catch (\RuntimeException) {
            self::assertSame(10, $service->balance());
        }
        $log->fail = false;
        self::assertSame(Outcome::Applied, $service->deposit('b', 5), 'the failed id was never admitted');
        self::assertSame(15, $service->balance());
    }

    public function testItRebuildsItsStateFromTheLogOnConstruction(): void
    {
        $log = new \App\Shell\MemoryEventLog();
        $first = new LedgerService($log, self::silent());
        $first->deposit('a', 70);
        $first->withdraw('b', 20);
        $second = new LedgerService($log, self::silent());
        self::assertSame(50, $second->balance());
        self::assertSame(Outcome::Duplicate, $second->deposit('a', 70));
        self::assertSame(50, $second->balance());
    }

    public function testOutcomesAreReportedToTelemetry(): void
    {
        $seen = [];
        $telemetry = new class ($seen) implements Telemetry {
            /** @param list<string> $seen */
            public function __construct(public array &$seen) {}

            public function span(string $name, array $attributes, \Closure $work): mixed
            {
                $this->seen[] = 'span:' . $name . json_encode($attributes, JSON_THROW_ON_ERROR);

                return $work->__invoke();
            }

            public function command(string $command, Outcome $outcome): void
            {
                $this->seen[] = $command . ':' . $outcome->value;
            }

            public function balance(int $minor): void
            {
                $this->seen[] = 'balance:' . $minor;
            }
        };
        $service = new LedgerService(new \App\Shell\MemoryEventLog(), $telemetry);
        $service->withdraw('a', 1);
        $service->deposit('b', 0);
        $service->deposit('c', 4);
        self::assertSame(['balance:0', 'span:svc.withdraw{"event_type":"withdraw"}', 'withdraw:rejected', 'span:svc.deposit{"event_type":"deposit"}', 'deposit:invalid', 'span:svc.deposit{"event_type":"deposit"}', 'balance:4', 'deposit:applied'], $seen);
    }

    private static function silent(): Telemetry
    {
        return new class implements Telemetry {
            public function span(string $name, array $attributes, \Closure $work): mixed
            {
                return $work->__invoke();
            }

            public function command(string $command, Outcome $outcome): void {}

            public function balance(int $minor): void {}
        };
    }
}
