<?php

declare(strict_types=1);

namespace App\Core;

/**
 * The journal holds an entry the rules refuse, so the state cannot be rebuilt. Only admitted events are ever journalled,
 * so a refused one is corruption, never something to skip. The message names the entry index and its id, never an amount.
 */
final class CorruptJournal extends \RuntimeException
{
    public static function at(int $index, ?EventId $id, string $why, ?\Throwable $previous = null): self
    {
        return new self(
            'journal is corrupt: entry ' . $index . ($id === null ? '' : ' (id ' . $id->value . ')') . ' ' . $why
                . '; refusing to serve a partial ledger',
            0,
            $previous,
        );
    }
}
