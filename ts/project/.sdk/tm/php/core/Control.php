<?php
declare(strict_types=1);

// ProjectName SDK control

class ProjectNameControl
{
    public mixed $throw_err;
    public mixed $err;
    public mixed $explain;

    // Per-call actor, read by the `audit` and `cost` features to attribute an
    // operation to whoever asked for it.
    //
    // Declared, because this class is typed. ts carries it without declaring
    // it - its control object is open, so a caller-supplied `actor` simply
    // survives - and both features were written against that, commenting it
    // as "an optional extension property on the control". Here the property
    // did not exist, so `$ctx->ctrl->actor ?? null` was always null and every
    // operation was attributed to 'anonymous' no matter what the caller
    // passed. The shared feature corpus caught it.
    public mixed $actor;

    // Per-call paging record: when the paging feature is active, it reads
    // this before the request and writes it back after. Declared for the
    // same reason as `$actor`.
    public mixed $paging;

    // Set by an entity's binary handle: the slot and the direction its bytes move.
    public mixed $transfer;

    // Called as a binary transfer moves, at most every 100 ms and once at the end.
    public mixed $progress;

    // A callable answering true once the caller cancels: checked between the
    // chunks of a transfer.
    public mixed $signal;

    public function __construct(array $opts = [])
    {
        $this->throw_err = $opts['throw_err'] ?? null;
        $this->err = null;
        $this->explain = $opts['explain'] ?? null;
        $this->actor = $opts['actor'] ?? null;
        $this->paging = $opts['paging'] ?? null;
        $this->transfer = $opts['transfer'] ?? null;
        $this->progress = $opts['progress'] ?? null;
        $this->signal = $opts['signal'] ?? null;
    }
}
