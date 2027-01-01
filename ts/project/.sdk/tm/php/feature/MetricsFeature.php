<?php
declare(strict_types=1);

// ProjectName SDK metrics feature

require_once __DIR__ . '/BaseFeature.php';
require_once __DIR__ . '/../utility/Transfer.php';
require_once __DIR__ . '/../utility/OpKey.php';

// Statistics capture. Records per-operation counters and latency for every
// call: totals plus a breakdown keyed by `<entity>.<op>`, or
// `<entity>.<op>:<action>` for a custom action. Timing starts at
// endpoint resolution (PrePoint) and stops when the call returns (PreDone)
// or fails (PreUnexpected) — exactly once per operation (a PreDone followed
// by an unexpected failure finds no start marker and no-ops). Aggregates
// live on `client->_metrics`. The clock is injectable (`now`) for
// deterministic tests. Mirrors ts/src/feature/metrics/MetricsFeature.ts.
class ProjectNameMetricsFeature extends ProjectNameBaseFeature
{
    private mixed $client;
    private ?array $options;
    private ?\WeakMap $starts;

    public function __construct()
    {
        parent::__construct();
        $this->version = '0.0.1';
        $this->name = 'metrics';
        $this->active = true;
        $this->client = null;
        $this->options = null;
        $this->starts = null;
    }

    public function init(ProjectNameContext $ctx, array $options): void
    {
        $this->client = $ctx->client;
        $this->options = $options;
        $this->active = ($options['active'] ?? null) === true;
        $this->starts = new \WeakMap();

        if (!$this->active) {
            return;
        }

        $client = $this->client;
        if (!isset($client->_metrics)) {
            $client->_metrics = [
                'total' => ['count' => 0, 'ok' => 0, 'err' => 0, 'totalMs' => 0.0, 'maxMs' => 0.0],
                'ops' => [],
            ];
        }
    }

    public function PrePoint(ProjectNameContext $ctx): void
    {
        if (!$this->active || $this->starts === null) {
            return;
        }
        $this->starts[$ctx] = $this->_now();
    }

    public function PreDone(ProjectNameContext $ctx): void
    {
        if (!$this->active) {
            return;
        }
        // Classify by the actual result: a 4xx/5xx that flows through still
        // reaches PreDone before the pipeline raises.
        $ok = $ctx->result !== null && $ctx->result->ok !== false && $ctx->result->err === null;
        $this->_record($ctx, $ok);
    }

    public function PreUnexpected(ProjectNameContext $ctx): void
    {
        if (!$this->active) {
            return;
        }
        $this->_record($ctx, false);
    }

    private function _record(ProjectNameContext $ctx, bool $ok): void
    {
        // Record once per operation. When a non-2xx result reaches PreDone the
        // pipeline then raises, firing PreUnexpected too; the missing start
        // marker makes the second call a no-op.
        if ($this->starts === null || !isset($this->starts[$ctx])) {
            return;
        }
        $start = $this->starts[$ctx];
        $dur = max(0.0, $this->_now() - (float)$start);
        unset($this->starts[$ctx]);

        $client = $this->client;
        $key = ProjectNameOpKey::fileKey($ctx);

        if (!isset($client->_metrics['ops'][$key])) {
            $client->_metrics['ops'][$key] =
                ['count' => 0, 'ok' => 0, 'err' => 0, 'totalMs' => 0.0, 'maxMs' => 0.0];
        }

        $this->_bump($client->_metrics['total'], $ok, $dur);
        $this->_bump($client->_metrics['ops'][$key], $ok, $dur);

        // Bytes a file transfer moved, beside the counts; never the bytes.
        $moved = ProjectNameTransfer::moved($ctx);
        if (null !== $moved && is_int($moved['bytes'] ?? null)) {
            $way = 'read' === $moved['direction'] ? 'read' : 'written';
            $this->_bytes($client->_metrics['total'], $way, $moved['bytes']);
            $this->_bytes($client->_metrics['ops'][$key], $way, $moved['bytes']);
        }
        if ('link' === ($moved['via'] ?? null)) {
            $client->_metrics['total']['via']['link'] = ($client->_metrics['total']['via']['link'] ?? 0) + 1;
            $client->_metrics['ops'][$key]['via']['link'] = ($client->_metrics['ops'][$key]['via']['link'] ?? 0) + 1;
        }

        $sink = $this->options['sink'] ?? null;
        if (is_callable($sink)) {
            try {
                $sink($this->_counters($ctx, $client->_metrics));
            } catch (\Throwable $e) {
            }
        }
    }

    private function _bytes(array &$bucket, string $way, int|float $bytes): void
    {
        $bucket['bytes'] ??= ['read' => 0, 'written' => 0];
        $bucket['bytes'][$way] += $bytes;
    }

    // Each bucket is cleaned on its own, so a sensitive word in an operation
    // name cannot mask the counters filed under it.
    private function _counters(ProjectNameContext $ctx, array $metrics): array
    {
        $clean = $ctx->utility->clean;
        $ops = [];
        foreach ($metrics['ops'] as $name => $bucket) {
            $ops[$name] = $clean($ctx, $bucket);
        }
        return ['total' => $clean($ctx, $metrics['total']), 'ops' => $ops];
    }

    private function _bump(array &$bucket, bool $ok, float $dur): void
    {
        $bucket['count']++;
        $bucket[$ok ? 'ok' : 'err']++;
        $bucket['totalMs'] += $dur;
        if ($dur > $bucket['maxMs']) {
            $bucket['maxMs'] = $dur;
        }
    }

    private function _now(): float
    {
        $now = $this->options['now'] ?? null;
        if (is_callable($now)) {
            return (float)$now();
        }
        return microtime(true) * 1000.0;
    }
}
