<?php

declare(strict_types=1);

namespace App\Core;

/** A withdrawal larger than the balance. The ledger is left untouched. */
final class InsufficientFunds extends \DomainException {}
