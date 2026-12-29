<?php
declare(strict_types=1);

// ProjectName SDK retry feature

require_once __DIR__ . '/BaseFeature.php';
require_once __DIR__ . '/../utility/Transfer.php';

// Automatic retry of transient failures with exponential backoff and
// jitter. Wraps the active transport so a single operation call may make
// several HTTP attempts. A failure is retryable when the transport returns
// an error (or throws), or responds with a status in `statuses`
// (default: 408, 425, 429, 500, 502, 503, 504). An HTTP 429/503 with a
// `Retry-After` header overrides the computed backoff.
// Mirrors ts/src/feature/retry/RetryFeature.ts.
class ProjectNameRetryFeature extends ProjectNameBaseFeature
{
    private mixed $client;
    private ?array $options;

    public function __construct()
    {
        parent::__construct();
        $this->version = '0.0.1';
        $this->name = 'retry';
        $this->active = true;
        $this->client = null;
        $this->options = null;
    }

    public function init(ProjectNameContext $ctx, array $options): void
    {
        $this->client = $ctx->client;
        $this->options = $options;
        $this->active = ($options['active'] ?? null) === true;

        if (!$this->active) {
            return;
        }

        $utility = $ctx->utility;
        $inner = $utility->fetcher;

        $utility->fetcher = function (ProjectNameContext $ctx2, string $url, array $fetchdef) use ($inner): array {
            return $this->_with_retry($ctx2, $url, $fetchdef, $inner);
        };
    }

    private function _with_retry(ProjectNameContext $ctx, string $url, array $fetchdef, callable $inner): array
    {
        $opts = $this->options ?? [];
        $max = is_numeric($opts['retries'] ?? null) ? (int)$opts['retries'] : 2;
        $min_delay = is_numeric($opts['minDelay'] ?? null) ? (float)$opts['minDelay'] : 50.0;
        $max_delay = is_numeric($opts['maxDelay'] ?? null) ? (float)$opts['maxDelay'] : 2000.0;
        $factor = is_numeric($opts['factor'] ?? null) ? (float)$opts['factor'] : 2.0;

        $attempt = 0;

        while (true) {
            $res = null;
            $err = null;
            try {
                [$res, $err] = $inner($ctx, $url, $fetchdef);
            } catch (\Throwable $e) {
                $res = null;
                $err = $e;
            }

            $retryable = $this->_retryable($res, $err);
            if (ProjectNameControl::cancelled($fetchdef['signal'] ?? null) || !$retryable || $attempt >= $max) {
                // Out of attempts: return the last response/error tuple to
                // preserve pipeline semantics.
                return [$res, $err];
            }

            // A stream body is sent again only from its reopen, and only
            // where the method may be repeated.
            $streamed = ProjectNameTransfer::isStreamBody($fetchdef['body'] ?? null);
            if ($streamed && !ProjectNameTransfer::idempotent($ctx, $fetchdef)) {
                return [$res, $err];
            }
            if ($streamed && !is_callable($fetchdef['reopen'] ?? null)) {
                ProjectNameTransfer::cancelBody($res);
                return [null, $this->_spent($ctx, $res, $err)];
            }

            $wait = $this->_backoff($res, $attempt, $min_delay, $max_delay, $factor);
            $this->_track($ctx, $attempt + 1, $res, $err, $wait);
            ProjectNameTransfer::cancelBody($res);
            if ($this->_sleep($wait, $fetchdef)) {
                return [null, $this->_aborted($ctx)];
            }
            if ($streamed) {
                $fetchdef['body'] = ProjectNameTransfer::resendBody($fetchdef)['body'];
            }
            $attempt++;
        }
    }

    private function _spent(ProjectNameContext $ctx, mixed $res, mixed $err): ProjectNameError
    {
        $failed = null !== $err ? ($err instanceof \Throwable ? $err->getMessage() : (string)$err) :
            'status ' . (is_array($res) ? ($res['status'] ?? 'none') : 'none');
        $spent = $ctx->make_error('binary_source_spent', "The request failed ({$failed}) and is not " .
            'retried: its body is a stream, which cannot be sent again.');
        $spent->cause = $err ?? $res;
        return $spent;
    }

