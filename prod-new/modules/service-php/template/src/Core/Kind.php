<?php

declare(strict_types=1);

namespace App\Core;

enum Kind: string
{
    case Deposit = 'deposit';
    case Withdraw = 'withdraw';
}
