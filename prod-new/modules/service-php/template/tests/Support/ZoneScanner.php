<?php

declare(strict_types=1);

namespace App\Tests\Support;

use PhpParser\Node;
use PhpParser\NodeTraverser;
use PhpParser\NodeVisitor\NameResolver;
use PhpParser\NodeVisitorAbstract;
use PhpParser\ParserFactory;

/**
 * The source policy, enforced with PHP's own tokenizer and php-parser (never a lexer of ours). Pinned by sha256 in the
 * hermetic check: a change here is a deliberate change of policy.
 *
 * Kinds: core and orchestration are an ALLOWLIST (permitted functions, classes and language constructs; everything else
 * fails); shell and public may use their libraries but never read the environment outside src/Shell/Config.php; test
 * and gate files may not make a run exit green; every PHP file opens with declare(strict_types=1) and carries no
 * suppression. Rule ids are the first word of every message. Env ZONE_NEUTER=<rule> switches one rule off (the neuter
 * proof of tests/Architecture/BoundariesTest.php).
 */
final class ZoneScanner
{
    /** Pure builtins permitted in core and orchestration. */
    public const array PURE_FUNCTIONS = ['abs', 'array_is_list', 'array_key_last', 'array_keys', 'array_merge', 'array_slice', 'array_values', 'count', 'ctype_digit', 'explode', 'implode', 'in_array', 'intdiv', 'is_array', 'is_bool', 'is_int', 'is_object', 'is_string', 'max', 'min', 'preg_match', 'sprintf', 'str_contains', 'str_ends_with', 'str_starts_with', 'strlen'];
    /** Global classes that may be NAMED in core and orchestration (types, catch, extends). */
    public const array GLOBAL_TYPES = ['DomainException', 'InvalidArgumentException', 'LogicException', 'RuntimeException', 'Stringable', 'Throwable', 'Countable'];
    /** Global classes that may be INSTANTIATED there (exceptions only). */
    public const array GLOBAL_NEW = ['DomainException', 'InvalidArgumentException', 'LogicException', 'RuntimeException'];
    public const array RUNTIME_CONTROL = ['error_reporting', 'ini_set', 'ini_alter', 'ini_restore', 'set_error_handler', 'restore_error_handler', 'set_exception_handler', 'restore_exception_handler', 'assert_options', 'putenv', 'set_time_limit'];
    public const array ENV_NAMES = ['getenv', 'putenv', 'ini_get', 'get_cfg_var', 'apache_getenv', 'apache_setenv'];
    public const array SUPERGLOBALS = ['_ENV', '_SERVER', '_REQUEST', '_SESSION', '_GET', '_POST', '_COOKIE', '_FILES', 'GLOBALS'];
    /** Never callable from a test: dynamic dispatch, callbacks, process control, filesystem writes, subprocesses. */
    public const array TEST_FORBIDDEN = ['call_user_func', 'call_user_func_array', 'forward_static_call', 'forward_static_call_array', 'register_shutdown_function', 'register_tick_function', 'ob_start', 'header_register_callback', 'spl_autoload_register', 'file_put_contents', 'fwrite', 'fputs', 'unlink', 'rename', 'copy', 'mkdir', 'rmdir', 'touch', 'chmod', 'symlink', 'link', 'tempnam', 'tmpfile', 'ftruncate', 'popen', 'proc_open', 'exec', 'shell_exec', 'system', 'passthru', 'posix_kill', 'is_callable'];
    /** TEST ALLOWLIST (frozen: generated from what the shipped tests use, then curated). Anything else in a test file fails. */
    public const array TEST_FUNCTIONS = ['abs', 'assert', 'preg_replace', 'array_combine', 'array_count_values', 'array_filter', 'array_flip', 'array_is_list', 'array_key_exists', 'array_key_first', 'array_key_last', 'array_keys', 'array_map', 'array_merge', 'array_pop', 'array_reverse', 'array_search', 'array_slice', 'array_sum', 'array_unique', 'array_values', 'basename', 'bin2hex', 'count', 'ctype_digit', 'dirname', 'explode', 'file_get_contents', 'fopen', 'implode', 'in_array', 'intdiv', 'is_array', 'is_bool', 'is_dir', 'is_file', 'is_int', 'is_null', 'is_numeric', 'is_object', 'is_string', 'json_decode', 'json_encode', 'ksort', 'libxml_clear_errors', 'libxml_use_internal_errors', 'ltrim', 'max', 'mb_strlen', 'min', 'preg_match', 'preg_match_all', 'preg_quote', 'random_bytes', 'range', 'rewind', 'rtrim', 'simplexml_load_string', 'sort', 'sprintf', 'str_contains', 'str_ends_with', 'str_pad', 'str_repeat', 'str_replace', 'str_starts_with', 'stream_get_contents', 'strlen', 'strtolower', 'strtoupper', 'substr', 'sys_get_temp_dir', 'trim', 'ucfirst', 'var_export'];
    public const array TEST_CONSTANTS = ['true', 'false', 'null', 'JSON_THROW_ON_ERROR', 'PHP_INT_MAX', 'PHP_INT_MIN', 'PHP_EOL'];
    /** Class-like names a test may mention: prefixes (the unit's own namespaces and its libraries) and exact names. */
    public const array TEST_CLASS_PREFIXES = ['App\\'];
    /** Methods a test may never call, on any class: they write files, redirect output or load external entities. */
    public const array TEST_FORBIDDEN_METHODS = ['createstreamfromfile', 'createstreamfromresource', 'createuploadedfile', 'expectoutputstring', 'expectoutputregex', 'setoutputcallback', 'loadxml', 'loadhtml', 'loadhtmlfile', 'load', 'save', 'savexml'];
    public const array TEST_CLASSES = ['Symfony\\Component\\Yaml\\Yaml', 'Nyholm\\Psr7\\ServerRequest', 'Nyholm\\Psr7\\Response', 'OpenTelemetry\\SDK\\Trace\\SpanExporter\\InMemoryExporter', 'OpenTelemetry\\SDK\\Trace\\ImmutableSpan', 'Psr\\Http\\Message\\ResponseInterface', 'Psr\\Http\\Message\\ServerRequestInterface', 'Psr\\Http\\Server\\RequestHandlerInterface', 'Eris\\Generators', 'Eris\\TestTrait', 'Eris\\Generator\\SequenceGenerator', 'PHPUnit\\Framework\\TestCase', 'PHPUnit\\Framework\\Assert', 'Closure', 'Throwable', 'Stringable', 'Countable', 'InvalidArgumentException', 'DomainException', 'RuntimeException', 'LogicException', 'Exception'];
    public const array TEST_ATTRIBUTES = ['PHPUnit\\Framework\\Attributes\\DataProvider', 'PHPUnit\\Framework\\Attributes\\Test', 'PHPUnit\\Framework\\Attributes\\TestDox', 'PHPUnit\\Framework\\Attributes\\TestWith'];
    /** Functions that take a callback, and the position of that argument: it must be a closure literal. */
    public const array CALLBACK_POSITION = ['array_map' => 0, 'array_filter' => 1, 'array_walk' => 1, 'array_reduce' => 1, 'usort' => 1, 'uasort' => 1, 'uksort' => 1, 'iterator_apply' => 1];
    public const array ENV_CONSTANTS = ['PHP_OS', 'PHP_OS_FAMILY', 'PHP_VERSION', 'PHP_VERSION_ID', 'PHP_MAJOR_VERSION', 'PHP_MINOR_VERSION', 'PHP_BINARY', 'DIRECTORY_SEPARATOR', 'PATH_SEPARATOR', 'PHP_SAPI'];
    public const array ENV_METHODS = ['gettraceasstring', 'gettrace', 'getfile', 'getline'];
    public const array GLOBAL_DEFINERS = ['define', 'function_exists', 'class_alias'];
    public const array SKIP_METHODS = ['marktestskipped', 'marktestincomplete', 'expectnottoperformassertions'];
    public const array SKIP_ATTRIBUTES = ['DoesNotPerformAssertions', 'WithoutErrorHandler', 'IgnoreDeprecations', 'IgnorePhpunitWarnings', 'IgnorePhpunitDeprecations', 'RunInSeparateProcess', 'RunTestsInSeparateProcesses', 'Large', 'Medium'];
    public const string SUPPRESS = '/phpstan-?\s*ignore|@phpstan-|psalm-suppress|codeCoverageIgnore|infection-ignore|@noinspection|php-cs-fixer:\s*(ignore|disable)|@formatter|@SuppressWarnings|@codingStandard|@mago|@requires|@doesNotPerformAssertions|@runInSeparateProcess|@preserveGlobalState|@ignoreDeprecations|@large|@medium/i';

