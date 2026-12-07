<?php

declare(strict_types=1);

// verifies: no_overdraft, event_validity, amount_exactness

namespace App\Tests\Unit;

use App\Core\Amount;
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
}
