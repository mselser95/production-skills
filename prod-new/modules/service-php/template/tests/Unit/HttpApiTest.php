<?php

declare(strict_types=1);

// verifies: http_surface, write_authn, http_hardening, trace_propagation

namespace App\Tests\Unit;

use App\Shell\Http\ErrorBoundary;
use App\Shell\Http\Pipeline;
use App\Tests\Support\Harness;
use App\Tests\Support\TempFiles;
use Nyholm\Psr7\Response;
use Nyholm\Psr7\ServerRequest;
use PHPUnit\Framework\TestCase;
use Psr\Http\Message\ResponseInterface;
use Psr\Http\Message\ServerRequestInterface;
use Psr\Http\Server\RequestHandlerInterface;

final class HttpApiTest extends TestCase
{
    /** @return array<string, mixed> */
    private static function body(ResponseInterface $r): array
    {
        $d = json_decode((string) $r->getBody(), true, 8, JSON_THROW_ON_ERROR);
        self::assertIsArray($d);

        /** @var array<string, mixed> $d */
        return $d;
    }

    public function testDepositThenReadTheBalance(): void
    {
        $h = new Harness();
        $r = $h->send('POST', '/v1/deposit', '{"id":"a","amount":250}', Harness::auth());
        self::assertSame(200, $r->getStatusCode());
        self::assertSame(['outcome' => 'applied', 'balance_minor' => 250], self::body($r));
        $dup = $h->send('POST', '/v1/deposit', '{"id":"a","amount":250}', Harness::auth());
        self::assertSame(['outcome' => 'duplicate', 'balance_minor' => 250], self::body($dup));
        $over = $h->send('POST', '/v1/withdraw', '{"id":"b","amount":251}', Harness::auth());
        self::assertSame(409, $over->getStatusCode());
        $bad = $h->send('POST', '/v1/withdraw', '{"id":"bad id","amount":1}', Harness::auth());
        self::assertSame(422, $bad->getStatusCode());
        self::assertSame(['balance_minor' => 250], self::body($h->send('GET', '/v1/balance')));
    }

    public function testWritesWithoutTheExactBearerTokenAreRefusedAndDoNothing(): void
    {
        $h = new Harness();
        foreach ([[], ['Authorization' => 'Bearer wrong'], ['Authorization' => 'Basic ' . Harness::TOKEN], ['Authorization' => 'Bearer ' . Harness::TOKEN . 'x'], ['Authorization' => 'bearer ' . Harness::TOKEN]] as $headers) {
            $r = $h->send('POST', '/v1/deposit', '{"id":"a","amount":5}', $headers);
            self::assertSame(401, $r->getStatusCode());
            self::assertSame('Bearer', $r->getHeaderLine('WWW-Authenticate'));
        }
        self::assertSame(['balance_minor' => 0], self::body($h->send('GET', '/v1/balance')));
    }

    public function testMalformedBodiesAreRefused(): void
    {
        $h = new Harness();
        foreach (['', 'nope', '[]', '{"id":"a"}', '{"id":"a","amount":"5"}', '{"id":"a","amount":1.5}', '{"id":1,"amount":5}', '{"amount":5,"id":"a"}', '{"id":"a","amount":5,"x":1}', '[[[[[1]]]]]'] as $body) {
            self::assertSame(400, $h->send('POST', '/v1/deposit', $body, Harness::auth())->getStatusCode(), $body);
        }
    }

    public function testHealthIsAlwaysUpAndReadinessFollowsDrain(): void
    {
        $h = new Harness();
        self::assertSame(200, $h->send('GET', '/healthz')->getStatusCode());
        self::assertSame(200, $h->send('GET', '/readyz')->getStatusCode());
        TempFiles::touch($h->drainFile);
        try {
            $r = $h->send('GET', '/readyz');
            self::assertSame(503, $r->getStatusCode());
            self::assertSame('{"status":"draining"}', (string) $r->getBody());
            self::assertSame(200, $h->send('GET', '/healthz')->getStatusCode());
        } finally {
            TempFiles::remove($h->drainFile);
        }
        self::assertSame(200, $h->send('GET', '/readyz')->getStatusCode());
        $h->service->readiness->drain();
        self::assertSame(503, $h->send('GET', '/readyz')->getStatusCode());
    }

