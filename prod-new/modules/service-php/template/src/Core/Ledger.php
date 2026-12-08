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

    /**
     * Rebuild the ledger from the journal. Only admitted events are journalled and the admitted-id set is unbounded, so every
     * entry must apply: the first one that is not an event, repeats an id, or that the rules refuse is corruption and fails
     * the whole recovery. No partial ledger is returned.
     *
     * @param iterable<mixed> $entries
     */
    public static function recover(iterable $entries): self
    {
        $ledger = self::empty();
        $index = 0;
        foreach ($entries as $entry) {
            if (!$entry instanceof LedgerEvent) {
                throw CorruptJournal::at($index, null, 'is not a ledger event');
            }
            if ($ledger->has($entry->id)) {
                throw CorruptJournal::at($index, $entry->id, 'repeats an id already admitted');
            }
            try {
                $ledger = $ledger->apply($entry);
            } catch (InsufficientFunds $e) {
                throw CorruptJournal::at($index, $entry->id, 'withdraws more than the balance holds', $e);
            } catch (InvalidInput $e) {
                throw CorruptJournal::at($index, $entry->id, 'is refused by the rules', $e);
            }
            ++$index;
        }

        return $ledger;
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
