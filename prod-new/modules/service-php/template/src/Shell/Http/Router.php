<?php

declare(strict_types=1);

namespace App\Shell\Http;

use App\Orchestration\LedgerService;
use App\Orchestration\Outcome;
use App\Shell\Observability\OtelTelemetry;
use Psr\Http\Message\ResponseInterface;
use Psr\Http\Message\ServerRequestInterface;
use Psr\Http\Server\RequestHandlerInterface;

/** The closed route table. Anything else is 404 (unknown path) or 405 (known path, wrong method). */
final readonly class Router implements RequestHandlerInterface
{
    private const array ROUTES = [
        '/healthz' => 'GET',
        '/readyz' => 'GET',
        '/metrics' => 'GET',
        '/v1/balance' => 'GET',
        '/v1/deposit' => 'POST',
        '/v1/withdraw' => 'POST',
    ];

    public function __construct(
        private LedgerService $ledger,
        private OtelTelemetry $telemetry,
        private Readiness $readiness,
        private string $authToken,
    ) {}

    public function handle(ServerRequestInterface $request): ResponseInterface
    {
        $path = $request->getUri()->getPath();
        $state = $request->getAttribute('state');
        $method = self::ROUTES[$path] ?? null;
        if ($method === null) {
            return Responses::json(404, ['error' => 'not found']);
        }
        if ($state instanceof RequestState) {
            $state->route = $path;
        }
        if ($request->getMethod() !== $method) {
            return Responses::json(405, ['error' => 'method not allowed'])->withHeader('Allow', $method);
        }

        return match ($path) {
            '/healthz' => Responses::json(200, ['status' => 'ok']),
            '/readyz' => $this->readiness->isReady()
                ? Responses::json(200, ['status' => 'ready'])
                : Responses::json(503, ['status' => 'draining']),
            '/metrics' => Responses::text(200, 'text/plain; version=0.0.4; charset=utf-8', $this->telemetry->metricsText()),
            '/v1/balance' => Responses::json(200, ['balance_minor' => $this->ledger->balance()]),
            '/v1/deposit' => $this->write($request, true),
            default => $this->write($request, false),
        };
    }

    private function write(ServerRequestInterface $request, bool $deposit): ResponseInterface
    {
        $presented = preg_match('/\ABearer (\S{1,256})\z/', $request->getHeaderLine('Authorization'), $m) === 1 ? $m[1] : '';
        if (!hash_equals(hash('sha256', $this->authToken), hash('sha256', $presented))) {
            return Responses::json(401, ['error' => 'unauthorized'])->withHeader('WWW-Authenticate', 'Bearer');
        }
        try {
            $body = json_decode((string) $request->getBody(), true, 4, JSON_THROW_ON_ERROR);
        } catch (\JsonException) {
            return Responses::json(400, ['error' => 'body must be a JSON object {"id": string, "amount": integer}']);
        }
        if (!\is_array($body) || array_keys($body) !== ['id', 'amount'] || !\is_string($body['id']) || !\is_int($body['amount'])) {
            return Responses::json(400, ['error' => 'body must be a JSON object {"id": string, "amount": integer}']);
        }
        $outcome = $deposit ? $this->ledger->deposit($body['id'], $body['amount']) : $this->ledger->withdraw($body['id'], $body['amount']);

        return Responses::json(
            match ($outcome) {
                Outcome::Applied, Outcome::Duplicate => 200,
                Outcome::Rejected => 409,
                Outcome::Invalid => 422,
            },
            ['outcome' => $outcome->value, 'balance_minor' => $this->ledger->balance()],
        );
    }
}
