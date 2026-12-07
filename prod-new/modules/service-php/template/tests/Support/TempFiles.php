<?php

declare(strict_types=1);

namespace App\Tests\Support;

/**
 * The only way test code writes to the filesystem: marker files inside the system temp directory. Classified as policy
 * tooling (the scanner exempts it from the test-code write ban) and pinned by sha256 in the hermetic check.
 */
final class TempFiles
{
    public static function path(): string
    {
        return sys_get_temp_dir() . '/svc-test-' . bin2hex(random_bytes(8));
    }

    public static function touch(string $path): void
    {
        self::guard($path);
        touch($path);
    }

    public static function remove(string $path): void
    {
        self::guard($path);
        if (is_file($path)) {
            unlink($path);
        }
    }

    private static function guard(string $path): void
    {
        if (!str_starts_with($path, sys_get_temp_dir() . '/svc-test-') || str_contains($path, '..')) {
            throw new \InvalidArgumentException('TempFiles only touches its own files in the temp directory');
        }
    }
}
