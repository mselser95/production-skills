<?php

declare(strict_types=1);

namespace App\Shell\Http;

use Psr\Http\Message\ResponseInterface;
use Psr\Http\Message\ServerRequestInterface;
use Psr\Http\Server\MiddlewareInterface;
use Psr\Http\Server\RequestHandlerInterface;
use Psr\Log\LoggerInterface;

/** Any throwable becomes a 500 with a fixed body: the message and trace go to the log, never to the client. */
final readonly class ErrorBoundary implements MiddlewareInterface
{
    public function __construct(private LoggerInterface $logger) {}

    public function process(ServerRequestInterface $request, RequestHandlerInterface $handler): ResponseInterface
    {
        try {
            return $handler->handle($request);
        } catch (\Throwable $e) {
            $this->logger->error('unhandled exception', ['class' => $e::class, 'error' => $e->getMessage()]);

            return Responses::json(500, ['error' => 'internal']);
        }
    }
}
