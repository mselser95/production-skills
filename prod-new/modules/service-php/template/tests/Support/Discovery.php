<?php

declare(strict_types=1);

namespace App\Tests\Support;

use PhpParser\Node;
use PhpParser\NodeFinder;
use PhpParser\NodeTraverser;
use PhpParser\NodeVisitor\NameResolver;
use PhpParser\ParserFactory;

/**
 * Discovery by the real parser, in the PARENT: which test methods exist in tests/{Unit,Contract,Architecture}. The report of
 * a run must contain every one of them, passed (Verdict::discovery). Policy tooling: pinned by sha256, exempt from the test
 * allowlist.
 */
final class Discovery
{
    /** @return array<string, list<string>> class => public test methods (names starting with test, or #[Test]) */
    public static function methods(string $root): array
    {
        $out = [];
        $parser = (new ParserFactory())->createForNewestSupportedVersion();
        foreach (['Unit', 'Contract', 'Architecture'] as $lane) {
            $dir = $root . '/tests/' . $lane;
            if (!is_dir($dir)) {
                continue;
            }
            foreach (new \RecursiveIteratorIterator(new \RecursiveDirectoryIterator($dir, \FilesystemIterator::SKIP_DOTS)) as $f) {
                if (!$f instanceof \SplFileInfo || !str_ends_with($f->getFilename(), 'Test.php')) {
                    continue;
                }
                $ast = $parser->parse((string) file_get_contents($f->getPathname())) ?? [];
                (new NodeTraverser(new NameResolver()))->traverse($ast);
                foreach ((new NodeFinder())->findInstanceOf($ast, Node\Stmt\Class_::class) as $class) {
                    if ($class->isAbstract() || $class->isAnonymous() || $class->extends === null || $class->namespacedName === null) {
                        continue;
                    }
                    foreach ($class->getMethods() as $m) {
                        if ($m->isPublic() && !$m->isStatic() && (str_starts_with($m->name->toString(), 'test') || self::hasTestAttribute($m))) {
                            $out[$class->namespacedName->toString()][] = $m->name->toString();
                        }
                    }
                }
            }
        }
        ksort($out);

        return $out;
    }

    private static function hasTestAttribute(Node\Stmt\ClassMethod $m): bool
    {
        foreach ($m->attrGroups as $g) {
            foreach ($g->attrs as $a) {
                if ($a->name->toString() === 'PHPUnit\Framework\Attributes\Test') {
                    return true;
                }
            }
        }

        return false;
    }
}
