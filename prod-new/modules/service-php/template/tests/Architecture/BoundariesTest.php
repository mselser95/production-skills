<?php

declare(strict_types=1);

// verifies: zones_enforced, domain_is_pure, no_float_money, config_in_one_place

namespace App\Tests\Architecture;

use App\Tests\Support\ZoneScanner;
use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;

/**
 * The policy of tests/Support/ZoneScanner.php run over the real tree, and over one snippet per spelling of every violation.
 * Pinned by sha256 in the hermetic check. Neuter proof: ZONE_NEUTER=<rule> must turn at least one case red (see README).
 */
final class BoundariesTest extends TestCase
{
    public const array ALL_RULES = ['strict-types', 'suppression', 'error-silence', 'runtime-control', 'purity-call', 'purity-class', 'purity-node', 'dynamic-name', 'callable-type', 'literal-callable', 'constant-concat', 'namespace-path', 'env-read', 'zones', 'test-exit', 'test-skip', 'test-dynamic', 'global-definition'];

    private static function core(string $body, string $kind = 'core'): string
    {
        return "<?php\n\ndeclare(strict_types=1);\n\nnamespace App\\" . ($kind === 'core' ? 'Core' : 'Orchestration') . ";\n\nfinal class A\n{\n" . $body . "\n}\n";
    }

    private static function plain(string $ns, string $body): string
    {
        return "<?php\n\ndeclare(strict_types=1);\n\nnamespace App\\{$ns};\n\nfinal class A\n{\n" . $body . "\n}\n";
    }

