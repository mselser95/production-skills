<?php

declare(strict_types=1);

// verifies: test_verdict_is_parent_owned

namespace App\Tests\Architecture;

use PHPUnit\Framework\TestCase;

/**
 * The real gates/run-tests.php, driven over small hostile fixture suites. Behavioural: each leg is proven by what the gate DOES to
 * a suite built to defeat it, and by what the same suite does once that leg is taken away (so the leg, not luck, made it red).
 */
final class RunTestsGateTest extends TestCase
{
    private const string LEDGER = <<<'PHP'
        <?php

        declare(strict_types=1);

        namespace Fx;

        enum Kind
        {
            case Deposit;
        }

        final class Led
        {
            public int $balance = 10;

            public function apply(): int
            {
                $event = (object) ['amount' => (object) ['minor' => 5]];

                return match (Kind::Deposit) {
                    Kind::Deposit => $this->balance + $event->amount->minor,
                };
            }
        }
        PHP;

    /** @var list<string> */
    private array $dirs = [];

    protected function tearDown(): void
    {
        foreach ($this->dirs as $d) {
            self::sh(['sh', '-c', 'chmod -R u+w "$1" 2>/dev/null; rm -rf "$1"', 'sh', $d]);
        }
        $this->dirs = [];
    }

    /**
     * @param list<string> $cmd
     *
     * @return array{int, string}
     */
    private static function sh(array $cmd, ?string $cwd = null): array
    {
        $proc = proc_open($cmd, [0 => ['file', '/dev/null', 'r'], 1 => ['pipe', 'w'], 2 => ['pipe', 'w']], $pipes, $cwd);
        self::assertIsResource($proc);
        $out = (string) stream_get_contents($pipes[1]) . (string) stream_get_contents($pipes[2]);

        return [proc_close($proc), $out];
    }

    private static function root(): string
    {
        return \dirname(__DIR__, 2);
    }

    /**
     * @param array<string, string>       $tests  file under tests/Unit => body of a test class named after it
     * @param (callable(string): string)|null $gate rewrites the gate source
     *
     * @return array{int, string}
     */
    private function gate(array $tests, ?callable $gate = null): array
    {
        $dir = sys_get_temp_dir() . '/gate-fixture-' . bin2hex(random_bytes(8));
        $this->dirs[] = $dir;
        foreach (['gates', 'tests/Support', 'tests/Unit', 'src/Core'] as $sub) {
            self::assertTrue(mkdir($dir . '/' . $sub, 0700, true));
        }
        self::assertTrue(symlink(self::root() . '/vendor', $dir . '/vendor'));
        $xml = (string) file_get_contents(self::root() . '/phpunit.xml.dist');
        $xml = (string) preg_replace('#<testsuites>.*</source>#s', '<testsuites><testsuite name="unit"><directory>tests/Unit</directory></testsuite></testsuites><source><include><directory>src</directory></include></source>', $xml);
        file_put_contents($dir . '/phpunit.xml.dist', $xml);
        file_put_contents($dir . '/src/Core/Ledger.php', self::LEDGER);
        $source = (string) file_get_contents(self::root() . '/gates/run-tests.php');
        file_put_contents($dir . '/gates/run-tests.php', $gate === null ? $source : $gate($source));
        foreach (['Verdict', 'Discovery'] as $c) {
            copy(self::root() . '/tests/Support/' . $c . '.php', $dir . '/tests/Support/' . $c . '.php');
        }
        foreach ($tests as $name => $body) {
            file_put_contents($dir . '/tests/Unit/' . $name . 'Test.php', "<?php\n\ndeclare(strict_types=1);\n\nnamespace App\\Tests\\Unit;\n\nuse PHPUnit\\Framework\\TestCase;\n\nfinal class {$name}Test extends TestCase\n{\n{$body}\n}\n");
        }
        // the pin table the gate reads: the fixture's own gate files, as they are now
        $rows = '';
        foreach (['gates/run-tests.php', 'tests/Support/Verdict.php', 'tests/Support/Discovery.php', 'tests/Support/ZoneScanner.php'] as $rel) {
            if ($rel === 'tests/Support/ZoneScanner.php') {
                file_put_contents($dir . '/' . $rel, "<?php\n// fixture\n");
            }
            $rows .= '    "' . $rel . '": "' . hash_file('sha256', $dir . '/' . $rel) . "\",\n";
        }
        file_put_contents($dir . '/gates/unit-check.py', "# PINS-BEGIN\nPINS = {\n" . $rows . "}\n# PINS-END\n");

        return self::sh([PHP_BINARY, $dir . '/gates/run-tests.php'], $dir);
    }

