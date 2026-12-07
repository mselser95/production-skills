<?php

declare(strict_types=1);

namespace App\Shell\Http;

use Psr\Http\Message\ResponseInterface;
use Psr\Http\Message\ServerRequestInterface;
use Psr\Http\Server\MiddlewareInterface;
use Psr\Http\Server\RequestHandlerInterface;

/** Bounded request bodies (413) and the response headers every answer carries. */
final readonly class Hardening implements MiddlewareInterface
{
    public function __construct(private int $maxBodyBytes) {}

    public function process(ServerRequestInterface $request, RequestHandlerInterface $handler): ResponseInterface
    {
        $size = $request->getBody()->getSize();
        $declared = $request->getHeaderLine('Content-Length');
        if (($size !== null && $size > $this->maxBodyBytes) || (ctype_digit($declared) && (int) $declared > $this->maxBodyBytes)) {
            $response = Responses::json(413, ['error' => 'body too large']);
        } else {
            $response = $handler->handle($request);
        }

        return $response
            ->withHeader('X-Content-Type-Options', 'nosniff')
            ->withHeader('Cache-Control', 'no-store');
    }
}
