<?php

declare(strict_types=1);

namespace App\Tests\Support;

use App\Shell\Config;
use App\Shell\Service;
use Nyholm\Psr7\ServerRequest;
use OpenTelemetry\SDK\Trace\SpanExporter\InMemoryExporter;
use Psr\Http\Message\ResponseInterface;

final class Harness
{
    public const string TOKEN = 'test-token-0123456789';

    public readonly Service $service;
    public readonly string $drainFile;
    public readonly InMemoryExporter $spans;
    /** @var resource */
    private $logStream;

    /** @param array<string, string> $env */
    public function __construct(array $env = [])
    {
        $this->spans = new InMemoryExporter();
        $this->drainFile = sys_get_temp_dir() . '/svc-drain-' . bin2hex(random_bytes(6));
        $stream = fopen('php://memory', 'w+b');
        \assert($stream !== false);
        $this->logStream = $stream;
        $this->service = Service::build(
            Config::fromArray($env + ['APP_AUTH_TOKEN' => self::TOKEN, 'APP_REVISION' => 'test', 'APP_DRAIN_FILE' => $this->drainFile]),
            new \App\Shell\Observability\JsonLogger($stream, 'test'),
            $this->spans,
        );
    }

    /** @param array<string, string> $headers */
    public function send(string $method, string $path, string $body = '', array $headers = []): ResponseInterface
    {
        return $this->service->handler->handle(new ServerRequest($method, $path, $headers, $body));
    }

    /** @return array<string, string> */
    public static function auth(): array
    {
        return ['Authorization' => 'Bearer ' . self::TOKEN, 'Content-Type' => 'application/json'];
    }

    /** @return array<string, string> exported span name => trace id */
    public function spanTraces(): array
    {
        $out = [];
        foreach ($this->spans->getSpans() as $span) {
            \assert($span instanceof \OpenTelemetry\SDK\Trace\ImmutableSpan);
            $out[$span->getName()] = $span->getTraceId();
        }

        return $out;
    }

    public function logs(): string
    {
        rewind($this->logStream);

        return (string) stream_get_contents($this->logStream);
    }
}
