<?php

declare(strict_types=1);

namespace App\Tests\Support;

/**
 * The verdict of a test run, decided by the PARENT process (gates/run-tests.php) from three channels that test code cannot
 * all forge: the exit status, the console summary PHPUnit printed to a pipe the parent reads, and the JUnit report written
 * to a directory the parent created (path never handed to the tests). Any disagreement or any bad count is a failure.
 * Pinned by sha256 in the hermetic check.
 */
final class Verdict
{
    /** @return list<string> reasons the run is NOT green; empty = green */
    public static function judge(int $status, string $console, string $junit): array
    {
        $bad = [];
        if ($status !== 0) {
            $bad[] = 'exit status ' . $status;
        }
        if (1 === preg_match('/^(FAILURES!|ERRORS!|WARNINGS!|OK, but|No tests executed)/m', $console)) {
            $bad[] = 'the console summary reports a problem';
        }
        $ok = [];
        preg_match_all('/^OK \((\d+) tests?, (\d+) assertions?\)$/m', $console, $ok);
        if (\count($ok[0]) !== 1) {
            $bad[] = 'the console must hold exactly one "OK (n tests, m assertions)" line, found ' . \count($ok[0]);
        }
        $report = self::report($junit);
        if ($report === null) {
            $bad[] = 'the JUnit report is missing or unreadable';

            return $bad;
        }
        if ($report['tests'] < 1) {
            $bad[] = 'no tests ran';
        }
        if ($report['assertions'] < 1) {
            $bad[] = 'no assertions ran';
        }
        foreach (['errors', 'failures', 'skipped'] as $k) {
            if ($report[$k] > 0) {
                $bad[] = $report[$k] . ' ' . $k . ' in the report';
            }
        }
        if (\count($ok[0]) === 1 && ((int) $ok[1][0] !== $report['tests'] || (int) $ok[2][0] !== $report['assertions'])) {
            $bad[] = 'console totals (' . $ok[1][0] . ' tests, ' . $ok[2][0] . ' assertions) disagree with the report (' . $report['tests'] . ', ' . $report['assertions'] . ')';
        }

        return $bad;
    }

    /**
     * Every discovered test method must appear in the report (data sets expand a method, never replace it) and must not have
     * failed, errored, been skipped or warned.
     *
     * @param array<string, list<string>> $expected class => methods, from Discovery::methods
     *
     * @return list<string>
     */
    public static function discovery(array $expected, string $junit): array
    {
        $previous = libxml_use_internal_errors(true);
        $xml = $junit === '' ? false : simplexml_load_string($junit);
        libxml_clear_errors();
        libxml_use_internal_errors($previous);
        if ($xml === false) {
            return ['no readable report to compare with the discovered tests'];
        }
        $seen = [];
        $nodes = $xml->xpath('//testcase');
        foreach (\is_array($nodes) ? $nodes : [] as $case) {
            $class = (string) ($case['class'] ?? $case['classname'] ?? '');
            $name = (string) $case['name'];
            $base = (string) preg_replace('/ with data set .*\z/s', '', $name);
            $defects = $case->xpath('./failure|./error|./skipped|./warning');
            $bad = \is_array($defects) && $defects !== [];
            $seen[$class][$base] = ($seen[$class][$base] ?? true) && !$bad;
        }
        $problems = [];
        $count = 0;
        foreach ($expected as $class => $methods) {
            foreach ($methods as $method) {
                ++$count;
                if (!isset($seen[$class][$method])) {
                    $problems[] = 'the report lacks the discovered test ' . $class . '::' . $method;
                } elseif ($seen[$class][$method] !== true) {
                    $problems[] = $class . '::' . $method . ' did not pass';
                }
            }
        }
        if ($count < 1) {
            $problems[] = 'no test methods were discovered';
        }

        return \array_slice($problems, 0, 5);
    }

    /** @return array{tests: int, assertions: int, errors: int, failures: int, skipped: int}|null */
    private static function report(string $junit): ?array
    {
        $previous = libxml_use_internal_errors(true);
        $xml = $junit === '' ? false : simplexml_load_string($junit);
        libxml_clear_errors();
        libxml_use_internal_errors($previous);
        if ($xml === false) {
            return null;
        }
        $suites = [];
        if ($xml->getName() === 'testsuite') {
            $suites[] = $xml;
        } else {
            $kids = $xml->xpath('./testsuite');
            foreach (\is_array($kids) ? $kids : [] as $child) {
                $suites[] = $child;
            }
        }
        $sum = ['tests' => 0, 'assertions' => 0, 'errors' => 0, 'failures' => 0, 'skipped' => 0];
        foreach ($suites as $suite) {
            foreach (array_keys($sum) as $k) {
                $sum[$k] += (int) $suite[$k];
            }
        }

        return $sum;
    }
}
