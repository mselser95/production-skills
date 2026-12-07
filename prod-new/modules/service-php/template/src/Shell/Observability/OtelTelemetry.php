<?php

declare(strict_types=1);

namespace App\Shell\Observability;

use App\Orchestration\Outcome;
use App\Orchestration\Telemetry;
use OpenTelemetry\API\Metrics\CounterInterface;
use OpenTelemetry\API\Metrics\GaugeInterface;
use OpenTelemetry\API\Trace\SpanKind;
use OpenTelemetry\API\Trace\StatusCode;
use OpenTelemetry\API\Trace\TracerInterface;
use OpenTelemetry\SDK\Metrics\Data\Gauge;
use OpenTelemetry\SDK\Metrics\Data\Sum;
use OpenTelemetry\SDK\Metrics\MeterProvider;
use OpenTelemetry\SDK\Metrics\MetricExporter\InMemoryExporter as MetricStore;
use OpenTelemetry\SDK\Metrics\MetricReader\ExportingReader;
use OpenTelemetry\SDK\Metrics\TemporalityPreference;
use OpenTelemetry\SDK\Trace\SpanExporterInterface;
use OpenTelemetry\SDK\Trace\SpanProcessor\SimpleSpanProcessor;
use OpenTelemetry\SDK\Trace\TracerProvider;

/**
 * OpenTelemetry SDK adapter: spans go to the injected exporter (no network exporter is wired, see README),
 * metrics are aggregated in this worker's memory and rendered as Prometheus text by metricsText().
 */
final class OtelTelemetry implements Telemetry
{
    private readonly TracerInterface $tracer;
    private readonly ExportingReader $reader;
    private readonly MetricStore $store;
    private readonly CounterInterface $commands;
    private readonly CounterInterface $requests;
    private readonly GaugeInterface $balance;

    public function __construct(SpanExporterInterface $spans, string $revision)
    {
        $this->tracer = (new TracerProvider(new SimpleSpanProcessor($spans)))->getTracer('app');
        $this->store = new MetricStore(new \ArrayObject(), TemporalityPreference::cumulative());
        $this->reader = new ExportingReader($this->store);
        $meter = MeterProvider::builder()->addReader($this->reader)->build()->getMeter('app');
        $this->commands = $meter->createCounter('svc_commands_total');
        $this->requests = $meter->createCounter('svc_http_requests_total');
        $this->balance = $meter->createGauge('svc_ledger_balance_minor');
        $meter->createGauge('svc_build_info')->record(1, ['revision' => $revision]);
    }

    public function tracer(): TracerInterface
    {
        return $this->tracer;
    }

    public function span(string $name, array $attributes, \Closure $work): mixed
    {
        $span = $this->tracer->spanBuilder($name)->setSpanKind(SpanKind::KIND_INTERNAL)->startSpan();
        $span->setAttributes($attributes);
        $scope = $span->activate();
        try {
            return $work();
        } catch (\Throwable $e) {
            $span->setStatus(StatusCode::STATUS_ERROR);
            throw $e;
        } finally {
            $scope->detach();
            $span->end();
        }
    }

    public function command(string $command, Outcome $outcome): void
    {
        $this->commands->add(1, ['command' => $command, 'outcome' => $outcome->value]);
    }

    public function balance(int $minor): void
    {
        $this->balance->record($minor);
    }

    public function httpRequest(string $route, int $status): void
    {
        $this->requests->add(1, ['route' => $route, 'status' => (string) $status]);
    }

    /** Prometheus text exposition of every series, labels sorted, in a stable order. */
    public function metricsText(): string
    {
        $this->reader->collect();
        $lines = [];
        foreach ($this->store->collect(true) as $metric) {
            $data = $metric->data;
            if (!$data instanceof Sum && !$data instanceof Gauge) {
                continue;
            }
            $type = $data instanceof Sum ? 'counter' : 'gauge';
            $lines[] = '# TYPE ' . $metric->name . ' ' . $type;
            foreach ($data->dataPoints as $point) {
                $labels = [];
                $attributes = $point->attributes->toArray();
                ksort($attributes);
                foreach ($attributes as $key => $value) {
                    $labels[] = $key . '="' . addcslashes(\is_scalar($value) ? (string) $value : '', "\\\"\n") . '"';
                }
                $lines[] = $metric->name . ($labels === [] ? '' : '{' . implode(',', $labels) . '}') . ' ' . $point->value;
            }
        }

        return implode("\n", $lines) . "\n";
    }
}
