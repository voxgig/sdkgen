<?php
declare(strict_types=1);

// ProjectName SDK binary feature: resume plugin
//
// A save() that survives a broken body, and the token that resumes a kept
// partial in another call. What it needs of the feature it is handed as
// plain callables, so neither requires the other.

require_once __DIR__ . '/../../../../utility/Transfer.php';

class ProjectNameBinaryResumePlugin
{
    private const ATTEMPTS = 5;

    // Failures another attempt cannot mend.
    private const FINAL = ['binary_truncated', 'binary_too_large', 'binary_digest_mismatch',
        'binary_type_unexpected', 'binary_changed', 'binary_range_ignored', 'binary_resume_invalid',
        'binary_path_refused', 'binary_exists', 'request_aborted', 'request_status',
        'binary_link_refused', 'binary_link_missing', 'binary_link_expired', 'binary_link_failed'];

    // Only a strong validator names one version of a file.
    public static function strong(mixed $etag): bool
    {
        return is_string($etag) && 1 === preg_match('/^"[^"]*"$/D', trim($etag));
    }

    // A partial answer that continues a partial file: the same strong
    // validator, from the offset, to the end of the file. The file's length,
    // or null where it does not continue; one not yet known is the answer's.
    public static function continues(array $env, ?ProjectNameResponse $res, int $offset, ?int $total,
        string $etag): ?int
    {
        if (null === $res || 206 !== $res->status || !self::strong($etag)) {
            return null;
        }
        $range = ProjectNameTransfer::contentRange(($env['headerValue'])($res->headers, 'content-range'));
        if (trim(($env['headerValue'])($res->headers, 'etag')) !== $etag || null === $range ||
            $range['first'] !== $offset) {
            return null;
        }
        $end = $total ?? $range['total'] ?? $range['last'] + 1;
        return (null === $total || ($range['total'] ?? null) === $total) && $range['last'] === $end - 1 ? $end : null;
    }

    private static function invalid(ProjectNameContext $ctx, string $why): ProjectNameError
    {
        return $ctx->make_error('binary_resume_invalid', 'The resume token does not fit this download: ' . $why . '.');
    }

    // A link signed anew names its file by another query. The token an error
    // carries holds the masked text of its URL.
    private static function sameLink(ProjectNameContext $ctx, mixed $held, ?string $url): bool
    {
        if (null === $held || null === $url) {
            return $held === $url;
        }
        if ($held === $url || $held === ($ctx->utility->clean)($ctx, $url)) {
            return true;
        }
        $path = fn (string $link): string => (string)(parse_url($link, PHP_URL_PATH) ?: '/');
        return is_string($held) && ProjectNameTransfer::origin($held) === ProjectNameTransfer::origin($url) &&
            $path($held) === $path($url);
    }

    private static function whole(mixed $n): bool
    {
        return is_int($n) && abs($n) <= ProjectNameTransfer::MAX_SAFE;
    }

    // A token the caller kept, checked against the call that would use it.
    public static function check(ProjectNameContext $ctx, mixed $token, array $call): array
    {
        if (!is_array($token) || 'resume' !== ($token['binary$'] ?? null)) {
            throw self::invalid($ctx, 'it is not a resume token');
        }
        if (($token['entity'] ?? null) !== $call['entity'] || ($token['slot'] ?? null) !== $call['slot']) {
            throw self::invalid($ctx, 'it is for another entity or slot');
        }
        if (!ProjectNameTransfer::sameMatch($ctx, $token['match'] ?? null, $call['match'] ?? null)) {
            throw self::invalid($ctx, 'it is for another record');
        }
        if (!self::sameLink($ctx, $token['url'] ?? null, $call['url'] ?? null)) {
            throw self::invalid($ctx, 'it is for a file at another link');
        }
        if (!self::strong($token['etag'] ?? null)) {
            throw self::invalid($ctx, 'it holds no strong validator');
        }
        $offset = $token['offset'] ?? null;
        $size = $token['size'] ?? null;
        if (!self::whole($offset) || !self::whole($size) || $offset < 1 || $size <= $offset) {
            throw self::invalid($ctx, 'its offset is not within its size');
        }
        if (!is_string($token['sha256'] ?? null) || 1 !== preg_match('/^[A-Za-z0-9+\/]{43}=$/D', $token['sha256'])) {
            throw self::invalid($ctx, "it does not bind its partial file's content");
        }
        return [
            'binary$' => 'resume', 'entity' => $token['entity'], 'match' => $token['match'] ?? [],
            'slot' => $token['slot'], 'part' => (string)($token['part'] ?? ''), 'offset' => $offset, 'size' => $size,
            'etag' => $token['etag'], 'sha256' => $token['sha256'],
        ];
    }

