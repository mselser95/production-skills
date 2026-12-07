<?php

declare(strict_types=1);

namespace App\Orchestration;

/** Port: tracing and the service's own metrics. The shell supplies the OpenTelemetry adapter. */
interface Telemetry
{
    /**
     * Run $work inside a span named $name.
     *
     * @template T
     *
     * @param non-empty-string                 $name
     * @param array<non-empty-string, string> $attributes
     * @param callable(): T         $work
     *
     * @return T
     */
    public function span(string $name, array $attributes, callable $work): mixed;

    public function command(string $command, Outcome $outcome): void;

    public function balance(int $minor): void;
}
