<?php

declare(strict_types=1);

namespace App\Shell\Http;

/**
 * Readiness is observed on every request: not ready once drain() was called OR the drain file exists. The worker cannot
 * react to SIGTERM itself, so the operator's pre-stop hook creates the file (`touch $APP_DRAIN_FILE`), waits for the
 * load balancer to notice the 503, then stops the container.
 */
final class Readiness
{
    private bool $draining = false;

    public function __construct(private readonly string $drainFile) {}

    public function drain(): void
    {
        $this->draining = true;
    }

    public function isReady(): bool
    {
        return !$this->draining && !is_file($this->drainFile);
    }
}
