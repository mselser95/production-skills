<?php

declare(strict_types=1);

// verifies: refuses_bad_config, platform_config

namespace App\Tests\Unit;

use App\Shell\Config;
use App\Shell\ConfigError;
use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;

final class ConfigTest extends TestCase
{
    private const string TOKEN = 'secret-token-0123456789';

    public function testDefaultsAndOverrides(): void
    {
        $c = Config::fromArray(['APP_AUTH_TOKEN' => self::TOKEN]);
        self::assertSame(['dev', 4096, 1000, '/tmp/drain'], [$c->revision, $c->maxBodyBytes, $c->maxRequests, $c->drainFile]);
        $c = Config::fromArray(['APP_AUTH_TOKEN' => self::TOKEN, 'APP_REVISION' => 'r1', 'APP_MAX_BODY_BYTES' => '10', 'APP_MAX_REQUESTS' => '7', 'APP_DRAIN_FILE' => '/run/drain']);
        self::assertSame(['r1', 10, 7, '/run/drain'], [$c->revision, $c->maxBodyBytes, $c->maxRequests, $c->drainFile]);
    }

    /** @return iterable<string, array{array<string, string>, string}> */
    public static function bad(): iterable
    {
        $t = ['APP_AUTH_TOKEN' => self::TOKEN];
        yield 'no token' => [[], 'APP_AUTH_TOKEN'];
        yield 'short token' => [['APP_AUTH_TOKEN' => 'short'], 'APP_AUTH_TOKEN'];
        yield 'bad revision' => [$t + ['APP_REVISION' => 'a b'], 'APP_REVISION'];
        yield 'non numeric body' => [$t + ['APP_MAX_BODY_BYTES' => '12x'], 'APP_MAX_BODY_BYTES'];
        yield 'zero body' => [$t + ['APP_MAX_BODY_BYTES' => '0'], 'APP_MAX_BODY_BYTES'];
        yield 'huge body' => [$t + ['APP_MAX_BODY_BYTES' => '1048577'], 'APP_MAX_BODY_BYTES'];
        yield 'relative drain file' => [$t + ['APP_DRAIN_FILE' => 'drain'], 'APP_DRAIN_FILE'];
        yield 'drain file with ..' => [$t + ['APP_DRAIN_FILE' => '/tmp/../etc/x'], 'APP_DRAIN_FILE'];
        yield 'zero requests' => [$t + ['APP_MAX_REQUESTS' => '0'], 'APP_MAX_REQUESTS'];
    }

    /** @param array<string, string> $env */
    #[DataProvider('bad')]
    public function testTheErrorNamesTheVariableAndNeverTheRejectedValue(array $env, string $variable): void
    {
        try {
            Config::fromArray($env);
            self::fail('expected ConfigError');
        } catch (ConfigError $e) {
            self::assertStringContainsString($variable, $e->getMessage());
            foreach ($env as $value) {
                if (\strlen($value) >= 4) {
                    self::assertStringNotContainsString($value, $e->getMessage());
                }
            }
        }
    }

    public function testTheBoundsAreInclusive(): void
    {
        $t = ['APP_AUTH_TOKEN' => self::TOKEN];
        self::assertSame(1, Config::fromArray($t + ['APP_MAX_BODY_BYTES' => '1'])->maxBodyBytes);
        self::assertSame(1_048_576, Config::fromArray($t + ['APP_MAX_BODY_BYTES' => '1048576'])->maxBodyBytes);
        self::assertSame(1_000_000, Config::fromArray($t + ['APP_MAX_REQUESTS' => '1000000'])->maxRequests);
    }
}
