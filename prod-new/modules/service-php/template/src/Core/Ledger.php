<?php

declare(strict_types=1);

namespace App\Core;

/**
 * The balance of one account, rebuilt from its events. Immutable: apply() returns the next ledger and
 * throws, leaving this one as it was. An event id is admitted once; applying it again changes nothing.
 */
final readonly class Ledger
{
    public const int MAX_BALANCE = 1_000_000_000_000_000;

    /** @param array<string, true> $seen */
    private function __construct(public int $balance, private array $seen) {}

    public static function empty(): self
    {
        return new self(0, []);
    }

    public function has(EventId $id): bool
    {
        return isset($this->seen[$id->value]);
    }

    public function apply(LedgerEvent $event): self
    {
        if ($this->has($event->id)) {
            return $this;
        }

        $next = match ($event->kind) {
            Kind::Deposit => $this->balance + $event->amount->minor,
            Kind::Withdraw => $this->balance - $event->amount->minor,
        };
        if ($next < 0) {
            throw new InsufficientFunds('the withdrawal exceeds the balance');
        }
        if ($next > self::MAX_BALANCE) {
            throw new InvalidInput('the balance would exceed ' . self::MAX_BALANCE . ' minor units');
        }

        return new self($next, [...$this->seen, $event->id->value => true]);
    }
}
