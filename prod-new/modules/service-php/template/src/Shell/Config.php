<?php

declare(strict_types=1);

namespace App\Shell;

/**
 * The ONLY reader of the process environment (tests/Architecture enforces it). Validated once at start;
 * a bad value stops the worker before it serves anything. Keys: APP_REVISION, APP_AUTH_TOKEN,
 * APP_MAX_BODY_BYTES, APP_MAX_REQUESTS, APP_DRAIN_FILE.
 */
final readonly class Config
{
    private function __construct(
        public string $revision,
        public string $authToken,
        public int $maxBodyBytes,
        public int $maxRequests,
        public string $drainFile,
    ) {}

    public static function fromProcess(): self
    {
        $env = [];
        foreach (getenv() as $key => $value) {
            $env[$key] = $value;
        }

        return self::fromArray($env);
    }

    /** @param array<string, string> $env */
    public static function fromArray(array $env): self
    {
        $revision = $env['APP_REVISION'] ?? 'dev';
        if (1 !== preg_match('/\A[A-Za-z0-9._-]{1,64}\z/', $revision)) {
            throw new ConfigError('APP_REVISION must be 1 to 64 characters of [A-Za-z0-9._-]');
        }
        $token = $env['APP_AUTH_TOKEN'] ?? '';
        if (\strlen($token) < 16 || \strlen($token) > 256) {
            throw new ConfigError('APP_AUTH_TOKEN is required and must be 16 to 256 bytes');
        }

        return new self(
            $revision,
            $token,
            self::int($env, 'APP_MAX_BODY_BYTES', 4096, 1, 1_048_576),
            self::int($env, 'APP_MAX_REQUESTS', 1000, 1, 1_000_000),
            self::drainFile($env['APP_DRAIN_FILE'] ?? '/tmp/drain'),
        );
    }

    private static function drainFile(string $path): string
    {
        if (1 !== preg_match('/\A\/[A-Za-z0-9._\/-]{1,200}\z/', $path) || str_contains($path, '..')) {
            throw new ConfigError('APP_DRAIN_FILE must be an absolute path of [A-Za-z0-9._/-] without ..');
        }

        return $path;
    }

    /** @param array<string, string> $env */
    private static function int(array $env, string $name, int $default, int $min, int $max): int
    {
        if (!isset($env[$name])) {
            return $default;
        }
        if (1 !== preg_match('/\A[0-9]{1,9}\z/', $env[$name])) {
            throw new ConfigError($name . ' must be a decimal integer');
        }
        $value = (int) $env[$name];
        if ($value < $min || $value > $max) {
            throw new ConfigError($name . ' must be between ' . $min . ' and ' . $max);
        }

        return $value;
    }
}
