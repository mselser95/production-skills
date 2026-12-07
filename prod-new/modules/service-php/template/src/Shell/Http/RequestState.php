<?php

declare(strict_types=1);

namespace App\Shell\Http;

/** Filled by the router, read by the observing middleware: the closed route label of this request. */
final class RequestState
{
    public string $route = 'other';
}
