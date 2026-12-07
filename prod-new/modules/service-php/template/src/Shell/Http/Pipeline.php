<?php

declare(strict_types=1);

namespace App\Shell\Http;

use Psr\Http\Message\ResponseInterface;
use Psr\Http\Message\ServerRequestInterface;
use Psr\Http\Server\MiddlewareInterface;
use Psr\Http\Server\RequestHandlerInterface;

/** PSR-15: the first middleware is the outermost. */
final readonly class Pipeline implements RequestHandlerInterface
{
    /** @param list<MiddlewareInterface> $middlewares */
    public function __construct(private array $middlewares, private RequestHandlerInterface $final) {}

    public function handle(ServerRequestInterface $request): ResponseInterface
    {
        $next = $this->final;
        foreach (array_reverse($this->middlewares) as $middleware) {
            $next = new readonly class ($middleware, $next) implements RequestHandlerInterface {
                public function __construct(private MiddlewareInterface $m, private RequestHandlerInterface $next) {}

                public function handle(ServerRequestInterface $request): ResponseInterface
                {
                    return $this->m->process($request, $this->next);
                }
            };
        }

        return $next->handle($request);
    }
}
