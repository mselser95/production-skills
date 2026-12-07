<?php

declare(strict_types=1);

namespace App\Tests\Support;

use PhpParser\Node;
use PhpParser\NodeTraverser;
use PhpParser\NodeVisitor\NameResolver;
use PhpParser\NodeVisitorAbstract;
use PhpParser\ParserFactory;

/** Parses PHP source and reports every class-like name, called function and dynamic construct it uses. */
final class ZoneScanner
{
    /** @return array{classes: list<string>, functions: list<string>, dynamic: list<string>, floats: int, env: int} */
    public static function scan(string $source): array
    {
        $ast = (new ParserFactory())->createForNewestSupportedVersion()->parse($source) ?? [];
        $visitor = new class extends NodeVisitorAbstract {
            /** @var list<string> */
            public array $classes = [];
            /** @var list<string> */
            public array $functions = [];
            /** @var list<string> */
            public array $dynamic = [];
            public int $floats = 0;
            public int $env = 0;

            public function enterNode(Node $node): null
            {
                if ($node instanceof Node\Expr\FuncCall) {
                    if ($node->name instanceof Node\Name) {
                        $name = $node->name->toString();
                        $this->functions[] = ltrim($name, '\\');
                        if (strtolower(ltrim($name, '\\')) === 'getenv') {
                            ++$this->env;
                        }
                    } else {
                        $this->dynamic[] = 'variable function call';
                    }

                    return null;
                }
                $parent = $node->getAttribute('parent');
                if ($node instanceof Node\Name && !($parent instanceof Node\Expr\ConstFetch) && !($parent instanceof Node\Stmt\Namespace_)) {
                    $resolved = $node->getAttribute('resolvedName');
                    $name = $resolved instanceof Node\Name ? $resolved->toString() : $node->toString();
                    if (!\in_array(strtolower($name), ['self', 'static', 'parent'], true)) {
                        $this->classes[] = ltrim($name, '\\');
                    }
                }
                if ($node instanceof Node\Expr\New_ && !$node->class instanceof Node\Name && !$node->class instanceof Node\Stmt\Class_) {
                    $this->dynamic[] = 'new by variable name';
                }
                if ($node instanceof Node\Expr\Eval_ || $node instanceof Node\Expr\Include_) {
                    $this->dynamic[] = 'eval/include';
                }
                if ($node instanceof Node\Scalar\Float_ || ($node instanceof Node\Identifier && strtolower($node->name) === 'float')) {
                    ++$this->floats;
                }
                if ($node instanceof Node\Expr\Variable && \is_string($node->name) && \in_array($node->name, ['_ENV', '_SERVER', 'GLOBALS'], true)) {
                    ++$this->env;
                }

                return null;
            }
        };
        $parents = new class extends NodeVisitorAbstract {
            /** @var list<Node> */
            private array $stack = [];

            public function enterNode(Node $node): null
            {
                if ($this->stack !== []) {
                    $node->setAttribute('parent', $this->stack[array_key_last($this->stack)]);
                }
                $this->stack[] = $node;

                return null;
            }

            public function leaveNode(Node $node): null
            {
                array_pop($this->stack);

                return null;
            }
        };
        $traverser = new NodeTraverser(new NameResolver(), $parents, $visitor);
        $traverser->traverse($ast);

        return ['classes' => $visitor->classes, 'functions' => $visitor->functions, 'dynamic' => $visitor->dynamic, 'floats' => $visitor->floats, 'env' => $visitor->env];
    }

    /** @return list<string> every .php file under $dir, sorted */
    public static function files(string $dir): array
    {
        $out = [];
        $it = new \RecursiveIteratorIterator(new \RecursiveDirectoryIterator($dir, \FilesystemIterator::SKIP_DOTS));
        foreach ($it as $f) {
            if ($f instanceof \SplFileInfo && $f->isFile() && $f->getExtension() === 'php') {
                $out[] = $f->getPathname();
            }
        }
        sort($out);

        return $out;
    }
}
