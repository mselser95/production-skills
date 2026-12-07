<?php

declare(strict_types=1);

// verifies: zones_enforced, domain_is_pure, no_float_money, config_in_one_place

namespace App\Tests\Architecture;

use App\Tests\Support\ZoneScanner;
use PHPUnit\Framework\TestCase;

final class BoundariesTest extends TestCase
{
    private const array IMPURE = ['getenv', 'putenv', 'fopen', 'file_get_contents', 'file_put_contents', 'fwrite', 'time', 'microtime', 'hrtime', 'date', 'rand', 'mt_rand', 'random_int', 'random_bytes', 'uniqid', 'usleep', 'sleep', 'curl_init', 'header', 'error_log', 'call_user_func', 'call_user_func_array', 'class_exists', 'constant', 'unserialize', 'extract'];

    /**
     * @param list<string> $allowedPrefixes
     *
     * @return list<string> the violations of one zone's file: a class outside the prefixes, an impure call, a dynamic construct, a float
     */
    private static function violations(string $source, array $allowedPrefixes, bool $pureCalls = true): array
    {
        $scan = ZoneScanner::scan($source);
        $bad = [];
        foreach ($scan['classes'] as $name) {
            $ok = !str_contains($name, '\\');
            foreach ($allowedPrefixes as $prefix) {
                $ok = $ok || str_starts_with($name, $prefix);
            }
            if (!$ok) {
                $bad[] = 'depends on ' . $name;
            }
        }
        foreach ($pureCalls ? $scan['functions'] : [] as $fn) {
            if (\in_array(strtolower($fn), self::IMPURE, true)) {
                $bad[] = 'calls ' . $fn;
            }
        }
        foreach ($scan['dynamic'] as $d) {
            $bad[] = $d;
        }
        if ($scan['floats'] > 0) {
            $bad[] = 'uses float';
        }
        if ($scan['env'] > 0) {
            $bad[] = 'reads the environment';
        }

        return $bad;
    }

    public function testTheCoreDependsOnNothingOutsideItself(): void
    {
        $files = ZoneScanner::files(__DIR__ . '/../../src/Core');
        self::assertGreaterThanOrEqual(7, \count($files), 'an empty or unfound zone proves nothing');
        foreach ($files as $file) {
            self::assertSame([], self::violations((string) file_get_contents($file), ['App\\Core\\']), $file);
        }
    }

    public function testTheOrchestrationDependsOnTheCoreAndItselfOnly(): void
    {
        $files = ZoneScanner::files(__DIR__ . '/../../src/Orchestration');
        self::assertGreaterThanOrEqual(4, \count($files));
        foreach ($files as $file) {
            self::assertSame([], self::violations((string) file_get_contents($file), ['App\\Core\\', 'App\\Orchestration\\']), $file);
        }
    }

    public function testNoFloatsAnywhereInTheDomainAndOrchestration(): void
    {
        foreach (['Core', 'Orchestration'] as $zone) {
            foreach (ZoneScanner::files(__DIR__ . '/../../src/' . $zone) as $file) {
                self::assertSame(0, ZoneScanner::scan((string) file_get_contents($file))['floats'], $file);
            }
        }
    }

    public function testOnlyTheConfigFileReadsTheProcessEnvironment(): void
    {
        $files = [...ZoneScanner::files(__DIR__ . '/../../src'), ...ZoneScanner::files(__DIR__ . '/../../public')];
        $readers = [];
        foreach ($files as $file) {
            if (ZoneScanner::scan((string) file_get_contents($file))['env'] > 0) {
                $readers[] = basename($file);
            }
        }
        self::assertSame(['Config.php'], $readers);
    }

    public function testTheScannerSeesAViolationInEverySpelling(): void
    {
        $core = ['App\\Core\\'];
        $cases = [
            'use of the shell' => "<?php namespace App\\Core; use App\\Shell\\Config; final class A { public function f(): Config { return new Config(); } }",
            'fully qualified in a type' => "<?php namespace App\\Core; final class A { public function f(\\App\\Shell\\Config \$c): void {} }",
            'psr in an extends' => "<?php namespace App\\Core; final class A extends \\Psr\\Log\\AbstractLogger {}",
            'static call' => "<?php namespace App\\Core; final class A { public function f(): void { \\OpenTelemetry\\API\\Globals::tracerProvider(); } }",
            'instanceof' => "<?php namespace App\\Core; final class A { public function f(object \$o): bool { return \$o instanceof \\App\\Orchestration\\Outcome; } }",
            'catch' => "<?php namespace App\\Core; final class A { public function f(): void { try {} catch (\\App\\Shell\\ConfigError) {} } }",
            'getenv' => "<?php namespace App\\Core; final class A { public function f(): mixed { return getenv('X'); } }",
            'getenv fully qualified' => "<?php namespace App\\Core; final class A { public function f(): mixed { return \\getenv('X'); } }",
            'superglobal' => "<?php namespace App\\Core; final class A { public function f(): mixed { return \$_SERVER['X']; } }",
            'variable function' => "<?php namespace App\\Core; final class A { public function f(string \$n): mixed { return \$n(); } }",
            'new by name' => "<?php namespace App\\Core; final class A { public function f(string \$n): object { return new \$n(); } }",
            'float literal' => "<?php namespace App\\Core; final class A { public function f(): int { return (int) 1.5; } }",
        ];
        foreach ($cases as $name => $source) {
            self::assertNotSame([], self::violations($source, $core), $name . ' was not detected');
        }
        self::assertSame([], self::violations("<?php namespace App\\Core; final class A { public function f(): \\DomainException { return new \\DomainException('x'); } }", $core), 'control: a builtin is fine');
    }
}
