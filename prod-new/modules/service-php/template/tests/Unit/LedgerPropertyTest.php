<?php

declare(strict_types=1);

// verifies: conservation, idempotency, recovery_rebuild_from_log

namespace App\Tests\Unit;

use App\Core\Amount;
use App\Core\EventId;
use App\Core\InsufficientFunds;
use App\Core\Kind;
use App\Core\Ledger;
use App\Core\LedgerEvent;
use Eris\Generators;
use Eris\TestTrait;
use PHPUnit\Framework\TestCase;

final class LedgerPropertyTest extends TestCase
{
    use TestTrait;

    /**
     * @param array<mixed> $steps
     *
     * @return list<LedgerEvent>
     */
    private static function events(array $steps): array
    {
        $events = [];
        foreach (array_values($steps) as $i => $step) {
            self::assertIsArray($step);
            [$k, $amount] = $step;
            self::assertIsInt($k);
            self::assertIsInt($amount);
            $events[] = new LedgerEvent(EventId::of('e' . $i), $k === 0 ? Kind::Deposit : Kind::Withdraw, Amount::of($amount));
        }

        return $events;
    }

    private static function runs(): int
    {
        $n = getenv('PROP_RUNS');

        return $n !== false && ctype_digit($n) && (int) $n > 0 ? (int) $n : 100;
    }

    /** @return \Eris\Generator\SequenceGenerator<list<int>> */
    private static function steps(): \Eris\Generator\SequenceGenerator
    {
        return Generators::seq(Generators::tuple(Generators::choose(0, 1), Generators::choose(1, 10_000)));
    }

    public function testAnySequenceConservesAndNeverGoesNegative(): void
    {
        $this->limitTo(self::runs())->forAll(self::steps())->then(function (array $steps): void {
            $ledger = Ledger::empty();
            $expected = 0;
            foreach (self::events($steps) as $event) {
                try {
                    $ledger = $ledger->apply($event);
                    $expected += $event->kind === Kind::Deposit ? $event->amount->minor : -$event->amount->minor;
                } catch (InsufficientFunds) {
                    self::assertGreaterThan($ledger->balance, $event->amount->minor);
                }
                self::assertGreaterThanOrEqual(0, $ledger->balance);
                self::assertSame($expected, $ledger->balance);
            }
        });
    }

    public function testReapplyingAnAdmittedEventChangesNothing(): void
    {
        $this->limitTo(self::runs())->forAll(self::steps())->then(function (array $steps): void {
            $ledger = Ledger::empty();
            foreach (self::events($steps) as $event) {
                try {
                    $ledger = $ledger->apply($event);
                } catch (InsufficientFunds) {
                    continue;
                }
                $again = $ledger->apply($event);
                self::assertSame($ledger->balance, $again->balance);
                self::assertTrue($again->has($event->id));
            }
        });
    }

    public function testReplayingTheAdmittedLogRebuildsTheState(): void
    {
        $this->limitTo(self::runs())->forAll(self::steps())->then(function (array $steps): void {
            $ledger = Ledger::empty();
            $admitted = [];
            foreach (self::events($steps) as $event) {
                try {
                    $ledger = $ledger->apply($event);
                    $admitted[] = $event;
                } catch (InsufficientFunds) {
                }
            }
            $rebuilt = Ledger::empty();
            foreach ($admitted as $event) {
                $rebuilt = $rebuilt->apply($event);
            }
            self::assertSame($ledger->balance, $rebuilt->balance);
        });
    }
}