    /** @return list<string> `<rule>: <detail>` */
    public static function scan(string $source, string $kind, string $rel = ''): array
    {
        $neuter = getenv('ZONE_NEUTER');
        $out = [];
        $add = static function (string $rule, string $detail) use (&$out, $neuter): void {
            if ($neuter !== $rule) {
                $out[] = $rule . ': ' . $detail;
            }
        };
        try {
            $tokens = \PhpToken::tokenize($source);
            $ast = (new ParserFactory())->createForNewestSupportedVersion()->parse($source) ?? [];
        } catch (\Throwable $e) {
            return ['unparsable: ' . $e->getMessage()];
        }
        foreach ($tokens as $t) {
            if (($t->id === T_COMMENT || $t->id === T_DOC_COMMENT) && 1 === preg_match(self::SUPPRESS, $t->text)) {
                $add('suppression', 'a suppression or test-skipping marker in a comment: ' . substr(trim($t->text), 0, 50));
            }
        }
        $first = $ast[0] ?? null;
        $strict = $first instanceof Node\Stmt\Declare_ && \count($first->declares) === 1
            && $first->declares[0]->key->toString() === 'strict_types'
            && $first->declares[0]->value instanceof Node\Scalar\Int_ && $first->declares[0]->value->value === 1;
        if (!$strict) {
            $add('strict-types', 'the first statement must be declare(strict_types=1)');
        }
        $isSource = \in_array($kind, ['core', 'orchestration', 'shell', 'public'], true);
        $prefixes = match ($kind) {
            'core' => ['App\\Core\\'],
            'orchestration' => ['App\\Core\\', 'App\\Orchestration\\'],
            'shell' => ['App\\Core\\', 'App\\Orchestration\\', 'App\\Shell\\', 'Psr\\', 'OpenTelemetry\\', 'Nyholm\\'],
            default => null,
        };
        $namespaces = array_values(array_filter($ast, static fn(Node $n): bool => $n instanceof Node\Stmt\Namespace_));
        if (($isSource || $kind === 'test') && \count($namespaces) > 0) {
            if (\count($namespaces) > 1 || $namespaces[0]->getAttribute('kind') === Node\Stmt\Namespace_::KIND_BRACED) {
                $add('namespace-path', 'exactly one non-bracketed namespace declaration per file');
            }
        }
        if ($isSource && str_starts_with($rel, 'src/') && \count(explode('/', $rel)) > 2) {
            $want = 'App\\' . implode('\\', \array_slice(explode('/', $rel), 1, -1));
            $ns = \count($namespaces) === 1 ? $namespaces[0]->name?->toString() : null;
            if ($ns !== $want) {
                $add('namespace-path', 'namespace ' . var_export($ns, true) . ' does not follow its path (' . $want . ')');
            }
        }
        $visitor = new class ($kind, $rel === 'src/Shell/Config.php', $isSource, $prefixes, $add, str_ends_with($rel, 'Test.php')) extends NodeVisitorAbstract {
            /** @var list<Node> */
            private array $stack = [];

            /**
             * @param list<string>|null              $prefixes
             * @param \Closure(string, string): void $add
             */
            public function __construct(
                private readonly string $kind,
                private readonly bool $isConfig,
                private readonly bool $isSource,
                private readonly ?array $prefixes,
                private readonly \Closure $add,
                private readonly bool $testFile = false,
            ) {}

            public function enterNode(Node $node): null
            {
                $add = $this->add;
                $parent = $this->stack === [] ? null : $this->stack[array_key_last($this->stack)];
                $this->stack[] = $node;
                $pure = $this->kind === 'core' || $this->kind === 'orchestration';
                if (!\in_array($this->kind, ['gate', 'stub', 'tool'], true)) {
                    $isDefinition = $node instanceof Node\Stmt\Function_ || $node instanceof Node\Stmt\Const_
                        || ($node instanceof Node\Expr\FuncCall && $node->name instanceof Node\Name && \in_array(strtolower($node->name->getLast()), ZoneScanner::GLOBAL_DEFINERS, true));
                    if ($isDefinition) {
                        $add('global-definition', 'a function or constant definition (or define/function_exists/class_alias) outside the allowlist, which is empty');
                    }
                }
                if ($this->kind === 'test') {
                    $this->test($node, $parent);
                }
                if ($node instanceof Node\Expr\ErrorSuppress) {
                    $add('error-silence', 'the @ operator');
                }
                if ($node instanceof Node\Expr\Exit_ && !\in_array($this->kind, ['gate', 'public'], true)) {
                    $add($this->kind === 'test' ? 'test-exit' : 'purity-node', 'exit/die');
                }
                if ($node instanceof Node\Expr\FuncCall) {
                    if ($node->name instanceof Node\Name) {
                        $name = strtolower($node->name->getLast());
                        if (\in_array($name, ZoneScanner::RUNTIME_CONTROL, true)) {
                            $add('runtime-control', $name . '() changes the runtime or the environment');
                        }
                        if (\in_array($name, ZoneScanner::ENV_NAMES, true) && $this->isSource && !$this->isConfig) {
                            $add('env-read', $name . '() outside src/Shell/Config.php');
                        }
                        if ($name === 'register_shutdown_function' && ($this->kind === 'test' || $this->kind === 'gate')) {
                            $add('test-exit', 'register_shutdown_function can turn a failed run green');
                        }
                        if ($pure && (\count($node->name->getParts()) > 1 || !\in_array($name, ZoneScanner::PURE_FUNCTIONS, true))) {
                            $add('purity-call', $name . '() is not in the permitted pure functions');
                        }
                    } elseif ($pure) {
                        $add('dynamic-name', 'a variable function call');
                    }
                }
                if ($node instanceof Node\Expr\Variable) {
                    if (!\is_string($node->name)) {
                        $add('dynamic-name', 'a variable variable');
                    } elseif (\in_array($node->name, ZoneScanner::SUPERGLOBALS, true) && $this->isSource && !$this->isConfig) {
                        $add('env-read', 'superglobal $' . $node->name);
                    }
                }
                if ($node instanceof Node\Scalar\String_ && $this->isSource && !$this->isConfig && \in_array(strtolower($node->value), ZoneScanner::ENV_NAMES, true)) {
                    $add('env-read', 'the name of an environment function as a string (a callable)');
                }
                if ($node instanceof Node\Expr\BinaryOp\Concat && ($this->isSource || $this->kind === 'test') && $node->left instanceof Node\Scalar\String_ && $node->right instanceof Node\Scalar\String_) {
                    $add('constant-concat', 'two literals concatenated (builds a callable or class name past the literal checks)');
                }
                if (($this->kind === 'test' || $this->kind === 'gate')) {
                    if (($node instanceof Node\Expr\MethodCall || $node instanceof Node\Expr\StaticCall) && $node->name instanceof Node\Identifier && \in_array(strtolower($node->name->name), ZoneScanner::SKIP_METHODS, true)) {
                        $add('test-skip', $node->name->name . '() lets a test pass without asserting');
                    }
                    if ($node instanceof Node\Attribute) {
                        $n = $node->name->getLast();
                        if (str_starts_with($n, 'Requires') || \in_array($n, ZoneScanner::SKIP_ATTRIBUTES, true)) {
                            $add('test-skip', 'the attribute #[' . $n . '] skips or relaxes a test');
                        }
                    }
                }
                if ($pure) {
                    $this->pure($node, $parent);
                } elseif ($this->prefixes !== null && $node instanceof Node\Name && $this->isClassName($node, $parent)) {
                    $name = $this->resolved($node);
                    if (str_contains($name, '\\') && !$this->inZone($name)) {
                        $add('zones', 'depends on ' . $name);
                    }
                }

                return null;
            }

            public function leaveNode(Node $node): null
            {
                array_pop($this->stack);

                return null;
            }

            /** @return array<Node\Arg|Node\VariadicPlaceholder> */
            private static function args(Node $call): array
            {
                if (($call instanceof Node\Expr\FuncCall || $call instanceof Node\Expr\MethodCall || $call instanceof Node\Expr\StaticCall || $call instanceof Node\Expr\NullsafeMethodCall) && !$call->isFirstClassCallable()) {
                    return $call->getArgs();
                }

                return [];
            }

            /** Test code is an ALLOWLIST: every function, class, constant, attribute and construct must be named in ZoneScanner::TEST_*. */
            private function test(Node $node, ?Node $parent): void
            {
                $add = $this->add;
                if (($node instanceof Node\Expr\FuncCall || $node instanceof Node\Expr\MethodCall || $node instanceof Node\Expr\StaticCall || $node instanceof Node\Expr\NullsafeMethodCall) && $node->isFirstClassCallable()) {
                    $add('test-dynamic', 'first-class callable syntax f(...) in a test');
                }
                if ($node instanceof Node\Expr\FuncCall) {
                    if (!$node->name instanceof Node\Name) {
                        $add('dynamic-name', 'a variable function call in a test');
                    } else {
                        $n = strtolower($node->name->getLast());
                        $args = self::args($node);
                        if (!\in_array($n, ZoneScanner::TEST_FUNCTIONS, true) && $n !== 'getenv' || \count($node->name->getParts()) > 1 && !$node->name->isFullyQualified()) {
                            $add('test-dynamic', $n . '() is not on the test allowlist');
                        }
                        if (isset(ZoneScanner::CALLBACK_POSITION[$n])) {
                            $cb = ($args[ZoneScanner::CALLBACK_POSITION[$n]] ?? null);
                            if (!$cb instanceof Node\Arg || !($cb->value instanceof Node\Expr\Closure || $cb->value instanceof Node\Expr\ArrowFunction)) {
                                $add('test-dynamic', $n . '() takes a callback that is not a closure literal (a string or array callable can name any function)');
                            }
                        }
                        if ($n === 'simplexml_load_string' && \count($args) !== 1) {
                            $add('test-dynamic', 'simplexml_load_string() in a test takes the string only (libxml flags load entities and network resources)');
                        }
                        if ($n === 'getenv') {
                            $t = ($args[0] ?? null);
                            $v = $t instanceof Node\Arg ? $t->value : null;
                            if (!$v instanceof Node\Scalar\String_ || $v->value !== 'PROP_RUNS') {
                                $add('test-dynamic', 'getenv() in a test may read PROP_RUNS only');
                            }
                        }
                        if ($n === 'fopen') {
                            $t = ($args[0] ?? null);
                            $v = $t instanceof Node\Arg ? $t->value : null;
                            if (!$v instanceof Node\Scalar\String_ || !(str_starts_with($v->value, 'php://memory') || str_starts_with($v->value, 'php://temp'))) {
                                $add('test-dynamic', 'fopen() in a test may open php://memory or php://temp only');
                            }
                        }
                    }
                }
                if (($node instanceof Node\Expr\MethodCall || $node instanceof Node\Expr\NullsafeMethodCall || $node instanceof Node\Expr\StaticCall) && $node->name instanceof Node\Identifier && \in_array(strtolower($node->name->name), ZoneScanner::TEST_FORBIDDEN_METHODS, true)) {
                    $add('test-dynamic', 'the method ' . $node->name->name . '() is refused in tests (it writes files, redirects output or loads external resources)');
                }
                if ($this->testFile && $node instanceof Node\Stmt\Class_ && !$node->isAnonymous()) {
                    $ext = $node->extends === null ? '' : ltrim($this->resolved($node->extends), '\\');
                    if ($node->extends !== null && $ext !== 'PHPUnit\\Framework\\TestCase') {
                        $add('test-dynamic', 'a test class must extend PHPUnit\\Framework\\TestCase directly: a test method inherited from a parent is run by PHPUnit but invisible to discovery');
                    }
                }
                if ($this->testFile && $node instanceof Node\Stmt\TraitUse) {
                    foreach ($node->traits as $tr) {
                        if (ltrim($this->resolved($tr), '\\') !== 'Eris\\TestTrait') {
                            $add('test-dynamic', 'a trait in a test class (only Eris\\TestTrait, which carries no test methods): trait methods are run by PHPUnit but invisible to discovery');
                        }
                    }
                }
                if (($node instanceof Node\Expr\MethodCall || $node instanceof Node\Expr\NullsafeMethodCall || $node instanceof Node\Expr\StaticCall) && !$node->name instanceof Node\Identifier) {
                    $add('dynamic-name', 'a dynamic method name in a test');
                }
                if ($node instanceof Node\Expr\New_ && !$node->class instanceof Node\Name && !$node->class instanceof Node\Stmt\Class_) {
                    $add('dynamic-name', 'new with a variable class in a test');
                }
                if ($node instanceof Node\Expr\StaticCall && $node->name instanceof Node\Identifier && strtolower($node->name->name) === 'fromcallable') {
                    $add('test-dynamic', 'Closure::fromCallable in a test');
                }
                if ($node instanceof Node\Expr\ConstFetch && !\in_array($node->name->toString(), ZoneScanner::TEST_CONSTANTS, true) && !\in_array(strtolower($node->name->toString()), ZoneScanner::TEST_CONSTANTS, true)) {
                    $add('test-dynamic', 'the constant ' . $node->name->toString() . ' is not on the test allowlist');
                }
                if ($node instanceof Node\Expr\Variable && \is_string($node->name) && (\in_array($node->name, ZoneScanner::SUPERGLOBALS, true) || $node->name === 'argv' || $node->name === 'argc')) {
                    $add('test-dynamic', 'the superglobal $' . $node->name . ' in a test');
                }
                if ($node instanceof Node\Stmt\Echo_ || $node instanceof Node\Expr\Print_ || $node instanceof Node\Expr\Include_ || $node instanceof Node\Expr\Eval_ || $node instanceof Node\Expr\ShellExec || $node instanceof Node\Stmt\InlineHTML) {
                    $add('test-dynamic', 'output, include, eval or a shell command in a test');
                }
                if ($node instanceof Node\Attribute) {
                    $r = $node->name->getAttribute('resolvedName');
                    $an = ltrim($r instanceof Node\Name ? $r->toString() : $node->name->toString(), '\\');
                    if (!\in_array($an, ZoneScanner::TEST_ATTRIBUTES, true) && !str_starts_with($an, 'App\\')) {
                        $add(str_starts_with($node->name->getLast(), 'Requires') || \in_array($node->name->getLast(), ZoneScanner::SKIP_ATTRIBUTES, true) ? 'test-skip' : 'test-dynamic', 'the attribute ' . $an . ' is not on the test allowlist');
                    }
                }
                if ($node instanceof Node\Name && $this->isClassName($node, $parent)) {
                    $name = $this->resolved($node);
                    $ok = \in_array($name, ZoneScanner::TEST_CLASSES, true) || \in_array($name, ZoneScanner::TEST_ATTRIBUTES, true);
                    foreach (ZoneScanner::TEST_CLASS_PREFIXES as $pre) {
                        $ok = $ok || str_starts_with($name, $pre);
                    }
                    if (!$ok) {
                        $add('test-dynamic', 'the class ' . $name . ' is not on the test allowlist (Reflection, PHPUnit internals, Spl file objects and the rest are refused)');
                    }
                }
                if ($node instanceof Node\Scalar\String_ && 1 === preg_match('~(^|/)(proc|dev|sys)/|php://(?!memory|temp)|^/(proc|dev|sys)\b|\bphp://fd~i', $node->value)) {
                    $add('test-dynamic', 'the path literal "' . $node->value . '" (process, device and stream paths are refused in tests)');
                }
                if ($node instanceof Node\Scalar\String_ && (\in_array(strtolower($node->value), ZoneScanner::TEST_FORBIDDEN, true) || \in_array(strtolower($node->value), ZoneScanner::RUNTIME_CONTROL, true) || str_starts_with(strtolower($node->value), 'pcntl_'))) {
                    $add('literal-callable', '"' . $node->value . '" as a string is a callable that test code may not use');
                }
            }

            private function isClassName(Node\Name $n, ?Node $parent): bool
            {
                return !($parent instanceof Node\Expr\FuncCall || $parent instanceof Node\Expr\ConstFetch || $parent instanceof Node\Stmt\Namespace_ || $parent instanceof Node\Attribute)
                    && !\in_array(strtolower($n->toString()), ['self', 'static', 'parent'], true);
            }

            private function resolved(Node\Name $n): string
            {
                $r = $n->getAttribute('resolvedName');

                return ltrim($r instanceof Node\Name ? $r->toString() : $n->toString(), '\\');
            }

            private function inZone(string $name): bool
            {
                foreach ($this->prefixes ?? [] as $p) {
                    if (str_starts_with($name, $p)) {
                        return true;
                    }
                }

                return false;
            }

            private function pure(Node $node, ?Node $parent): void
            {
                $add = $this->add;
                $bad = match (true) {
                    $node instanceof Node\Expr\ShellExec => 'a backtick shell command',
                    $node instanceof Node\Expr\Include_ => 'include/require',
                    $node instanceof Node\Expr\Eval_ => 'eval',
                    $node instanceof Node\Expr\Print_, $node instanceof Node\Stmt\Echo_ => 'output (echo/print)',
                    $node instanceof Node\Stmt\InlineHTML => 'inline HTML (output)',
                    $node instanceof Node\Stmt\Global_ => 'global',
                    $node instanceof Node\Stmt\Static_ => 'a static variable (mutable state)',
                    $node instanceof Node\Expr\StaticPropertyFetch => 'a static property',
                    $node instanceof Node\Stmt\Property && $node->isStatic() => 'a static property (mutable state)',
                    $node instanceof Node\Scalar\Float_, $node instanceof Node\Expr\Cast\Double => 'a float',
                    $node instanceof Node\Stmt\Goto_ => 'goto',
                    $node instanceof Node\Stmt\Function_ => 'a global function',
                    $node instanceof Node\Stmt\Class_ && $node->isAnonymous() => 'an anonymous class',
                    $node instanceof Node\Stmt\Declare_ && $node->declares[0]->key->toString() !== 'strict_types' => 'declare other than strict_types',
                    default => null,
                };
                if ($bad !== null) {
                    $add('purity-node', $bad);
                }
                if (($node instanceof Node\Expr\ConstFetch && \in_array(strtoupper($node->name->getLast()), ZoneScanner::ENV_CONSTANTS, true)) || $node instanceof Node\Scalar\MagicConst\Dir || $node instanceof Node\Scalar\MagicConst\File) {
                    $add('purity-node', 'an environment-dependent constant (OS, PHP version, paths)');
                }
                if (($node instanceof Node\Expr\MethodCall || $node instanceof Node\Expr\NullsafeMethodCall) && $node->name instanceof Node\Identifier && \in_array(strtolower($node->name->name), ZoneScanner::ENV_METHODS, true)) {
                    $add('purity-node', $node->name->name . '() returns environment-dependent output');
                }
                if ($node instanceof Node\Expr\New_ && !$node->class instanceof Node\Name && !$node->class instanceof Node\Stmt\Class_) {
                    $add('dynamic-name', 'new with a variable class');
                }
                if (($node instanceof Node\Expr\MethodCall || $node instanceof Node\Expr\NullsafeMethodCall || $node instanceof Node\Expr\StaticCall) && !$node->name instanceof Node\Identifier) {
                    $add('dynamic-name', 'a dynamic method name');
                }
                if (($node instanceof Node\Expr\PropertyFetch || $node instanceof Node\Expr\NullsafePropertyFetch || $node instanceof Node\Expr\ClassConstFetch) && !$node->name instanceof Node\Identifier) {
                    $add('dynamic-name', 'a dynamic property or constant name');
                }
                if (($node instanceof Node\Expr\StaticCall || $node instanceof Node\Expr\ClassConstFetch) && !$node->class instanceof Node\Name) {
                    $add('dynamic-name', 'a static access on a variable class');
                }
                if ($node instanceof Node\Identifier && \in_array(strtolower($node->name), ['float', 'double', 'callable', 'resource'], true) && !($parent instanceof Node\Expr\MethodCall || $parent instanceof Node\Expr\StaticCall || $parent instanceof Node\Expr\PropertyFetch || $parent instanceof Node\Expr\ClassConstFetch || $parent instanceof Node\Stmt\ClassConst || $parent instanceof Node\Const_)) {
                    $add(strtolower($node->name) === 'callable' ? 'callable-type' : 'purity-node', 'the type ' . $node->name . ' (a callable can name any function; a float is not exact)');
                }
                if ($node instanceof Node\Scalar\String_) {
                    if (1 === preg_match('/[A-Za-z_]\\\\[A-Za-z_]/', $node->value)) {
                        $add('literal-callable', 'a class-like name in a string literal (loading or calling by name)');
                    }
                    if (\function_exists($node->value) || str_contains($node->value, '::')) {
                        $add('literal-callable', '"' . $node->value . '" names a function or method (a string callable)');
                    }
                }
                if ($node instanceof Node\Name && $this->isClassName($node, $parent)) {
                    $name = $this->resolved($node);
                    if (!$this->inZone($name)) {
                        $new = $parent instanceof Node\Expr\New_;
                        $allowed = $new ? ZoneScanner::GLOBAL_NEW : [...ZoneScanner::GLOBAL_TYPES, ...($this->kind === 'orchestration' ? ['Closure'] : [])];
                        $static = $parent instanceof Node\Expr\StaticCall || $parent instanceof Node\Expr\ClassConstFetch;
                        if (str_contains($name, '\\') || $static || !\in_array($name, $allowed, true)) {
                            $add('purity-class', ($new ? 'new ' : 'uses ') . $name . ' (only the zone, exception types and Stringable/Throwable are permitted)');
                        }
                    }
                }
            }
        };
        try {
            (new NodeTraverser(new NameResolver(null, ['preserveOriginalNames' => true, 'replaceNodes' => false]), $visitor))->traverse($ast);
        } catch (\Throwable $e) {
            $out[] = 'scanner-error: the scanner failed on this file (' . $e::class . ': ' . $e->getMessage() . ' at ' . basename($e->getFile()) . ':' . $e->getLine() . ') and a failing scanner is a failure';
        }

        return array_values(array_unique($out));
    }

