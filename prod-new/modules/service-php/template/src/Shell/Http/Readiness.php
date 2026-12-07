<?php

declare(strict_types=1);

namespace App\Shell\Http;

/** Readiness is a fact the worker sets: ready once built, not ready once it began to drain. */
final class Readiness
{
    private bool $draining = false;

    public function drain(): void
    {
        $this->draining = true;
    }

    public function isReady(): bool
    {
        return !$this->draining;
    }
}