    public function testRoutingIsClosed(): void
    {
        $h = new Harness();
        self::assertSame(404, $h->send('GET', '/nope')->getStatusCode());
        $r = $h->send('GET', '/v1/deposit');
        self::assertSame([405, 'POST'], [$r->getStatusCode(), $r->getHeaderLine('Allow')]);
        $r = $h->send('POST', '/healthz');
        self::assertSame([405, 'GET'], [$r->getStatusCode(), $r->getHeaderLine('Allow')]);
    }

    public function testOversizedBodiesAreRefusedByLengthAndByDeclaredLength(): void
    {
        $h = new Harness(['APP_MAX_BODY_BYTES' => '30']);
        $ok = '{"id":"a","amount":5}';
        self::assertSame(200, $h->send('POST', '/v1/deposit', $ok, Harness::auth())->getStatusCode());
        $big = '{"id":"' . str_repeat('a', 40) . '","amount":5}';
        self::assertSame(413, $h->send('POST', '/v1/deposit', $big, Harness::auth())->getStatusCode());
        $declared = $h->send('POST', '/v1/deposit', $ok, Harness::auth() + ['Content-Length' => '31']);
        self::assertSame(413, $declared->getStatusCode());
        $exact = $h->send('POST', '/v1/deposit', $ok, Harness::auth() + ['Content-Length' => '30']);
        self::assertSame(200, $exact->getStatusCode());
        self::assertSame('nosniff', $declared->getHeaderLine('X-Content-Type-Options'));
        self::assertSame('no-store', $declared->getHeaderLine('Cache-Control'));
    }

    public function testAThrowingHandlerBecomesAFixed500ThatNeverLeaksTheMessage(): void
    {
        $stream = fopen('php://memory', 'w+b');
        \assert($stream !== false);
        $logger = new \App\Shell\Observability\JsonLogger($stream, 'test');
        $boom = new class implements RequestHandlerInterface {
            public function handle(ServerRequestInterface $request): ResponseInterface
            {
                throw new \RuntimeException('secret-detail');
            }
        };
        $r = (new Pipeline([new ErrorBoundary($logger)], $boom))->handle(new ServerRequest('GET', '/x'));
        self::assertSame(500, $r->getStatusCode());
        self::assertSame('{"error":"internal"}', (string) $r->getBody());
        rewind($stream);
        self::assertStringContainsString('secret-detail', (string) stream_get_contents($stream));
        self::assertInstanceOf(Response::class, $r);
    }

    public function testATraceparentIsContinuedAndAnsweredWithTheSameTraceId(): void
    {
        $h = new Harness();
        $trace = '4bf92f3577b34da6a3ce929d0e0e4736';
        $r = $h->send('POST', '/v1/deposit', '{"id":"a","amount":5}', Harness::auth() + ['traceparent' => '00-' . $trace . '-00f067aa0ba902b7-01']);
        self::assertSame(1, preg_match('/\A00-' . $trace . '-([0-9a-f]{16})-01\z/', $r->getHeaderLine('traceparent'), $m));
        self::assertNotSame('00f067aa0ba902b7', $m[1]);
        $names = $h->spanTraces();
        self::assertSame([$trace, $trace], [$names['http.request'] ?? '', $names['svc.deposit'] ?? '']);
    }

    public function testWithoutATraceparentANewTraceStarts(): void
    {
        $h = new Harness();
        $r = $h->send('GET', '/healthz');
        self::assertSame(1, preg_match('/\A00-[0-9a-f]{32}-[0-9a-f]{16}-0[0-3]\z/', $r->getHeaderLine('traceparent')));
    }
}
