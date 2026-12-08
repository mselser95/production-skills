<?php

declare(strict_types=1);

// verifies: journal_before_state, single_writer, recovery_rebuild_from_log

namespace App\Tests\Unit;

use App\Core\Amount;
use App\Core\CorruptJournal;
use App\Core\EventId;
use App\Core\Kind;
use App\Core\LedgerEvent;
use App\Orchestration\EventLog;
use App\Orchestration\LedgerService;
use App\Orchestration\Outcome;
use App\Orchestration\Telemetry;
use App\Shell\Config;
use App\Shell\Observability\JsonLogger;
use App\Shell\Service;
use OpenTelemetry\SDK\Trace\SpanExporter\InMemoryExporter;
use PHPUnit\Framework\Attributes\DataProvider;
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

    public function testANewServiceOverTheSameJournalHasItsBalanceAndTreatsEarlierIdsAsDuplicates(): void
    {
        $log = new \App\Shell\MemoryEventLog();
        $first = new LedgerService($log, self::silent());
        self::assertSame(Outcome::Applied, $first->deposit('a', 70));
        self::assertSame(Outcome::Applied, $first->withdraw('b', 20));
        $second = new LedgerService($log, self::silent());
        self::assertSame(50, $second->balance());
        self::assertSame(Outcome::Duplicate, $second->deposit('a', 70));
        self::assertSame(Outcome::Duplicate, $second->withdraw('b', 20));
        self::assertSame(50, $second->balance());
        self::assertCount(2, $log->all());
        self::assertSame(Outcome::Applied, $second->deposit('c', 5));
        self::assertSame(55, (new LedgerService($log, self::silent()))->balance());
    }

    public function testTheJournalIsAppendedBeforeTheStateAdvances(): void
    {
        $log = new class implements EventLog {
            public ?LedgerService $service = null;
            public ?int $balanceAtAppend = null;

            public function append(LedgerEvent $event): void
            {
                $this->balanceAtAppend = $this->service?->balance();
            }

            public function all(): array
            {
                return [];
            }
        };
        $service = new LedgerService($log, self::silent());
        $log->service = $service;
        self::assertSame(Outcome::Applied, $service->deposit('a', 10));
        self::assertSame(0, $log->balanceAtAppend, 'the append ran while the state was still the old one');
        self::assertSame(10, $service->balance());
    }

    /** @return iterable<string, array{list<mixed>, string}> */
    public static function corruptJournals(): iterable
    {
        yield 'a withdrawal the balance cannot cover' => [[self::deposit('a', 5), new LedgerEvent(EventId::of('w'), Kind::Withdraw, Amount::of(9191))], 'entry 1 (id w)'];
        yield 'a duplicate id' => [[self::deposit('a', 5), self::deposit('a', 3131)], 'entry 1 (id a)'];
        yield 'null' => [[self::deposit('a', 5), null], 'entry 1 '];
        yield 'a wrong type' => [['x'], 'entry 0 '];
    }

    /** @param list<mixed> $entries */
    #[DataProvider('corruptJournals')]
    public function testACorruptJournalFailsConstructionAndNoPartialLedgerIsServed(array $entries, string $named): void
    {
        $balances = [];
        $telemetry = new class ($balances) implements Telemetry {
            /** @param list<int> $seen */
            public function __construct(public array &$seen) {}

            public function span(string $name, array $attributes, \Closure $work): mixed
            {
                return $work->__invoke();
            }

            public function command(string $command, Outcome $outcome): void {}

            public function balance(int $minor): void
            {
                $this->seen[] = $minor;
            }
        };
        try {
            new LedgerService(self::logOf($entries), $telemetry);
            self::fail('expected CorruptJournal');
        } catch (CorruptJournal $e) {
            self::assertStringContainsString($named, $e->getMessage());
            self::assertStringNotContainsString('9191', $e->getMessage());
            self::assertStringNotContainsString('3131', $e->getMessage());
        }
        self::assertSame([], $balances, 'a failed recovery publishes no balance');
    }

    /** @param list<mixed> $entries */
    #[DataProvider('corruptJournals')]
    public function testTheCompositionRootRefusesToBuildOverACorruptJournal(array $entries, string $named): void
    {
        $stream = fopen('php://memory', 'w+b');
        self::assertNotFalse($stream);
        $this->expectException(CorruptJournal::class);
        $this->expectExceptionMessage($named);
        Service::build(
            Config::fromArray(['APP_AUTH_TOKEN' => 'test-token-0123456789']),
            new JsonLogger($stream, 'test'),
            new InMemoryExporter(),
            self::logOf($entries),
        );
    }

    private static function deposit(string $id, int $minor): LedgerEvent
    {
        return new LedgerEvent(EventId::of($id), Kind::Deposit, Amount::of($minor));
    }

    /** @param list<mixed> $entries */
    private static function logOf(array $entries): EventLog
    {
        return new class ($entries) implements EventLog {
            /** @param list<mixed> $entries */
            public function __construct(private readonly array $entries) {}

            public function append(LedgerEvent $event): void {}

            public function all(): array
            {
                // The port promises LedgerEvents; an adapter that decodes a damaged row breaks that promise, which is the case under test.
                /** @var list<LedgerEvent> $entries */
                $entries = $this->entries;

                return $entries;
            }
        };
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