    /** @return array<string, string> kind by relative path, for every PHP file the policy covers */
    public static function classify(string $root): array
    {
        $map = [];
        foreach (['src', 'tests', 'public', 'gates', 'stubs'] as $dir) {
            if (!is_dir($root . '/' . $dir)) {
                continue;
            }
            $it = new \RecursiveIteratorIterator(new \RecursiveDirectoryIterator($root . '/' . $dir, \FilesystemIterator::SKIP_DOTS));
            foreach ($it as $f) {
                if (!$f instanceof \SplFileInfo || !$f->isFile() || !\in_array($f->getExtension(), ['php', 'stub'], true)) {
                    continue;
                }
                $rel = $dir . '/' . substr($f->getPathname(), \strlen($root . '/' . $dir) + 1);
                $map[$rel] = match (true) {
                    str_starts_with($rel, 'src/Core/') => 'core',
                    str_starts_with($rel, 'src/Orchestration/') => 'orchestration',
                    str_starts_with($rel, 'src/Shell/') => 'shell',
                    str_starts_with($rel, 'public/') => 'public',
                    str_starts_with($rel, 'gates/') => 'gate',
                    str_starts_with($rel, 'stubs/') => 'stub',
                    $rel === 'tests/Support/ZoneScanner.php' || $rel === 'tests/Support/TempFiles.php' || $rel === 'tests/Support/Discovery.php' || $rel === 'tests/Architecture/BoundariesTest.php' || $rel === 'tests/Architecture/RunTestsGateTest.php' => 'tool',
                    str_starts_with($rel, 'tests/') => 'test',
                    default => 'other',
                };
            }
        }
        ksort($map);

        return $map;
    }

    /** @return array<string, list<string>> violations by relative path */
    public static function scanTree(string $root): array
    {
        $out = [];
        foreach (self::classify($root) as $rel => $kind) {
            $v = $kind === 'other' ? ['zones: a PHP file outside the zones'] : self::scan((string) file_get_contents($root . '/' . $rel), $kind, $rel);
            if ($v !== []) {
                $out[$rel] = $v;
            }
        }

        return $out;
    }
}
