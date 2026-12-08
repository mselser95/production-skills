<?php

declare(strict_types=1);

// verifies: no_overdraft, event_validity, amount_exactness, recovery_rebuild_from_log

namespace App\Tests\Unit;

use App\Core\Amount;
use App\Core\CorruptJournal;
use App\Core\EventId;
use App\Core\InsufficientFunds;
use App\Core\InvalidInput;
use App\Core\Kind;
use App\Core\Ledger;
use App\Core\LedgerEvent;
use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;

final class LedgerTest extends TestCase
{
    private static function event(string $id, Kind $kind, int $minor): LedgerEvent
    {
        return new LedgerEvent(EventId::of($id), $kind, Amount::of($minor));
    }

    private static function deposit(string $id, int $minor): LedgerEvent
    {
        return self::event($id, Kind::Deposit, $minor);
    }

    public function testAnUncoveredWithdrawalRaisesAndLeavesTheStateAlone(): void
    {
        $ledger = Ledger::empty()->apply(self::event('a', Kind::Deposit, 100));
        try {
            $ledger->apply(self::event('b', Kind::Withdraw, 101));
            self::fail('expected InsufficientFunds');
        } catch (InsufficientFunds $e) {
            self::assertSame('the withdrawal exceeds the balance', $e->getMessage());
            self::assertSame(100, $ledger->balance);
        }
        self::assertSame(0, $ledger->apply(self::event('c', Kind::Withdraw, 100))->balance);
    }

    public function testTheBalanceCeilingIsEnforcedExactly(): void
    {
        $ledger = Ledger::empty()->apply(self::event('a', Kind::Deposit, Ledger::MAX_BALANCE));
        self::assertSame(Ledger::MAX_BALANCE, $ledger->balance);
        $this->expectException(InvalidInput::class);
        $this->expectExceptionMessage('the balance would exceed 1000000000000000 minor units');
        $ledger->apply(self::event('b', Kind::Deposit, 1));
    }

    /** @return iterable<string, array{int}> */
    public static function badAmounts(): iterable
    {
        yield 'zero' => [0];
        yield 'negative' => [-1];
        yield 'above the cap' => [Amount::MAX + 1];
    }

    #[DataProvider('badAmounts')]
    public function testAnAmountNeedsToBePositiveAndBounded(int $minor): void
    {
        $this->expectException(InvalidInput::class);
        $this->expectExceptionMessage('amount must be between 1 and 1000000000000000 minor units');
        Amount::of($minor);
    }

    public function testTheAmountBoundsThemselvesAreValid(): void
    {
        self::assertSame(1, Amount::of(1)->minor);
        self::assertSame(Amount::MAX, Amount::of(Amount::MAX)->minor);
    }

    /** @return iterable<string, array{string}> */
    public static function badIds(): iterable
    {
        yield 'empty' => [''];
        yield 'space' => ['a b'];
        yield 'newline suffix' => ["abc\n"];
        yield 'too long' => [str_repeat('a', 65)];
    }

    #[DataProvider('badIds')]
    public function testAnEventIdNeedsToBeBoundedAndNonEmpty(string $id): void
    {
        $this->expectException(InvalidInput::class);
        $this->expectExceptionMessage('event id must be 1 to 64 characters of [A-Za-z0-9._-]');
        EventId::of($id);
    }

    public function testTheLongestValidIdIsAccepted(): void
    {
        self::assertSame(str_repeat('a', 64), EventId::of(str_repeat('a', 64))->value);
    }

    /** @return iterable<string, array{list<mixed>, string, list<string>}> entries, what the message names, what it must never show */
    public static function corruptJournals(): iterable
    {
        yield 'a withdrawal the balance cannot cover' => [[self::deposit('a', 5), self::event('w', Kind::Withdraw, 9191)], 'entry 1 (id w)', ['9191']];
        yield 'a deposit past the ceiling' => [[self::deposit('a', Ledger::MAX_BALANCE), self::deposit('c', 7373)], 'entry 1 (id c)', ['7373']];
        yield 'a duplicate id' => [[self::deposit('a', 5), self::deposit('a', 3131)], 'entry 1 (id a)', ['3131']];
        yield 'a duplicate id after applied entries' => [[self::deposit('a', 5), self::deposit('b', 5), self::deposit('c', 5), self::deposit('b', 4242)], 'entry 3 (id b)', ['4242']];
        yield 'null' => [[self::deposit('a', 5), null], 'entry 1 ', []];
        yield 'a string' => [['not-an-event'], 'entry 0 ', ['not-an-event']];
        yield 'an array shaped like an event' => [[['id' => 'x', 'kind' => 'deposit', 'amount' => 6262]], 'entry 0 ', ['6262']];
        yield 'an object of another class' => [[Kind::Deposit], 'entry 0 ', ['Deposit']];
    }

    /**
     * @param list<mixed> $entries
     * @param list<string> $never
     */
    #[DataProvider('corruptJournals')]
    public function testAJournalEntryTheRulesRefuseFailsRecoveryNamingTheEntryAndNeverAnAmount(array $entries, string $named, array $never): void
    {
        try {
            Ledger::recover($entries);
            self::fail('expected CorruptJournal');
        } catch (CorruptJournal $e) {
            self::assertStringContainsString($named, $e->getMessage());
            self::assertStringContainsString('refusing to serve a partial ledger', $e->getMessage());
            foreach ($never as $secret) {
                self::assertStringNotContainsString($secret, $e->getMessage());
            }
        }
    }

    public function testRecoveryOverAnAdmittedJournalRebuildsTheBalanceAndTheIds(): void
    {
        $ledger = Ledger::recover([
            self::event('a', Kind::Deposit, 70),
            self::event('b', Kind::Withdraw, 20),
            self::event('c', Kind::Withdraw, 50),
        ]);
        self::assertSame(0, $ledger->balance);
        self::assertTrue($ledger->has(EventId::of('a')));
        self::assertTrue($ledger->has(EventId::of('c')));
        self::assertFalse($ledger->has(EventId::of('d')));
        self::assertSame(0, Ledger::recover([])->balance);
    }
}
