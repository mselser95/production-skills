<?php

declare(strict_types=1);

// verifies: observability_contract

namespace App\Tests\Contract;

use App\Tests\Support\Harness;
use PHPUnit\Framework\TestCase;
use Symfony\Component\Yaml\Yaml;

final class ObservabilityTest extends TestCase
{
    /** @return list<array<string, mixed>> */
    private static function manifest(string $file): array
    {
        $d = Yaml::parseFile(__DIR__ . '/../../observability/' . $file);
        self::assertIsArray($d);
        self::assertTrue(array_is_list($d));

        /** @var list<array<string, mixed>> $d */
        return $d;
    }

    /** @return array<string, array{type: string, labels: list<string>}> */
    private static function scrape(): array
    {
        $h = new Harness();
        $h->send('POST', '/v1/deposit', '{"id":"a","amount":9}', Harness::auth());
        $h->send('POST', '/v1/withdraw', '{"id":"b","amount":99}', Harness::auth());
        $text = (string) $h->send('GET', '/metrics')->getBody();
        $series = [];
        $types = [];
        foreach (explode("\n", trim($text)) as $line) {
            if (1 === preg_match('/\A# TYPE (\S+) (counter|gauge)\z/', $line, $m)) {
                $types[$m[1]] = $m[2];
                continue;
            }
            self::assertSame(1, preg_match('/\A([a-z_]+)(?:\{(.*)\})? (-?[0-9]+)\z/', $line, $m), 'exposition line: ' . $line);
            $labels = [];
            if ($m[2] !== '') {
                foreach (explode(',', $m[2]) as $pair) {
                    self::assertSame(1, preg_match('/\A([a-z_]+)="[^"\\\\]*"\z/', $pair, $p), $pair);
                    $labels[] = $p[1];
                }
            }
            $series[$m[1]] = ['type' => $types[$m[1]] ?? 'untyped', 'labels' => $labels];
        }

        return $series;
    }

    public function testARealMetricsScrapeExposesExactlyTheDeclaredSeriesAndLabels(): void
    {
        $declared = [];
        foreach (self::manifest('emitted-metrics.yaml') as $m) {
            self::assertIsString($m['name']);
            self::assertMatchesRegularExpression('/\Asvc_[a-z_]+\z/', $m['name']);
            self::assertIsString($m['type']);
            self::assertIsArray($m['labels']);
            $labels = [];
            foreach ($m['labels'] as $label) {
                self::assertIsString($label);
                $labels[] = $label;
            }
            sort($labels);
            $declared[$m['name']] = ['type' => $m['type'], 'labels' => $labels];
        }
        $actual = self::scrape();
        foreach ($actual as &$a) {
            sort($a['labels']);
        }
        unset($a);
        ksort($declared);
        ksort($actual);
        self::assertSame($declared, $actual);
    }

    public function testEveryDeclaredSpanIsEmittedByTheNamedFile(): void
    {
        $h = new Harness();
        $h->send('POST', '/v1/deposit', '{"id":"a","amount":9}', Harness::auth());
        $h->send('POST', '/v1/withdraw', '{"id":"b","amount":1}', Harness::auth());
        $emitted = array_map(static fn(): bool => true, $h->spanTraces());
        $declared = [];
        foreach (self::manifest('spans.yaml') as $s) {
            self::assertIsString($s['name']);
            self::assertIsString($s['emitted_by']);
            $declared[$s['name']] = true;
            $file = __DIR__ . '/../../' . explode(' ', $s['emitted_by'])[0];
            self::assertFileExists($file);
            $src = (string) file_get_contents($file);
            self::assertTrue(
                str_contains($src, "'" . $s['name'] . "'") || str_contains($src, "'svc.' . "),
                $s['name'] . ' is not in ' . $s['emitted_by'],
            );
        }
        ksort($declared);
        ksort($emitted);
        self::assertSame($declared, $emitted);
    }
}
