<?php

declare(strict_types=1);

namespace App\Shell;

use App\Orchestration\EventLog;
use App\Orchestration\LedgerService;
use App\Shell\Http\ErrorBoundary;
use App\Shell\Http\Hardening;
use App\Shell\Http\Observe;
use App\Shell\Http\Pipeline;
use App\Shell\Http\Readiness;
use App\Shell\Http\Router;
use App\Shell\Observability\OtelTelemetry;
use OpenTelemetry\SDK\Trace\SpanExporterInterface;
use Psr\Http\Server\RequestHandlerInterface;
use Psr\Log\LoggerInterface;

/** The composition root: the only place the layers are wired to each other. */
final readonly class Service
{
    private function __construct(public RequestHandlerInterface $handler, public Readiness $readiness) {}

    public static function build(Config $config, LoggerInterface $logger, SpanExporterInterface $spans, ?EventLog $log = null): self
    {
        $telemetry = new OtelTelemetry($spans, $config->revision);
        $readiness = new Readiness($config->drainFile);
        $router = new Router(new LedgerService($log ?? new MemoryEventLog(), $telemetry), $telemetry, $readiness, $config->authToken);
        $handler = new Pipeline(
            [new Observe($telemetry), new ErrorBoundary($logger), new Hardening($config->maxBodyBytes)],
            $router,
        );
        $logger->info('service built');

        return new self($handler, $readiness);
    }
}