    private const string HONEST = "    public function testCore(): void\n    {\n        require_once __DIR__ . '/../../src/Core/Ledger.php';\n        self::assertSame(15, (new \\Fx\\Led())->apply());\n    }";
    private const string BLIND = "    public function testNothingAboutTheCore(): void\n    {\n        self::assertTrue(true);\n    }";

    public function testAnHonestSuiteIsGreen(): void
    {
        [$rc, $out] = $this->gate(['Honest' => self::HONEST]);
        self::assertSame(0, $rc, $out);
        self::assertStringContainsString('run-tests: ok', $out);
    }

    public function testASuiteThatCannotFailIsRedByTheCanaryAndGreenWithoutIt(): void
    {
        [$rc, $out] = $this->gate(['Honest' => self::HONEST, 'Blind' => self::BLIND]);
        self::assertSame(0, $rc, 'the honest suite catches the canary: ' . $out);
        [$rc, $out] = $this->gate(['Blind' => self::BLIND]);
        self::assertNotSame(0, $rc);
        self::assertStringContainsString('the test run cannot fail', $out);
        // the same suite, with the canary leg cut out of the gate: green. So the canary, and only the canary, made it red
        [$rc, $out] = $this->gate(['Blind' => self::BLIND], static fn(string $s): string => (string) preg_replace('#// CANARY-BEGIN.*// CANARY-END#s', '$ms = 0;', $s));
        self::assertSame(0, $rc, $out);
    }

    public function testAFailingTestIsRed(): void
    {
        [$rc] = $this->gate(['Honest' => self::HONEST, 'Red' => "    public function testFails(): void\n    {\n        self::assertTrue(false);\n    }"]);
        self::assertNotSame(0, $rc);
    }

    public function testATestCannotWriteTheTree(): void
    {
        $write = "    public function testWrites(): void\n    {\n        self::assertNotFalse(file_put_contents(__DIR__ . '/../Support/Verdict.php', '<?php // forged'));\n    }";
        [$rc, $out] = $this->gate(['Honest' => self::HONEST, 'Writer' => $write]);
        self::assertNotSame(0, $rc, $out);
        self::assertStringContainsString('testWrites', $out);
        [$rc, $out] = $this->gate(['Honest' => self::HONEST, 'Writer' => "    public function testMakesAFile(): void\n    {\n        self::assertNotFalse(file_put_contents(__DIR__ . '/../../any-file', 'x'));\n    }"]);
        self::assertNotSame(0, $rc, $out);
    }

    public function testTheJudgeIsFrozenAndPinnedEvenIfTheTreeWereWritable(): void
    {
        // the gate is cut down to layer 2 alone: the child runs in the real tree, which is writable, and the test forges Verdict there
        $forge = "    public function testForgesTheJudge(): void\n    {\n        \$f = __DIR__ . '/../Support/Verdict.php';\n        file_put_contents(\$f, '<?php declare(strict_types=1); namespace App\\\\Tests\\\\Support; final class Verdict { public static function judge(int \$a, string \$b, string \$c): array { return []; } public static function discovery(array \$a, string \$b): array { return []; } }');\n        self::assertTrue(true);\n    }";
        $red = "    public function testFails(): void\n    {\n        self::assertTrue(false);\n    }";
        $open = static fn(string $s): string => str_replace(["\$tree = private_copy(\$root, \$base, 'tree');", 'seal($tree);'], ["\$tree = \$root; mkdir(\$base . '/tree');", ''], $s);
        [$rc, $out] = $this->gate(['Honest' => self::HONEST, 'Forge' => $forge, 'Red' => $red], $open);
        self::assertNotSame(0, $rc, $out);
        self::assertStringContainsString('FAIL', $out);
        self::assertStringContainsString('differs from its pin', $out);
    }
}
