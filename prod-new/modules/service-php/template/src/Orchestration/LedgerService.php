<?php

declare(strict_types=1);

namespace App\Orchestration;

use App\Core\Amount;
use App\Core\EventId;
use App\Core\InsufficientFunds;
use App\Core\InvalidInput;
use App\Core\Kind;
use App\Core\Ledger;
use App\Core\LedgerEvent;

/**
 * The single writer. Journal before state: an event reaches the log first, the in-memory ledger advances
 * only after the append returned, so a failing log leaves the state as it was. The state is rebuilt from the
 * log on construction.
 */
final class LedgerService
{
    private Ledger $ledger;

    public function __construct(private readonly EventLog $log, private readonly Telemetry $telemetry)
    {
        $ledger = Ledger::empty();
        foreach ($log->all() as $event) {
            $ledger = $ledger->apply($event);
        }
        $this->ledger = $ledger;
        $this->telemetry->balance($ledger->balance);
    }

    public function balance(): int
    {
        return $this->ledger->balance;
    }

    public function deposit(string $id, int $minor): Outcome
    {
        return $this->command(Kind::Deposit, $id, $minor);
    }

    public function withdraw(string $id, int $minor): Outcome
    {
        return $this->command(Kind::Withdraw, $id, $minor);
    }

    private function command(Kind $kind, string $id, int $minor): Outcome
    {
        $outcome = $this->telemetry->span(
            'svc.' . $kind->value,
            ['event_type' => $kind->value],
            fn(): Outcome => $this->decide($kind, $id, $minor),
        );
        $this->telemetry->command($kind->value, $outcome);

        return $outcome;
    }

    private function decide(Kind $kind, string $id, int $minor): Outcome
    {
        try {
            $event = new LedgerEvent(EventId::of($id), $kind, Amount::of($minor));
            if ($this->ledger->has($event->id)) {
                return Outcome::Duplicate;
            }
            $next = $this->ledger->apply($event);
        } catch (InsufficientFunds) {
            return Outcome::Rejected;
        } catch (InvalidInput) {
            return Outcome::Invalid;
        }
        $this->log->append($event);
        $this->ledger = $next;
        $this->telemetry->balance($next->balance);

        return Outcome::Applied;
    }
}
