<?php

declare(strict_types=1);

namespace App\Shell\Http;

use App\Shell\Observability\OtelTelemetry;
use OpenTelemetry\API\Trace\Propagation\TraceContextPropagator;
use OpenTelemetry\API\Trace\SpanKind;
use OpenTelemetry\API\Trace\StatusCode;
use Psr\Http\Message\ResponseInterface;
use Psr\Http\Message\ServerRequestInterface;
use Psr\Http\Server\MiddlewareInterface;
use Psr\Http\Server\RequestHandlerInterface;

/**
 * Outermost middleware: continues the caller's W3C trace (traceparent / tracestate), wraps the request in a
 * SERVER span, answers with the span's own traceparent, and counts the request by closed route label.
 */
final readonly class Observe implements MiddlewareInterface
{
    public function __construct(private OtelTelemetry $telemetry) {}

    public function process(ServerRequestInterface $request, RequestHandlerInterface $handler): ResponseInterface
    {
        $propagator = TraceContextPropagator::getInstance();
        $carrier = [];
        foreach (['traceparent', 'tracestate'] as $name) {
            if ($request->hasHeader($name)) {
                $carrier[$name] = $request->getHeaderLine($name);
            }
        }
        $state = new RequestState();
        $span = $this->telemetry->tracer()->spanBuilder('http.request')
            ->setParent($propagator->extract($carrier))
            ->setSpanKind(SpanKind::KIND_SERVER)
            ->startSpan();
        $scope = $span->activate();
        try {
            $response = $handler->handle($request->withAttribute('state', $state));
            $span->setAttribute('http.route', $state->route);
            $span->setAttribute('http.response.status_code', $response->getStatusCode());
            if ($response->getStatusCode() >= 500) {
                $span->setStatus(StatusCode::STATUS_ERROR);
            }
            /** @var array<string, string> $out */
            $out = [];
            $propagator->inject($out, null, \OpenTelemetry\API\Trace\Span::getCurrent()->storeInContext(\OpenTelemetry\Context\Context::getCurrent()));
            $this->telemetry->httpRequest($state->route, $response->getStatusCode());
            foreach ((array) $out as $name => $value) {
                if (\is_string($name) && \is_string($value)) {
                    $response = $response->withHeader($name, $value);
                }
            }

            return $response;
        } finally {
            $scope->detach();
            $span->end();
        }
    }
}
