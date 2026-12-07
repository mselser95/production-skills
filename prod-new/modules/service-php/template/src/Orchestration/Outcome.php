<?php

declare(strict_types=1);

namespace App\Orchestration;

enum Outcome: string
{
    case Applied = 'applied';
    case Duplicate = 'duplicate';
    case Rejected = 'rejected';
    case Invalid = 'invalid';
}
