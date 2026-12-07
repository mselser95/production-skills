<?php

declare(strict_types=1);

namespace App\Shell;

/** A bad or missing setting. The message names the variable, never the rejected value. */
final class ConfigError extends \RuntimeException {}
