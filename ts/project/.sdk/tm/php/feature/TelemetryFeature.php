<?php
declare(strict_types=1);

// ProjectName SDK telemetry feature

require_once __DIR__ . '/BaseFeature.php';

// Distributed-tracing telemetry. Opens a span per operation (PrePoint),
// propagates trace context to the server as W3C `traceparent` plus
// `X-Trace-Id` / `X-Span-Id` headers (PreRequest), and closes the span on
// completion (PreDone) or failure (PreUnexpected) — once per operation.
// Finished spans are kept on `client->_telemetry['spans']`; an `exporter`
// callback, when provided, is invoked with each finished span. Trace/span
// id generation (`idgen`) and the clock (`now`) are injectable for
// deterministic tests. Mirrors ts/src/feature/telemetry/TelemetryFeature.ts.
class ProjectNameTelemetryFeature extends ProjectNameBaseFeature
{
    private mixed $client;
    private ?array $options;
    private ?\WeakMap $spans;

    public function __construct()
    {
        parent::__construct();
        $this->version = '0.0.1';
        $this->name = 'telemetry';
        $this->active = true;
        $this->client = null;
        $this->options = null;
        $this->spans = null;
    }

    public function init(ProjectNameContext $ctx, array $options): void
    {
        $this->client = $ctx->client;
        $this->options = $options;
        $this->active = ($options['active'] ?? null) === true;
        $this->spans = new \WeakMap();

        if (!$this->active) {
            return;
        }

        $client = $this->client;
        if (!isset($client->_telemetry)) {
            $client->_telemetry = ['spans' => [], 'active' => 0];
        }
    }

    public function PrePoint(ProjectNameContext $ctx): void
    {
        if (!$this->active || $this->spans === null) {
            return;
        }
        $span = [
            'traceId' => $this->_id('trace'),
            'spanId' => $this->_id('span'),
            'correlationId' => $ctx->id,
            'name' => ($ctx->op->entity !== '' ? $ctx->op->entity : '_')
                . '.' . ($ctx->op->name !== '' ? $ctx->op->name : '_'),
            'start' => $this->_now(),
            'end' => null,
            'durationMs' => null,
            'ok' => null,
        ];
        $this->spans[$ctx] = $span;
        $this->client->_telemetry['active']++;
    }

    public function PreRequest(ProjectNameContext $ctx): void
    {
        if (!$this->active || $this->spans === null || !isset($this->spans[$ctx])) {
            return;
        }
        $span = $this->spans[$ctx];
        $spec = $ctx->spec;
        if ($spec === null) {
            return;
        }
        $h = $this->options['headers'] ?? [];
        if (!is_array($h)) {
            $h = [];
        }
        $names = [$h['trace'] ?? 'X-Trace-Id', $h['span'] ?? 'X-Span-Id', $h['parent'] ?? 'traceparent'];
        $spec->headers[$names[0]] = $span['traceId'];
        $spec->headers[$names[1]] = $span['spanId'];
        $spec->headers[$names[2]] = '00-' . $span['traceId'] . '-' . $span['spanId'] . '-01';
        $ctx->out['percall'] = [...($ctx->out['percall'] ?? []), ...$names];
    }

    public function PreDone(ProjectNameContext $ctx): void
    {
        if (!$this->active) {
            return;
        }
        $ok = $ctx->result !== null && $ctx->result->ok !== false && $ctx->result->err === null;
        $this->_close($ctx, $ok);
    }

    public function PreUnexpected(ProjectNameContext $ctx): void
    {
        if (!$this->active) {
            return;
        }
        $this->_close($ctx, false);
    }

    private function _close(ProjectNameContext $ctx, bool $ok): void
    {
        // Close once per operation; a PreDone followed by a pipeline failure
        // fires PreUnexpected too, which then finds no open span.
        if ($this->spans === null || !isset($this->spans[$ctx])) {
            return;
        }
        $span = $this->spans[$ctx];
        unset($this->spans[$ctx]);
        $span['end'] = $this->_now();
        $span['durationMs'] = max(0.0, (float)$span['end'] - (float)$span['start']);
        $span['ok'] = $ok;

        $out = ($ctx->utility->clean)($ctx, $span);

        $client = $this->client;
        $client->_telemetry['active']--;
        $client->_telemetry['spans'][] = $out;
        $max = is_numeric($this->options['max'] ?? null) ? max(0, (int)$this->options['max']) : 1000;
        while (count($client->_telemetry['spans']) > $max) {
            array_shift($client->_telemetry['spans']);
        }

        $exporter = $this->options['exporter'] ?? null;
        if (is_callable($exporter)) {
            try {
                $exporter($out);
            } catch (\Throwable $_e) {
                // Exporter failures must never break the pipeline.
            }
        }
    }

    private function _id(string $kind): string
    {
        $idgen = $this->options['idgen'] ?? null;
        if (is_callable($idgen)) {
            return (string)$idgen($kind);
        }
        return self::randomHex($kind === 'trace' ? 16 : 8);
    }

    // W3C trace context: lowercase hex from the platform's random source, never all zeros.
    private static function randomHex(int $bytes): string
    {
        do {
            $hex = bin2hex(random_bytes($bytes));
        } while (strspn($hex, '0') === strlen($hex));
        return $hex;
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
