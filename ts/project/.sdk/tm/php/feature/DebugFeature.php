<?php
declare(strict_types=1);

// ProjectName SDK debug feature

require_once __DIR__ . '/BaseFeature.php';

// Request/response capture for debugging: a bounded ring buffer (`max`) of
// per-operation traces on `client->_debug['entries']`, cleaned whole, with
// header names in `redact` masked on top. With `trace` on, each entry also
// holds the context, the spec and the fetch definition, by step. `onEntry`
// receives each finished entry. Mirrors ts/src/feature/debug/DebugFeature.ts.
class ProjectNameDebugFeature extends ProjectNameBaseFeature
{
    private mixed $client;
    private ?array $options;
    private ?\WeakMap $entries;

    public function __construct()
    {
        parent::__construct();
        $this->version = '0.0.1';
        $this->name = 'debug';
        $this->active = true;
        $this->client = null;
        $this->options = null;
        $this->entries = null;
    }

    public function init(ProjectNameContext $ctx, array $options): void
    {
        $this->client = $ctx->client;
        $this->options = $options;
        $this->active = ($options['active'] ?? null) === true;
        $this->entries = new \WeakMap();

        if (!$this->active) {
            return;
        }

        $client = $this->client;
        if (!isset($client->_debug)) {
            $client->_debug = ['entries' => []];
        }
    }

    // A trace opens the entry with the call, so a call that stops before its
    // request is recorded too.
    public function PrePoint(ProjectNameContext $ctx): void
    {
        if (!$this->active || $this->entries === null || ($this->options['trace'] ?? null) !== true) {
            return;
        }
        $entry = $this->_open($ctx);
        $entry['trace']['context'] = $this->_context($ctx);
        $this->entries[$ctx] = $entry;
    }

    public function PreRequest(ProjectNameContext $ctx): void
    {
        if (!$this->active || $this->entries === null) {
            return;
        }
        $spec = $ctx->spec;
        $entry = $this->_open($ctx);
        $entry['method'] = $spec !== null ? $spec->method : null;
        $entry['url'] = $spec !== null ? ($spec->url !== '' ? $spec->url : $spec->path) : null;
        $entry['headers'] = $this->_redact($ctx, $spec !== null ? $spec->headers : null);

        // An array assigned is a copy, as a later hook adds to the live spec.
        if (isset($entry['trace']) && $spec !== null) {
            $entry['trace']['spec'] = [
                'method' => $spec->method,
                'url' => $spec->url !== '' ? $spec->url : null,
                'path' => $spec->path,
                'params' => $spec->params,
                'query' => $spec->query,
                'headers' => $entry['headers'],
                'body' => $spec->body,
            ];
        }
        $this->entries[$ctx] = $entry;
    }

    public function PreResponse(ProjectNameContext $ctx): void
    {
        if (!$this->active || $this->entries === null || !isset($this->entries[$ctx])) {
            return;
        }
        $entry = $this->entries[$ctx];
        $response = $ctx->response;
        if ($response !== null) {
            $entry['status'] = $response->status;
            if (($entry['url'] === null || $entry['url'] === '') && $ctx->spec !== null) {
                $entry['url'] = $ctx->spec->url;
            }
        }

        // The body is serialised here, where clean cannot mask a field by its
        // name, so only its size is kept; trace.spec.body holds the payload.
        $fetchdef = $ctx->out['fetchdef'] ?? null;
        if (isset($entry['trace']) && is_array($fetchdef)) {
            $sent = [
                'url' => $fetchdef['url'] ?? null,
                'method' => $fetchdef['method'] ?? null,
                'headers' => $this->_redact($ctx, $fetchdef['headers'] ?? null),
            ];
            if (is_string($fetchdef['body'] ?? null)) {
                $sent['bodySize'] = strlen($fetchdef['body']);
            }
            $entry['trace']['fetchdef'] = $sent;
        }

        // PHP arrays are value types: write the updated entry back.
        $this->entries[$ctx] = $entry;
    }