    // The SDK's own refusals: another attempt would be refused the same way.
    private const REFUSED = [
        'binary_redirect_refused', 'binary_source_refused', 'binary_source_spent',
        'fetch_getonly_block', 'fetch_invalid', 'fetch_mode_block', 'fetch_test_block', 'fetch_tls',
        'hmac_body', 'hmac_credential', 'hmac_secret', 'request_aborted', 'request_body_encode',
    ];

    private function _retryable(mixed $res, mixed $err): bool
    {
        // A transport-level error (error tuple member or thrown).
        if ($err !== null) {
            return !($err instanceof ProjectNameError && in_array($err->sdk_code, self::REFUSED, true));
        }
        if ($res === null) {
            return true;
        }
        $status = is_array($res) ? ($res['status'] ?? null) : null;
        if (!is_numeric($status)) {
            return false;
        }
        $statuses = $this->options['statuses'] ?? [408, 425, 429, 500, 502, 503, 504];
        return is_array($statuses) && in_array((int)$status, array_map('intval', $statuses), true);
    }

    private function _backoff(mixed $res, int $attempt, float $min_delay, float $max_delay, float $factor): float
    {
        // A server-provided Retry-After wins over the computed backoff.
        $ra = $this->_retry_after($res);
        if ($ra !== null) {
            return min($max_delay, $ra);
        }
        $base = $min_delay * pow($factor, $attempt);
        $jitter = ($this->options['jitter'] ?? null) === false
            ? 0.0
            : (float)mt_rand(0, max(0, (int)$min_delay - 1));
        return min($max_delay, $base + $jitter);
    }

    private function _retry_after(mixed $res): ?float
    {
        if (!is_array($res) || !is_array($res['headers'] ?? null)) {
            return null;
        }
        $v = null;
        foreach ($res['headers'] as $k => $hv) {
            if (is_string($k) && strcasecmp($k, 'retry-after') === 0) {
                $v = $hv;
                break;
            }
        }
        if ($v === null || !is_scalar($v)) {
            return null;
        }
        return self::retry_after_ms((string)$v, microtime(true) * 1000.0);
    }

    private const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
        'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

    // RFC 9110 Retry-After: delay-seconds or an IMF-fixdate, else null.
    public static function retry_after_ms(string $value, float $now): ?float
    {
        $s = trim($value, " \t");
        if (preg_match('/^[0-9]+$/D', $s)) {
            return (float)$s * 1000.0;
        }
        $re = '/^(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun), ([0-9]{2}) ([A-Z][a-z]{2}) ([0-9]{4}) '
            . '([0-9]{2}):([0-9]{2}):([0-9]{2}) GMT$/D';
        if (!preg_match($re, $s, $m)) {
            return null;
        }
        $month = array_search($m[2], self::MONTHS, true);
        [$day, $year, $hour, $min, $sec] = [(int)$m[1], (int)$m[3], (int)$m[4], (int)$m[5], (int)$m[6]];
        if ($month === false || $day < 1 || $day > 31 || $hour > 23 || $min > 59 || $sec > 60) {
            return null;
        }
        $at = (float)gmmktime($hour, $min, $sec, $month + 1, $day, $year) * 1000.0;
        return max(0.0, $at - $now);
    }

    private function _sleep(mixed $ms, array $fetchdef): bool
    {
        return $this->_wait($ms, $this->options['sleep'] ?? null, $fetchdef);
    }

    private function _track(ProjectNameContext $ctx, int $attempt, mixed $res, mixed $err, float $wait): void
    {
        $client = $this->client;
        if (!isset($client->_retry)) {
            $client->_retry = ['attempts' => 0, 'retries' => []];
        }
        $client->_retry['attempts']++;
        $client->_retry['retries'][] = [
            'attempt' => $attempt,
            'status' => is_array($res) ? ($res['status'] ?? null) : null,
            'error' => ($ctx->utility->clean)($ctx, ($err instanceof \Throwable) ? $err->getMessage()
                : (is_string($err) ? $err : null)),
            'wait' => $wait,
        ];
        $max = is_numeric($this->options['max'] ?? null) ? max(0, (int)$this->options['max']) : 1000;
        while (count($client->_retry['retries']) > $max) {
            array_shift($client->_retry['retries']);
        }
    }
}
