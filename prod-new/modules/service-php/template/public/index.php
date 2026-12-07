<?php

declare(strict_types=1);

// FrankenPHP worker entry: boot once, serve many requests in this process. Thin on purpose: no decisions
// here, only decode -> handler -> emit. The loop ends after APP_MAX_REQUESTS requests (the supervisor starts
// a fresh worker) so a slow leak cannot grow without bound.

use App\Shell\Config;
use App\Shell\Observability\JsonLogger;
use App\Shell\Service;
use Nyholm\Psr7\Factory\Psr17Factory;
use Nyholm\Psr7Server\ServerRequestCreator;
use OpenTelemetry\SDK\Trace\SpanExporter\InMemoryExporter;

require __DIR__ . '/../vendor/autoload.php';

$config = Config::fromProcess();
$stderr = fopen('php://stderr', 'wb');
if ($stderr === false) {
    exit(1);
}
$service = Service::build($config, new JsonLogger($stderr, $config->revision), new class extends InMemoryExporter {
    public function export(iterable $batch, ?\OpenTelemetry\SDK\Common\Future\CancellationInterface $cancellation = null): \OpenTelemetry\SDK\Common\Future\FutureInterface
    {
        return new \OpenTelemetry\SDK\Common\Future\CompletedFuture(true);
    }
});
$factory = new Psr17Factory();
$creator = new ServerRequestCreator($factory, $factory, $factory, $factory);
register_shutdown_function($service->readiness->drain(...));

$serve = static function () use ($service, $creator): void {
    $response = $service->handler->handle($creator->fromGlobals());
    http_response_code($response->getStatusCode());
    foreach ($response->getHeaders() as $name => $values) {
        foreach ($values as $value) {
            header($name . ': ' . $value, false);
        }
    }
    echo $response->getBody();
};

for ($served = 0; $served < $config->maxRequests && frankenphp_handle_request($serve); ++$served) {
    gc_collect_cycles();
}