    private static function code(mixed $err): string
    {
        return $err instanceof ProjectNameError ? $err->sdk_code : '';
    }

    // A download into a file that survives a broken body: asked again from
    // the verified offset with If-Range, appended where the answer is the
    // same version, restarted from zero where it is not, and never a file
    // that joins one version to another. Runs in the receive step, so the
    // operation is still one. A body the transport cannot cancel is closed,
    // never drained.
    public static function receive(object $feature, array $env, ProjectNameContext $ctx,
        ?ProjectNameResponse $response, \ArrayObject $transfer, array $expect, array $out): void
    {
        $opts = $feature->options();
        $plugins = $feature->plugins;
        $from = $transfer['resumeFrom'] ?? null;
        // A range the caller asked for is one answer, never resumed.
        $attempts = isset($transfer['range']) && null === $from ? 1 :
            ProjectNameTransfer::numericOption($opts['attempts'] ?? null, self::ATTEMPTS, 1);
        $restart = false !== ($opts['restart'] ?? null);
        $hasher = fn (?array $digest) => null === $digest || !isset($plugins['digest']) ? null :
            ($plugins['digest']['hasher'])($digest['algorithm']);
        $shorts = new \WeakMap();
        $settled = false;

        $res = $response;
        $etag = trim(($env['headerValue'])($res?->headers, 'etag'));
        $total = $expect['length'];
        $digest = $expect['digest'];
        $offset = 0;
        // A continuation's own digest: of its part, never of the file.
        $part = null;
        $owner = $transfer['owner'] ?? $ctx->entity;

        // An answer is let go once, whoever asks for it first.
        $gone = new \WeakMap();
        $letGo = function (?ProjectNameResponse $answer) use ($gone, $env): void {
            if (null !== $answer && !isset($gone[$answer])) {
                $gone[$answer] = true;
                ($env['cancelBody'])($answer);
            }
        };

        $fail = function (\Throwable $failure) use (&$settled, &$res, &$offset, &$total, &$etag, $ctx, $letGo,
            $transfer, $out, $feature, $owner): never {
            $settled = true;
            $err = ProjectNameTransfer::bodyFailure($ctx, $failure, $offset, $total);
            $letGo($res);
            // A partial is kept only while it holds exactly the bytes its token binds.
            $keep = true === ($transfer['keepPartial'] ?? null) && 0 < $offset && $offset === ($out['size'])() &&
                self::strong($etag) && null !== $total && $offset < $total &&
                'binary_digest_mismatch' !== $err->sdk_code;
            if ($keep) {
                ($out['keep'])();
                $token = [
                    'binary$' => 'resume', 'entity' => $owner?->get_name(), 'match' => $ctx->match,
                    'slot' => $transfer['slot'], 'part' => $out['part'], 'offset' => $offset, 'size' => $total,
                    'etag' => $etag, 'sha256' => ($out['sha256'])(),
                ];
                // Of a link the caller gave: nothing else could find the file again.
                if (isset($transfer['owner'])) {
                    $token['url'] = $owner->url();
                    foreach (ProjectNameTransfer::capabilityForms($ctx, $token['url']) as $form) {
                        ($ctx->utility->clean_add)($ctx, $form);
                    }
                }
                $feature->keepToken($owner, $transfer['slot'], $token);
                $err->resume = $token;
            } else {
                ($out['abort'])();
                $feature->dropToken($owner, $transfer['slot'], $out['part']);
            }
            throw $err;
        };

        // The Content-Digest a continuation offers, checked over its own bytes.
        $partOf = function (ProjectNameResponse $answer) use (&$part, $plugins, $env, $hasher, $fail, $ctx): void {
            $offered = '' !== ProjectNameTransfer::contentCoding($answer->headers) || !isset($plugins['digest']) ?
                null : ($env['offeredDigest'])(($env['headerValue'])($answer->headers, 'content-digest'));
            if (true === ($offered['invalid'] ?? null)) {
                $fail($ctx->make_error('binary_digest_mismatch', "The server's {$offered['algorithm']} " .
                    'digest is not a base64 value.'));
            }
            $part = null === $offered ? null : ['digest' => $offered, 'hash' => $hasher($offered)];
        };

        // A whole answer (a 200) replaces whatever the partial held.
        $whole = function (ProjectNameResponse $answer, array $ex) use (&$offset, &$total, &$digest, &$etag, $out,
            $env): void {
            ($out['truncate'])();
            $offset = 0;
            $total = $ex['length'];
            $digest = $ex['digest'];
            $etag = trim(($env['headerValue'])($answer->headers, 'etag'));
        };

        try {
            // A token's partial takes only its continuation, or a whole file
            // where a restart is allowed; anything else leaves it as it was.
            if (null !== $from) {
                if (null !== self::continues($env, $res, $from['offset'], $from['size'], $from['etag'])) {
                    $offset = $from['offset'];
                    $total = $from['size'];
                    $digest = true === ($expect['coded'] ?? null) ? null : $transfer['digest'] ??
                        ($env['offeredDigest'])(($env['headerValue'])($res->headers, 'repr-digest'));
                    if (true === ($digest['invalid'] ?? null)) {
                        $fail($ctx->make_error('binary_digest_mismatch', "The server's {$digest['algorithm']} " .
                            'digest is not a base64 value.'));
                    }
                    if (!isset($plugins['digest'])) {
                        $digest = null;
                    }
                    // Only a digest of the whole file can stand for it.
                    if (null === $digest && true === ($opts['requireDigest'] ?? null)) {
                        $settled = true;
                        $letGo($res);
                        ($out['keep'])();
                        throw $ctx->make_error('binary_digest_required', 'The server offered no digest of the ' .
                            'whole file with the rest of it, and this SDK requires one (option ' .
                            ProjectNameOption::featurePath('binary', 'requireDigest') . ').');
                    }
                    $partOf($res);
                    $transfer['restarted'] = false;
                } elseif (206 === $res?->status || !$restart) {
                    $settled = true;
                    $letGo($res);
                    ($out['keep'])();
                    throw 206 === $res?->status ? self::invalid($ctx, 'the server answered a range other than ' .
                        'the rest of the file') : ($etag !== $from['etag'] ?
                        $ctx->make_error('binary_changed', 'The file changed since the partial was kept.') :
                        self::invalid($ctx, 'the server answered the whole file where the rest was asked for'));
                } else {
                    try {
                        $whole($res, $expect);
                    } catch (\Throwable $err) {
                        $fail($err);
                    }
                    $transfer['restarted'] = true;
                }
            }

            $hash = $hasher($digest);
            if (null !== $hash && 0 < $offset) {
                foreach (($out['read'])() as $chunk) {
                    ($hash['update'])($chunk);
                }
            }
            $transfer['total'] = $total;
            $transfer['count'] = $offset;

            // One answer's body appended to the partial: null when it is whole. The
            // answer is let go however its body ends, before the rest is asked for.
            $drain = function () use (&$res, &$offset, &$total, &$expect, &$hash, &$part, $env, $ctx, $out,
                $transfer, $shorts, $letGo): ?\Throwable {
                $answer = $res;
                try {
                    foreach (($env['bodyChunks'])($answer) as $chunk) {
                        $len = strlen($chunk);
                        if (null !== $total && $total < $offset + $len) {
                            throw $ctx->make_error('binary_truncated', "The server sent more than the {$total} " .
                                'bytes it declared.');
                        }
                        if (null !== $expect['cap'] && $expect['cap'] < $offset + $len) {
                            throw $ctx->make_error('binary_too_large', "response: body is longer than " .
                                "{$expect['capName']} ({$expect['cap']} bytes)");
                        }
                        if (null !== $hash) {
                            ($hash['update'])($chunk);
                        }
                        if (null !== ($part['hash'] ?? null)) {
                            ($part['hash']['update'])($chunk);
                        }
                        ($out['write'])($chunk);
                        $offset += $len;
                        $transfer['count'] = $offset;
                        ($transfer['tick'])(false);
                        ProjectNameBinaryUtility::cancelled($ctx);
                    }
                } catch (\Throwable $err) {
                    return $err;
                } finally {
                    $letGo($answer);
                }
                if (null !== $total && $offset !== $total) {
                    $short = $ctx->make_error('binary_truncated', "The server sent {$offset} of the {$total} " .
                        'bytes it declared.');
                    $shorts[$short] = true;
                    return $short;
                }
                return null;
            };

            $resumable = fn (?\Throwable $err): bool => null !== $err &&
                (isset($shorts[$err]) || !in_array(self::code($err), self::FINAL, true)) &&
                !ProjectNameControl::cancelled($ctx->ctrl->signal ?? null);

            // The rest of the file asked again, from what is verified so far: by its
            // link where it has one.
            $again = function () use (&$offset, &$total, &$etag, $ctx, $feature, $transfer): mixed {
                $range = 'bytes=' . $offset . '-' . (null === $total ? '' : (string)($total - 1));
                if (is_callable($transfer['again'] ?? null)) {
                    try {
                        return ($transfer['again'])($ctx, ['range' => $range, 'if-range' => $etag]);
                    } catch (\Throwable $e) {
                        return $e;
                    }
                }
                $step = $ctx->spec?->step;
                [$def, $err] = ($ctx->utility->make_fetch_def)($ctx);
                if (null !== $ctx->spec) {
                    $ctx->spec->step = $step;
                }
                if (null !== $err) {
                    return $err;
                }
                $headers = [];
                foreach ($def['headers'] ?? [] as $name => $value) {
                    if (!in_array(strtolower((string)$name), ['range', 'if-range'], true)) {
                        $headers[$name] = $value;
                    }
                }
                $headers['range'] = $range;
                $headers['if-range'] = $etag;
                $def['headers'] = $headers;
                try {
                    [$got, $gerr] = $feature->ready($ctx, $transfer, (string)$def['method'],
                        fn (): array => ($ctx->utility->fetcher)($ctx, $def['url'], $def));
                } catch (\Throwable $e) {
                    return $e;
                }
                if (null !== $gerr) {
                    ProjectNameTransfer::cancelBody($got);
                    return $gerr instanceof \Throwable ? $gerr : new \RuntimeException((string)$gerr);
                }
                return is_array($got) ? new ProjectNameResponse($got) : null;
            };

            $attempt = ($transfer['attempt'] ?? 0) + 1;
            $transfer['attempt'] = $attempt;
            for ($failure = $drain(); null !== $failure; $failure = $drain()) {
                if (!$resumable($failure) || 0 === $offset || !self::strong($etag) || $attempts <= $attempt) {
                    $fail($failure);
                }

                for (;;) {
                    $transfer['attempt'] = $attempt + 1;
                    $next = $again();
                    $attempt = $transfer['attempt'];
                    if (!$next instanceof ProjectNameResponse) {
                        if ($attempts <= $attempt || (null !== $next && !$resumable($next))) {
                            $fail($next ?? $failure);
                        }
                        continue;
                    }

                    if (206 === $next->status) {
                        $res = $next;
                        $end = self::continues($env, $next, $offset, $total, $etag);
                        if (null === $end) {
                            $fail($ctx->make_error('binary_truncated', 'The server answered a resume with a ' .
                                'range other than the rest of the file.'));
                        }
                        $total = $end;
                        $transfer['total'] = $total;
                        try {
                            ProjectNameTransfer::answeredFile($ctx, $next->headers,
                                false !== ($opts['identity'] ?? null), $transfer['media'] ?? null);
                        } catch (\Throwable $err) {
                            $fail($err);
                        }
                        $partOf($next);
                        $transfer['restarted'] = false;
                        break;
                    }

                    if (200 === $next->status) {
                        $answered = trim(($env['headerValue'])($next->headers, 'etag'));
                        if (!$restart && $answered !== $etag) {
                            $res = $next;
                            $fail($ctx->make_error('binary_changed', 'The file changed during the download, and ' .
                                'this SDK does not restart one (option restart: false).'));
                        }
                        $asked = $transfer['range'] ?? null;
                        unset($transfer['range']);
                        try {
                            $ex = $feature->expected($ctx, $next, $transfer, 'sink');
                        } catch (\Throwable $err) {
                            $res = $next;
                            $fail($err);
                        } finally {
                            if (null !== $asked) {
                                $transfer['range'] = $asked;
                            }
                        }
                        $res = $next;
                        $part = null;
                        try {
                            $whole($next, $ex);
                        } catch (\Throwable $err) {
                            // Raised as it is: the unsettled exit lets the answer and the
                            // partial go, and a token naming the partial goes too.
                            $feature->dropToken($owner, $transfer['slot'], $out['part']);
                            throw $err;
                        }
                        $expect = $ex;
                        $hash = $hasher($digest);
                        $transfer['total'] = $total;
                        $transfer['count'] = 0;
                        $transfer['restarted'] = true;
                        break;
                    }

                    $res = $next;
                    $fail($ctx->make_error('binary_truncated', "The download broke at {$offset}" .
                        (null === $total ? '' : " of {$total}") . ' bytes, and a resume was answered with status ' .
                        "{$next->status}."));
                }
            }

            if (null !== ($part['hash'] ?? null) && ($part['hash']['digest'])() !== $part['digest']['value']) {
                $fail($ctx->make_error('binary_digest_mismatch', 'The rest of the file does not match its ' .
                    "{$part['digest']['algorithm']} digest."));
            }

            $info = $transfer['info'] ?? [];
            if (null !== $hash) {
                if (($hash['digest'])() !== $digest['value']) {
                    $fail($ctx->make_error('binary_digest_mismatch', 'The file does not match its ' .
                        "{$digest['algorithm']} digest."));
                }
                $info['digest'] = ['algorithm' => $digest['algorithm'], 'verified' => true];
                $transfer['info'] = $info;
            } elseif (null !== $digest) {
                $info['digest'] = ['algorithm' => $digest['algorithm'], 'verified' => false];
                $transfer['info'] = $info;
            }

            $settled = true;
            try {
                ($out['commit'])();
            } catch (\Throwable $err) {
                ($out['abort'])();
                throw $err;
            }
            $feature->dropToken($owner, $transfer['slot'], $out['part']);
        } finally {
            // Whatever leaves before the partial is settled removes it.
            if (!$settled) {
                try {
                    ($out['abort'])();
                } catch (\Throwable $_e) {
                }
                $letGo($res);
            }
        }
    }

    public static function plugin(): array
    {
        return [
            'name' => 'resume',
            'check' => fn (ProjectNameContext $ctx, mixed $token, array $call): array =>
                self::check($ctx, $token, $call),
            'receive' => function (object $feature, array $env, ProjectNameContext $ctx, ?ProjectNameResponse $response,
                \ArrayObject $transfer, array $expect, array $out): void {
                self::receive($feature, $env, $ctx, $response, $transfer, $expect, $out);
            },
        ];
    }
}
