<?php

declare(strict_types=1);

namespace App\Shell\Http;

use Nyholm\Psr7\Factory\Psr17Factory;
use Psr\Http\Message\ResponseInterface;

final class Responses
{
    private static ?Psr17Factory $factory = null;

    /** @param array<string, mixed> $body */
    public static function json(int $status, array $body): ResponseInterface
    {
        $factory = self::$factory ??= new Psr17Factory();

        return $factory->createResponse($status)
            ->withHeader('Content-Type', 'application/json')
            ->withBody($factory->createStream(json_encode($body, JSON_THROW_ON_ERROR)));
    }

    public static function text(int $status, string $contentType, string $body): ResponseInterface
    {
        $factory = self::$factory ??= new Psr17Factory();

        return $factory->createResponse($status)
            ->withHeader('Content-Type', $contentType)
            ->withBody($factory->createStream($body));
    }
}
