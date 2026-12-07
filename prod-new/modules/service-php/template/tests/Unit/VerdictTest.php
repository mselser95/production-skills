<?php

declare(strict_types=1);

// verifies: test_verdict_is_parent_owned

namespace App\Tests\Unit;

use App\Tests\Support\Verdict;
use PHPUnit\Framework\TestCase;

final class VerdictTest extends TestCase
{
    private static function junit(int $tests = 3, int $assertions = 5, int $errors = 0, int $failures = 0, int $skipped = 0): string
    {
        return '<?xml version="1.0"?><testsuites><testsuite name="all" tests="' . $tests . '" assertions="' . $assertions . '" errors="' . $errors . '" failures="' . $failures . '" skipped="' . $skipped . '"/></testsuites>';
    }

    private const string OK = "PHPUnit 12\n\nOK (3 tests, 5 assertions)\n";

    public function testAGreenRunIsGreen(): void
    {
        self::assertSame([], Verdict::judge(0, self::OK, self::junit()));
    }

    public function testEveryThresholdIsEnforced(): void
    {
        self::assertContains('exit status 1', Verdict::judge(1, self::OK, self::junit()));
        self::assertContains('no tests ran', Verdict::judge(0, "OK (0 tests, 5 assertions)\n", self::junit(0, 5)));
        self::assertContains('no assertions ran', Verdict::judge(0, "OK (3 tests, 0 assertions)\n", self::junit(3, 0)));
        self::assertContains('1 errors in the report', Verdict::judge(0, self::OK, self::junit(errors: 1)));
        self::assertContains('2 failures in the report', Verdict::judge(0, self::OK, self::junit(failures: 2)));
        self::assertContains('1 skipped in the report', Verdict::judge(0, self::OK, self::junit(skipped: 1)));
    }

    public function testTheReportMustExistAndAgreeWithTheConsole(): void
    {
        self::assertContains('the JUnit report is missing or unreadable', Verdict::judge(0, self::OK, ''));
        self::assertContains('the JUnit report is missing or unreadable', Verdict::judge(0, self::OK, 'not xml'));
        $bad = Verdict::judge(0, self::OK, self::junit(9, 5));
        self::assertNotSame([], $bad);
        self::assertStringContainsString('disagree', implode('|', $bad));
    }

    public function testAForgedSuccessAfterARealFailureIsRefused(): void
    {
        // exit status forced to 0 and a forged report, but the console still carries the runner's own FAILURES! block
        $console = "FAILURES!\nTests: 3, Assertions: 5, Failures: 2.\nOK (3 tests, 5 assertions)\n";
        self::assertContains('the console summary reports a problem', Verdict::judge(0, $console, self::junit()));
        self::assertNotSame([], Verdict::judge(0, "OK (3 tests, 5 assertions)\nOK (3 tests, 5 assertions)\n", self::junit()));
        self::assertNotSame([], Verdict::judge(0, "no summary at all\n", self::junit()));
    }

    private static function wrap(string $cases): string
    {
        return '<testsuites><testsuite name="a" tests="2">' . $cases . '</testsuite></testsuites>';
    }

    public function testDiscoveryRequiresEveryDiscoveredTestInTheReportAndPassed(): void
    {
        $ok = '<testcase name="testA" class="X\\T"/><testcase name="testB with data set #0" class="X\\T"/><testcase name="testB with data set #1" class="X\\T"/>';
        self::assertSame([], Verdict::discovery(['X\\T' => ['testA', 'testB']], self::wrap($ok)));
        self::assertContains('the report lacks the discovered test X\\T::testC', Verdict::discovery(['X\\T' => ['testA', 'testB', 'testC']], self::wrap($ok)));
        self::assertContains('the report lacks the discovered test Y\\U::testA', Verdict::discovery(['Y\\U' => ['testA']], self::wrap($ok)));
        $failed = '<testcase name="testA" class="X\\T"><failure>x</failure></testcase>';
        self::assertContains('X\\T::testA did not pass', Verdict::discovery(['X\\T' => ['testA']], self::wrap($failed)));
        $skipped = '<testcase name="testA" class="X\\T"><skipped/></testcase>';
        self::assertContains('X\\T::testA did not pass', Verdict::discovery(['X\\T' => ['testA']], self::wrap($skipped)));
        self::assertContains('no test methods were discovered', Verdict::discovery([], self::wrap($ok)));
        self::assertSame(['no readable report to compare with the discovered tests'], Verdict::discovery(['X\\T' => ['testA']], ''));
    }
}