    public function PreDone(ProjectNameContext $ctx): void
    {
        if (!$this->active) {
            return;
        }
        $this->_finish($ctx, true);
    }

    public function PreUnexpected(ProjectNameContext $ctx): void
    {
        if (!$this->active) {
            return;
        }
        if ($this->entries !== null && isset($this->entries[$ctx])) {
            $entry = $this->entries[$ctx];
            $err = $ctx->ctrl->err;
            $entry['error'] = ($err instanceof \Throwable) ? $err->getMessage() : null;
            $this->entries[$ctx] = $entry;
        }
        $this->_finish($ctx, false);
    }

    private function _open(ProjectNameContext $ctx): array
    {
        if (isset($this->entries[$ctx])) {
            return $this->entries[$ctx];
        }
        $entry = [
            'op' => ($ctx->op->entity !== '' ? $ctx->op->entity : '_')
                . '.' . ($ctx->op->name !== '' ? $ctx->op->name : '_'),
            'correlationId' => $ctx->id,
            'method' => null,
            'url' => null,
            'headers' => null,
            'start' => $this->_now(),
            'status' => null,
            'ok' => null,
            'durationMs' => null,
            'error' => null,
        ];
        if (($this->options['trace'] ?? null) === true) {
            $entry['trace'] = [];
        }
        return $entry;
    }

    // Names, never values: bounded whatever the call carries.
    private function _context(ProjectNameContext $ctx): array
    {
        $keys = function (mixed $val): array {
            if (!is_array($val)) {
                return [];
            }
            $names = array_map('strval', array_keys($val));
            sort($names, SORT_STRING);
            return $names;
        };
        return [
            'op' => $ctx->op->name,
            'entity' => $ctx->op->entity,
            'match' => $keys($ctx->match ?? null),
            'data' => $keys($ctx->data ?? null),
            'reqmatch' => $keys($ctx->reqmatch ?? null),
            'reqdata' => $keys($ctx->reqdata ?? null),
        ];
    }

    private function _finish(ProjectNameContext $ctx, bool $ok): void
    {
        // Finish once per operation: a PreDone followed by an unexpected
        // failure finds no open entry and no-ops.
        if ($this->entries === null || !isset($this->entries[$ctx])) {
            return;
        }
        $entry = $this->entries[$ctx];
        unset($this->entries[$ctx]);

        $entry['ok'] = $ok && ($ctx->result === null || $ctx->result->ok !== false);
        $entry['durationMs'] = max(0.0, $this->_now() - (float)$entry['start']);
        if ($entry['status'] === null && $ctx->result !== null) {
            $entry['status'] = $ctx->result->status;
        }

        // The whole entry leaves through the buffer and the callback: the url
        // and the error message can carry a query credential the header mask
        // above never saw.
        $entry = ($ctx->utility->clean)($ctx, $entry);

        $client = $this->client;
        $client->_debug['entries'][] = $entry;
        $max = is_numeric($this->options['max'] ?? null) ? max(0, (int)$this->options['max']) : 100;
        while (count($client->_debug['entries']) > $max) {
            array_shift($client->_debug['entries']);
        }

        $on_entry = $this->options['onEntry'] ?? null;
        if (is_callable($on_entry)) {
            try {
                $on_entry($entry);
            } catch (\Throwable $_e) {
                // Callback failures must never break the pipeline.
            }
        }
    }

    // The core clean rules apply (clean.keys, every registered value); the
    // feature's own `redact` list ADDS header names on top of them.
    private function _redact(ProjectNameContext $ctx, mixed $headers): array
    {
        if (!is_array($headers)) {
            return [];
        }
        $patterns = $this->options['redact'] ?? [];
        if (!is_array($patterns)) {
            $patterns = [];
        }
        $patterns = array_map(function (mixed $n): string {
            return strtolower((string)$n);
        }, $patterns);
        $out = [];
        foreach ($headers as $k => $v) {
            $out[$k] = in_array(strtolower((string)$k), $patterns, true) ? '[redacted]' : $v;
        }
        return ($ctx->utility->clean)($ctx, $out);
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