    /** @return iterable<string, array{string, string, string, string}> name => [kind, rel, source, rule] */
    public static function violations(): iterable
    {
        $c = static fn(string $b): string => self::core($b);
        $cases = [
            'new DateTimeImmutable' => ['core', 'src/Core/A.php', $c('public function f(): object { return new \DateTimeImmutable(); }'), 'purity-class'],
            'shell_exec' => ['core', 'src/Core/A.php', $c('public function f(): void { shell_exec("x"); }'), 'purity-call'],
            'exec' => ['core', 'src/Core/A.php', $c('public function f(): void { \exec("x"); }'), 'purity-call'],
            'backticks' => ['core', 'src/Core/A.php', $c('public function f(): void { `ls`; }'), 'purity-node'],
            'str_shuffle' => ['core', 'src/Core/A.php', $c('public function f(): string { return str_shuffle("ab"); }'), 'purity-call'],
            'lcg_value' => ['core', 'src/Core/A.php', $c('public function f(): void { lcg_value(); }'), 'purity-call'],
            'file_put_contents' => ['core', 'src/Core/A.php', $c('public function f(): void { file_put_contents("a", "b"); }'), 'purity-call'],
            '$_REQUEST' => ['core', 'src/Core/A.php', $c('public function f(): mixed { return $_REQUEST["x"]; }'), 'env-read'],
            '$_SESSION' => ['core', 'src/Core/A.php', $c('public function f(): mixed { return $_SESSION["x"]; }'), 'env-read'],
            'variable variable with a literal' => ['core', 'src/Core/A.php', $c('public function f(): mixed { return ${"_ENV"}; }'), 'dynamic-name'],
            'echo' => ['core', 'src/Core/A.php', $c('public function f(): void { echo "x"; }'), 'purity-node'],
            'print' => ['core', 'src/Core/A.php', $c('public function f(): void { print "x"; }'), 'purity-node'],
            'exit' => ['core', 'src/Core/A.php', $c('public function f(): void { exit(0); }'), 'purity-node'],
            'string callable built by concatenation' => ['core', 'src/Core/A.php', $c('public function f(array $x): array { return array_filter($x, \'App\\\\Shell\\\\\' . \'f\'); }'), 'constant-concat'],
            'Closure::fromCallable' => ['orchestration', 'src/Orchestration/A.php', self::core('public function f(): \Closure { return \Closure::fromCallable("x"); }', 'orchestration'), 'purity-class'],
            'array_map getenv' => ['core', 'src/Core/A.php', $c('public function f(array $x): array { return array_map(\'getenv\', $x); }'), 'env-read'],
            'class_alias' => ['core', 'src/Core/A.php', $c('public function f(): void { class_alias("A", "B"); }'), 'purity-call'],
            'typed static property' => ['core', 'src/Core/A.php', $c('private static int $n = 0;'), 'purity-node'],
            'static property fetch' => ['core', 'src/Core/A.php', $c('public function f(): int { return self::$n; }'), 'purity-node'],
            'include without parentheses' => ['core', 'src/Core/A.php', $c('public function f(): void { include "x.php"; }'), 'purity-node'],
            'require_once' => ['core', 'src/Core/A.php', $c('public function f(): void { require_once "x.php"; }'), 'purity-node'],
            'new by variable' => ['core', 'src/Core/A.php', $c('public function f(string $n): object { return new $n(); }'), 'dynamic-name'],
            'variable function' => ['core', 'src/Core/A.php', $c('public function f(string $n): mixed { return $n(); }'), 'dynamic-name'],
            'dynamic method' => ['core', 'src/Core/A.php', $c('public function f(object $o, string $m): mixed { return $o->$m(); }'), 'dynamic-name'],
            'float parameter' => ['core', 'src/Core/A.php', $c('public function f(float $x): int { return 1; }'), 'purity-node'],
            'float literal' => ['core', 'src/Core/A.php', $c('public function f(): int { return (int) 1.5; }'), 'purity-node'],
            'callable parameter' => ['orchestration', 'src/Orchestration/A.php', self::core('public function f(callable $c): void {}', 'orchestration'), 'callable-type'],
            'eval' => ['core', 'src/Core/A.php', $c('public function f(): void { eval("x"); }'), 'purity-node'],
            'global' => ['core', 'src/Core/A.php', $c('public function f(): void { global $x; }'), 'purity-node'],
            'static variable' => ['core', 'src/Core/A.php', $c('public function f(): void { static $n = 0; }'), 'purity-node'],
            'error silencing' => ['core', 'src/Core/A.php', $c('public function f(): void { @strlen("x"); }'), 'error-silence'],
            'ini_set' => ['core', 'src/Core/A.php', $c('public function f(): void { ini_set("a", "b"); }'), 'runtime-control'],
            'core imports the shell' => ['core', 'src/Core/A.php', "<?php\n\ndeclare(strict_types=1);\n\nnamespace App\\Core;\n\nuse App\\Shell\\Config;\n\nfinal class A {}\n", 'purity-class'],
            'core group use of the shell' => ['core', 'src/Core/A.php', "<?php\n\ndeclare(strict_types=1);\n\nnamespace App\\Core;\n\nuse App\\{Shell\\Config};\n\nfinal class A {}\n", 'purity-class'],
            'core extends a psr class' => ['core', 'src/Core/A.php', "<?php\n\ndeclare(strict_types=1);\n\nnamespace App\\Core;\n\nfinal class A extends \\Psr\\Log\\AbstractLogger {}\n", 'purity-class'],
            'class name in a string' => ['core', 'src/Core/A.php', $c('public const X = "App\\\\Shell\\\\Config";'), 'literal-callable'],
            'function name in a string' => ['core', 'src/Core/A.php', $c('public const X = "time";'), 'literal-callable'],
            'namespace does not follow the path' => ['core', 'src/Core/A.php', self::plain('Shell', ''), 'namespace-path'],
            'orchestration imports the shell' => ['orchestration', 'src/Orchestration/A.php', "<?php\n\ndeclare(strict_types=1);\n\nnamespace App\\Orchestration;\n\nuse App\\Shell\\Config;\n\nfinal class A {}\n", 'purity-class'],
            'strict_types missing' => ['core', 'src/Core/A.php', "<?php\n\nnamespace App\\Core;\n\nfinal class A {}\n", 'strict-types'],
            'strict_types=0' => ['core', 'src/Core/A.php', "<?php\n\ndeclare(strict_types=0);\n\nnamespace App\\Core;\n\nfinal class A {}\n", 'strict-types'],
            'suppression comment' => ['core', 'src/Core/A.php', $c('// @phpstan-ignore-next-line' . "\n" . 'public function f(): void {}'), 'suppression'],
            'suppression spelled PHPStan-Ignore' => ['core', 'src/Core/A.php', $c('/* PHPStan-Ignore line */ public function f(): void {}'), 'suppression'],
            'coverage ignore' => ['core', 'src/Core/A.php', $c('/** @codeCoverageIgnore */ public function f(): void {}'), 'suppression'],
            'getenv in the shell' => ['shell', 'src/Shell/A.php', self::plain('Shell', 'public function f(): mixed { return getenv("X"); }'), 'env-read'],
            'fully qualified getenv in the shell' => ['shell', 'src/Shell/A.php', self::plain('Shell', 'public function f(): mixed { return \getenv("X"); }'), 'env-read'],
            '$_SERVER in the shell' => ['shell', 'src/Shell/A.php', self::plain('Shell', 'public function f(): mixed { return $_SERVER["X"]; }'), 'env-read'],
            'array_map getenv in the shell' => ['shell', 'src/Shell/A.php', self::plain('Shell', 'public function f(): array { return array_map("getenv", []); }'), 'env-read'],
            'getenv name built by concatenation' => ['shell', 'src/Shell/A.php', self::plain('Shell', 'public function f(): mixed { $n = "get" . "env"; return $n; }'), 'constant-concat'],
            'ini_get in the shell' => ['shell', 'src/Shell/A.php', self::plain('Shell', 'public function f(): mixed { return ini_get("x"); }'), 'env-read'],
            'shell depends on an unlisted library' => ['shell', 'src/Shell/A.php', self::plain('Shell', 'public function f(): object { return new \Symfony\Component\Yaml\Yaml(); }'), 'zones'],
            'exit in a test' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { exit(0); } }\n", 'test-exit'],
            'die in a test' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { die; } }\n", 'test-exit'],
            'shutdown function in a test' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { register_shutdown_function(static fn(): bool => true); } }\n", 'test-exit'],
            'markTestSkipped' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { \$this->markTestSkipped(); } }\n", 'test-skip'],
            'markTestIncomplete' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { \$this->markTestIncomplete(); } }\n", 'test-skip'],
            'expectNotToPerformAssertions' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { \$this->expectNotToPerformAssertions(); } }\n", 'test-skip'],
            'RequiresPhp attribute' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nuse PHPUnit\\Framework\\Attributes\\RequiresPhp;\n\nfinal class ATest { #[RequiresPhp('< 8.0')] public function testX(): void {} }\n", 'test-skip'],
            'DoesNotPerformAssertions attribute' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { #[\\PHPUnit\\Framework\\Attributes\\DoesNotPerformAssertions] public function testX(): void {} }\n", 'test-skip'],
            '@requires annotation' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { /** @requires PHP 99 */ public function testX(): void {} }\n", 'suppression'],
            'variable function in orchestration' => ['orchestration', 'src/Orchestration/A.php', self::core('public function f(\Closure $c): mixed { return $c(); }', 'orchestration'), 'dynamic-name'],
            'a second namespace in one file' => ['shell', 'src/Shell/A.php', "<?php\n\ndeclare(strict_types=1);\n\nnamespace App\\Shell;\n\nfinal class A {}\n\nnamespace App\\Core;\n\nfinal class B {}\n", 'namespace-path'],
            'a bracketed namespace' => ['shell', 'src/Shell/A.php', "<?php\n\ndeclare(strict_types=1);\n\nnamespace App\\Shell {\n    final class A {}\n}\n", 'namespace-path'],
            'core namespace smuggled into the shell' => ['shell', 'src/Shell/A.php', "<?php\n\ndeclare(strict_types=1);\n\nnamespace App\\Core;\n\nfinal class A {}\n", 'namespace-path'],
            'a function definition in the shell' => ['shell', 'src/Shell/A.php', "<?php\n\ndeclare(strict_types=1);\n\nnamespace App\\Shell;\n\nfunction helper(): int { return 1; }\n", 'global-definition'],
            'a constant definition in the shell' => ['shell', 'src/Shell/A.php', "<?php\n\ndeclare(strict_types=1);\n\nnamespace App\\Shell;\n\nconst X = 1;\n", 'global-definition'],
            'define() in the shell' => ['shell', 'src/Shell/A.php', "<?php\n\ndeclare(strict_types=1);\n\nnamespace App\\Shell;\n\nfinal class A { public function f(): void { define('X', 1); } }\n", 'global-definition'],
            'function_exists guard' => ['shell', 'src/Shell/A.php', "<?php\n\ndeclare(strict_types=1);\n\nnamespace App\\Shell;\n\nfinal class A { public function f(): bool { return function_exists('x'); } }\n", 'global-definition'],
            'PHP_OS_FAMILY in core' => ['core', 'src/Core/A.php', "<?php\n\ndeclare(strict_types=1);\n\nnamespace App\\Core;\n\nfinal class A { public function f(): string { return PHP_OS_FAMILY; } }\n", 'purity-node'],
            '__DIR__ in core' => ['core', 'src/Core/A.php', "<?php\n\ndeclare(strict_types=1);\n\nnamespace App\\Core;\n\nfinal class A { public function f(): string { return __DIR__; } }\n", 'purity-node'],
            'getTraceAsString in core' => ['core', 'src/Core/A.php', "<?php\n\ndeclare(strict_types=1);\n\nnamespace App\\Core;\n\nfinal class A { public function f(\\Throwable \$t): string { return \$t->getTraceAsString(); } }\n", 'purity-node'],
            'call_user_func in a test' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { \\call_user_func('strlen', 'x'); } }\n", 'test-dynamic'],
            'forged report: shutdown function by name' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { \$r = 'register_shutdown_function'; \$r(static fn() => 1); } }\n", 'literal-callable'],
            'variable function in a test' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(string \$r): void { \$r(); } }\n", 'dynamic-name'],
            'dynamic method in a test' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(object \$o, string \$m): void { \$o->\$m(); } }\n", 'dynamic-name'],
            'new by variable in a test' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(string \$c): void { new \$c(); } }\n", 'dynamic-name'],
            'Closure::fromCallable in a test' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { \\Closure::fromCallable('strlen'); } }\n", 'test-dynamic'],
            'pcntl in a test' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { pcntl_alarm(1); } }\n", 'test-dynamic'],
            'file write in a test' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { file_put_contents('/tmp/x', 'y'); } }\n", 'test-dynamic'],
            'callable string built by concatenation in a test' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): string { return 'register_' . 'shutdown_function'; } }\n", 'constant-concat'],
            'set_error_handler in a test' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { set_error_handler(static fn() => true); } }\n", 'runtime-control'],
            'a string callable passed to array_map in a test' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(string \$f): void { array_map(\$f, [1]); } }\n", 'test-dynamic'],
            'fopen of a real file in a test' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { fopen('/tmp/x', 'w'); } }\n", 'test-dynamic'],
            "ReflectionFunction('exit')->invoke(0)" => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { (new \ReflectionFunction('exit'))->invoke(0); } }\n", 'test-dynamic'],
            'another Reflection form' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { new \ReflectionClass('X'); } }\n", 'test-dynamic'],
            '\\$_SERVER in a test' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { \$a = \$_SERVER['argv']; } }\n", 'test-dynamic'],
            '\\$GLOBALS in a test' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { \$a = \$GLOBALS['x']; } }\n", 'test-dynamic'],
            'PHPUnit Registry' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { \PHPUnit\TextUI\Configuration\Registry::get(); } }\n", 'test-dynamic'],
            'SplFileObject' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { new \SplFileObject('/tmp/x', 'w'); } }\n", 'test-dynamic'],
            'error_log to a file' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { error_log('x', 3, '/tmp/x'); } }\n", 'test-dynamic'],
            'fprintf to STDOUT' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { fprintf(STDOUT, 'x'); } }\n", 'test-dynamic'],
            'stream_copy_to_stream' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(\$a, \$b): void { stream_copy_to_stream(\$a, \$b); } }\n", 'test-dynamic'],
            'posix_getppid' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { posix_getppid(); } }\n", 'test-dynamic'],
            'echoing an OK line' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { echo \"OK (7 tests, 7 assertions)\"; } }\n", 'test-dynamic'],
            'first-class callable strlen(...)' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { \$f = strlen(...); } }\n", 'test-dynamic'],
            'STDERR constant' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { \$a = STDERR; } }\n", 'test-dynamic'],
            'file_get_contents of /proc/self' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { \$a = file_get_contents('/proc/self/mem'); } }\n", 'test-dynamic'],
            'fopen php://fd/3' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { \$a = fopen('php://fd/3', 'w'); } }\n", 'test-dynamic'],
            '/dev/fd path literal' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { \$a = '/dev/fd/3'; } }\n", 'test-dynamic'],
            'pcntl_fork' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { pcntl_fork(); } }\n", 'test-dynamic'],
            'md5_file of the core' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { \$a = md5_file(__DIR__ . '/../../src/Core/Ledger.php'); } }\n", 'test-dynamic'],
            'hash_file of the core' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { \$a = hash_file('sha256', 'x'); } }\n", 'test-dynamic'],
            'Psr17Factory createStreamFromFile (writes a file)' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { (new \Nyholm\Psr7\Factory\Psr17Factory())->createStreamFromFile('x', 'w'); } }\n", 'test-dynamic'],
            'an OpenTelemetry stream/file writer class' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { new \OpenTelemetry\SDK\Common\Export\Stream\StreamTransport('x'); } }\n", 'test-dynamic'],
            'an Eris listener that writes a log file' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { new \Eris\Listener\Log('x'); } }\n", 'test-dynamic'],
            'simplexml_load_string with libxml flags' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { simplexml_load_string('<a/>', null, 2); } }\n", 'test-dynamic'],
            'expectOutputString' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { \$this->expectOutputString('x'); } }\n", 'test-dynamic'],
            'DOMDocument load' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { (new \DOMDocument())->load('x'); } }\n", 'test-dynamic'],
            'a test class extending a base class (inherited tests are invisible to discovery)' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nabstract class Base extends \\PHPUnit\\Framework\\TestCase { public function testInherited(): void { self::assertTrue(true); } }\nfinal class ATest extends Base {}\n", 'test-dynamic'],
            'a trait in a test class' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest extends \\PHPUnit\\Framework\\TestCase { use \\SomeTrait; }\n", 'test-dynamic'],
            'exit in the shell' => ['shell', 'src/Shell/A.php', self::plain('Shell', 'public function f(): void { exit(1); }'), 'purity-node'],
        ];
        foreach ($cases as $name => $case) {
            yield $name => [$case[0], $case[1], $case[2], $case[3]];
        }
    }

    /** @return iterable<string, array{string, string, string}> */
    public static function controls(): iterable
    {
        yield 'a pure core class' => ['core', 'src/Core/A.php', self::core('public function f(int $a): int { return \count([$a]) + intdiv($a, 2); }' . "\n" . 'public function g(): void { throw new \DomainException("x"); }')];
        yield 'orchestration may name a Closure and Core' => ['orchestration', 'src/Orchestration/A.php', "<?php\n\ndeclare(strict_types=1);\n\nnamespace App\\Orchestration;\n\nuse App\\Core\\Ledger;\n\nfinal class A { public function f(\\Closure \$c, Ledger \$l): int { return \$l->balance; } }\n"];
        yield 'the shell may use psr and the sdk' => ['shell', 'src/Shell/A.php', self::plain('Shell', 'public function f(\Psr\Log\LoggerInterface $l): void { $l->info("x"); echo "ok"; }')];
        yield 'Config.php may read the environment' => ['shell', 'src/Shell/Config.php', self::plain('Shell', 'public function f(): mixed { return getenv("X"); }')];
        yield 'the shell may call a closure' => ['shell', 'src/Shell/A.php', self::plain('Shell', 'public function f(\Closure $c): mixed { return $c(); }')];
        yield 'the entry script may exit' => ['public', 'public/index.php', "<?php\n\ndeclare(strict_types=1);\n\nexit(0);\n"];
        yield 'a closure literal callback and php://memory in a test' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { array_map(static fn(int \$i): int => \$i, [1]); fopen('php://memory', 'w+b'); self::assertTrue(true); } }\n"];
        yield 'shipped-style test code' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nuse App\\Tests\\Support\\TempFiles;\nuse PHPUnit\\Framework\\Attributes\\DataProvider;\nuse PHPUnit\\Framework\\TestCase;\n\nfinal class ATest extends TestCase { #[DataProvider('d')] public function testX(int \$a): void { self::assertSame(\\count([\$a]), 1); \$p = TempFiles::path(); self::assertStringContainsString('x', sprintf('%s', 'x')); self::assertNotSame('', \$p); } public static function d(): iterable { yield [1]; } }\n"];
        yield 'a gate script may exit' => ['gate', 'gates/assert.php', "<?php\n\ndeclare(strict_types=1);\n\nexit(0);\n"];
        yield 'a test with an assertion' => ['test', 'tests/Unit/ATest.php', "<?php\n\ndeclare(strict_types=1);\n\nfinal class ATest { public function testX(): void { self::assertTrue(true); } }\n"];
    }

    /** @param string $rule */
    #[DataProvider('violations')]
    public function testThePolicyFlagsEverySpellingOfAViolation(string $kind, string $rel, string $source, string $rule): void
    {
        $found = ZoneScanner::scan($source, $kind, $rel);
        self::assertNotSame([], array_filter($found, static fn(string $m): bool => str_starts_with($m, $rule . ':')), 'expected a ' . $rule . ' finding, got: ' . implode(' | ', $found));
    }

    #[DataProvider('controls')]
    public function testTheControlsStayGreen(string $kind, string $rel, string $source): void
    {
        self::assertSame([], ZoneScanner::scan($source, $kind, $rel));
    }

    public function testEveryRuleHasACase(): void
    {
        $used = [];
        foreach (self::violations() as $case) {
            $used[$case[3]] = true;
        }
        $rules = array_keys($used);
        sort($rules);
        $all = self::ALL_RULES;
        sort($all);
        self::assertSame($all, $rules);
    }

    public function testTheWholeTreeIsClean(): void
    {
        $root = \dirname(__DIR__, 2);
        $map = ZoneScanner::classify($root);
        self::assertGreaterThanOrEqual(30, \count($map), 'an empty or unfound tree proves nothing');
        $kinds = array_count_values($map);
        self::assertGreaterThanOrEqual(7, $kinds['core'] ?? 0);
        self::assertGreaterThanOrEqual(4, $kinds['orchestration'] ?? 0);
        self::assertSame([], ZoneScanner::scanTree($root));
    }

    public function testOnlyTheConfigFileReadsTheProcessEnvironment(): void
    {
        $root = \dirname(__DIR__, 2);
        $readers = [];
        foreach (ZoneScanner::classify($root) as $rel => $kind) {
            if (\in_array($kind, ['core', 'orchestration', 'shell', 'public'], true) && str_contains((string) file_get_contents($root . '/' . $rel), 'getenv(')) {
                $readers[] = basename($rel);
            }
        }
        self::assertSame(['Config.php'], $readers);
    }
}
