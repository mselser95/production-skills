<?php

declare(strict_types=1);

namespace App\Shell\Observability;

use Psr\Log\AbstractLogger;

/** PSR-3 logger writing one JSON object per line to a stream (stderr in production). */
final class JsonLogger extends AbstractLogger
{
    /** @param resource $stream */
    public function __construct(private $stream, private readonly string $revision) {}

    public function log($level, string|\Stringable $message, array $context = []): void
    {
        $line = json_encode(
            [
                'level' => \is_string($level) ? $level : 'info',
                'msg' => (string) $message,
                'revision' => $this->revision,
                ...array_filter($context, is_scalar(...)),
            ],
            JSON_UNESCAPED_SLASHES | JSON_INVALID_UTF8_SUBSTITUTE | JSON_PARTIAL_OUTPUT_ON_ERROR,
        );
        fwrite($this->stream, ($line === false ? '{"level":"error","msg":"log encoding failed"}' : $line) . "\n");
    }
}
