<?php
declare(strict_types=1);

// ProjectName SDK binary feature: one request at the URL of a link

require_once __DIR__ . '/../../../../core/Error.php';
require_once __DIR__ . '/../../../../core/Response.php';
require_once __DIR__ . '/../../../../core/Result.php';
require_once __DIR__ . '/../../../../core/Spec.php';
require_once __DIR__ . '/../../../../utility/Fetcher.php';
require_once __DIR__ . '/../../../../utility/Media.php';
require_once __DIR__ . '/../../../../utility/Option.php';
require_once __DIR__ . '/../../../../utility/Origin.php';
require_once __DIR__ . '/../../../../utility/Plain.php';
require_once __DIR__ . '/../../../../utility/PrepareHeaders.php';
require_once __DIR__ . '/../../../../utility/ResultBody.php';
require_once __DIR__ . '/../../../../utility/Transfer.php';

class ProjectNameBinaryLinkRequest
{
    // A number this large is a time, in milliseconds or seconds: a smaller one
    // is how long the link lasts.
    private const EPOCH_MS = 1e12;
    private const EPOCH_S = 1e9;
    // The last time that a date holds in every target, and the last that ISO
    // 8601 writes with a year of four digits, in milliseconds.
    private const LAST_TIME = 8.64e15;
    private const LAST_ISO = 253402300799999;

    private const TIME = '/^(\d{4})-(\d\d)-(\d\d)(?:[T ](\d\d):(\d\d)(?::(\d\d)(?:\.(\d+))?)?' .
        '\s*(?:Z|([+-])(\d\d):?(\d\d)?)?)?\z/i';
    // As HTTP and mail write one.
    private const NAMED_TIME = '/^(?:[a-z]{3,9},? +)?(\d\d?)[ -]([a-z]{3})[ -](\d{4}) +(\d\d):(\d\d)(?::(\d\d))?' .
        '(?: *(?:GMT|UTC?|Z|([+-])(\d\d):?(\d\d)))?\z/i';
    private const MONTHS = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];

    public static function headerTexts(mixed $given): array
    {
        $out = [];
        foreach (ProjectNamePlain::nameMap($given) ?? [] as $name => $value) {
            if (null !== $value) {
                $out[strtolower((string)$name)] = ProjectNamePlain::wireText($value);
            }
        }
        return $out;
    }

    // The text of a URL as a JavaScript client reads it: cURL sends a space, or a
    // byte that is no ASCII, as it is given.
    private static function urlText(string $given): string
    {
        [$path, $query] = explode('?', str_replace(["\t", "\r", "\n"], '', trim($given)), 2) + ['', null];
        $coded = fn (string $raw, string $text): string => (string)preg_replace_callback(
            '/[\x00-\x20\x7f-\xff"<>' . $raw . ']/', fn (array $m): string => rawurlencode($m[0]), $text);
        return $coded('`{}|^', strtr($path, '\\', '/')) . (null === $query ? '' : '?' . $coded("'", $query));
    }

    // A URL in full, resolved by the one it stands in, or null for no URL.
    public static function parsed(string $given, ?string $base = null): ?string
    {
        $text = self::urlText($given);
        // One whose host is left out would be resolved to the host it stands in.
        if (1 === preg_match('~^(?:https?:)?//(?:[/?#]|$)~i', $text)) {
            return null;
        }
        $url = ProjectNameFetcher::resolveLocation($base ?? '', $text);
        if (null === $url || 1 !== preg_match('~^([^:]+):(?://([^/?]*))?([^?]*)(\?.*)?\z~', $url, $part)) {
            return null;
        }
        $scheme = strtolower($part[1]);
        if (!in_array($scheme, ['http', 'https'], true)) {
            return $url;
        }
        $user = substr($part[2], 0, (int)strrpos('@' . $part[2], '@'));
        if (1 !== preg_match('~^(\[[0-9a-f:.]+\]|[^:\[\]]+)(?::(\d*))?\z~i', substr($part[2], strlen($user)), $at) ||
            65535 < (int)($at[2] ?? 0)) {
            return null;
        }
        $port = (int)($at[2] ?? 0);
        return $scheme . '://' . $user . strtolower($at[1]) .
            (0 === $port || ('https' === $scheme ? 443 : 80) === $port ? '' : ':' . $port) .
            ('' === $part[3] ? '/' : $part[3]) . ($part[4] ?? '');
    }

    public static function refused(ProjectNameContext $ctx, string $why): ProjectNameError
    {
        return $ctx->make_error('binary_link_refused', 'The file transfer does not use its link: ' . $why . '.');
    }

    public static function urlOf(ProjectNameContext $ctx, mixed $given, ?string $base = null): string
    {
        return self::parsed(ProjectNamePlain::wireText($given), $base) ?? throw self::refused($ctx, 'it is not a URL');
    }

    // The client's base, which stands for the answer where there was none.
    public static function baseOf(ProjectNameContext $ctx): ?string
    {
        $base = ProjectNameOption::option($ctx, ProjectNameOption::entry('base'));
        return self::parsed(ProjectNamePlain::wireText($base));
    }

    public static function isoTime(float $at): string
    {
        if (self::LAST_ISO < $at) {
            return '9999-12-31T23:59:59.999Z';
        }
        $second = (int)floor($at / 1000);
        return gmdate('Y-m-d\TH:i:s', $second) . sprintf('.%03dZ', (int)$at - 1000 * $second);
    }

    // A time in milliseconds, one without an offset taken as UTC. Null where the
    // text is none, or is a time that no date holds. strtotime reads words too,
    // and a time without an offset in the process's own zone.
    private static function timeOf(string $text): ?float
    {
        $part = null;
        if (1 === preg_match(self::TIME, $text, $m, PREG_UNMATCHED_AS_NULL)) {
            [, $year, $month, $day, $hour, $minute, $second, $part, $sign, $hours, $minutes] = $m;
        } elseif (1 === preg_match(self::NAMED_TIME, $text, $m, PREG_UNMATCHED_AS_NULL)) {
            [, $day, $named, $year, $hour, $minute, $second, $sign, $hours, $minutes] = $m;
            $month = (int)array_search(strtolower($named), ['', ...self::MONTHS], true);
        } else {
            return null;
        }
        if (!checkdate((int)$month, (int)$day, (int)$year) || 23 < (int)$hour || 59 < max((int)$minute, (int)$second)) {
            return null;
        }
        $at = (new \DateTimeImmutable('@0'))->setDate((int)$year, (int)$month, (int)$day)
            ->setTime((int)$hour, (int)$minute, (int)$second)->getTimestamp();
        $away = 3600 * (int)$hours + 60 * (int)$minutes;
        return 1000.0 * ('-' === $sign ? $at + $away : $at - $away) + (int)substr($part . '000', 0, 3);
    }

    // When a link ends: at a time, or after a number of seconds from now. Null
    // where the text is neither.
    /** @return array{at: float, lasting: bool}|null */
    public static function endOf(mixed $stated): ?array
    {
        if ($stated instanceof \DateTimeInterface) {
            return ['at' => 1000 * (float)$stated->format('U.u'), 'lasting' => false];
        }
        $text = trim(ProjectNamePlain::wireText($stated));
        if (1 !== preg_match('/^\d+(\.\d+)?\z/', $text)) {
            $at = self::timeOf($text);
            return null === $at ? null : ['at' => $at, 'lasting' => false];
        }
        $count = (float)$text;
        if ($count < self::EPOCH_S) {
            return ['at' => 1000 * (microtime(true) + $count), 'lasting' => true];
        }
        $at = self::EPOCH_MS <= $count ? $count : 1000 * $count;
        return self::LAST_TIME < $at ? null : ['at' => $at, 'lasting' => false];
    }

    public static function keyHeader(ProjectNameContext $ctx): string
    {
        return (string)(ProjectNameOption::featureOption($ctx, 'idempotency', 'header') ?: 'Idempotency-Key');
    }

    // What must hold before a request goes to a link's URL. `$unfit` is what the
    // call itself has against the link.
    public static function admit(ProjectNameContext $ctx, array $link, string $method, ?string $unfit = null): void
    {
        ProjectNameTransfer::registerCapability($ctx, $link['url']);
        ProjectNameTransfer::registerStated($ctx, $link['headers']);
        ProjectNameTransfer::registerStated($ctx, $link['form']['fields'] ?? null);

        $why = ProjectNameTransfer::linkRefusal($ctx, $link['from'] ?? null, $link['url']) ?? $unfit;
        if (null !== $why) {
            throw self::refused($ctx, $why);
        }
        $allowed = ProjectNameOption::option($ctx, ProjectNameOption::derived('allowmethod'));
        // A HEAD asks for less than the GET does.
        if (!ProjectNameOption::allows($allowed, $method) &&
            !('HEAD' === $method && ProjectNameOption::allows($allowed, 'GET'))) {
            $shown = ProjectNameOption::option($ctx, ProjectNameOption::entry('allow.method'));
            throw $ctx->make_error('spec_method_allow', "Method \"{$method}\" not allowed by SDK option " .
                ProjectNameOption::path('allow.method') . ' value: "' . ProjectNameOption::listed($shown) . '"');
        }

        if (ProjectNameControl::cancelled($ctx->ctrl->signal)) {
            throw $ctx->make_error('request_aborted', 'request aborted');
        }
    }

    // Sends the request as direct() would to one of the API's origins, and bare
    // to any other. Answers as a transport does.
    public static function ask(ProjectNameContext $ctx, array $link, array $given): array
    {
        return ProjectNameOrigin::apiOrigin($ctx, $link['url'], $link['fact']) ?
            self::own($ctx, $link['url'], $given) : ProjectNameFetcher::bareRequest($ctx, $link['url'], $given);
    }

    private static function own(ProjectNameContext $ctx, string $url, array $given): array
    {
        $client = $ctx->client;
        $utility = $ctx->utility;
        $transfer = $given['transfer'];
        $base = substr($url, 0, strcspn($url, '/?', 8) + 8);
        $path = strtr(substr($url, strlen($base)), ['{' => '%7B', '}' => '%7D']);
        $made = ($utility->make_context)([
            'opname' => 'direct', 'ctrl' => ['headers' => $ctx->ctrl->headers, 'signal' => $ctx->ctrl->signal],
        ], $client->get_root_ctx());
        $made->out['direct'] = ['path' => $path, 'headers' => $given['headers']];
        $sent = ($utility->prepare_headers)($made);
        ProjectNamePrepareHeaders::dropHeaders($sent, [strtolower(self::keyHeader($ctx))]);
        if ('read' === $transfer['direction'] && '' === ProjectNameMedia::headerValue($sent, 'accept')) {
            $sent['accept'] = $transfer['media'];
        }
        $made->spec = new ProjectNameSpec([
            'base' => $base, 'path' => $path, 'followed' => true, 'method' => $given['method'],
            'headers' => $sent, 'step' => 'start',
        ]);
        ($client->_secrets ?? null)?->PreSpec($made);
        [, $err] = ($utility->prepare_auth)($made);
        if (null !== $err) {
            throw self::raised($ctx, $err);
        }
        [$fetchdef, $err] = ($utility->make_fetch_def)($made);
        if (null !== $err) {
            throw self::raised($ctx, $err);
        }
        $headers = $fetchdef['headers'];
        ProjectNamePrepareHeaders::dropHeaders($headers, array_map('strval', array_keys($given['headers'])));
        $transfer['names'] = ProjectNamePrepareHeaders::ownNames($made);
        return ($utility->fetcher)($ctx, $fetchdef['url'],
            ['headers' => array_replace($headers, $given['headers'])] + $given + $fetchdef);
    }

    // An error as the SDK's own, which the response step takes: a transport may
    // answer another's, or a plain text.
    public static function raised(ProjectNameContext $ctx, mixed $err): ProjectNameError
    {
        if ($err instanceof ProjectNameError) {
            return $err;
        }
        $thrown = $err instanceof \Throwable ? $err : null;
        $own = $ctx->make_error('', $thrown?->getMessage() ?? ProjectNamePlain::wireText($err));
        $own->cause = $thrown;
        return $own;
    }

    // The transport runs to its end: a request whose signal was set meanwhile is
    // cancelled, whatever the transport returned for it.
    public static function answered(ProjectNameContext $ctx, array $returned): array
    {
        [$answer, $err] = $returned;
        $failed = match (true) {
            ProjectNameControl::cancelled($ctx->ctrl->signal) => $ctx->make_error('request_aborted', 'request aborted'),
            (bool)$err => self::raised($ctx, $err),
            null === $answer => $ctx->make_error('request_no_response', 'response: undefined'),
            !is_array($answer) => $ctx->make_error('request_invalid_response', 'response: invalid type'),
            default => null,
        };
        if (null !== $failed) {
            // A transport may return an answer beside its error.
            ProjectNameTransfer::cancelBody($answer);
            throw $failed;
        }
        return $answer;
    }

    // The call's result takes an answer without its body, which is the far end's.
    public static function noted(ProjectNameContext $ctx, array $link, array $answer): void
    {
        ProjectNameTransfer::registerLocation($ctx, $link['url'], $answer);
        $ctx->response = new ProjectNameResponse(array_intersect_key($answer, ['status' => 1, 'statusText' => 1,
            'headers' => 1]));
        $ctx->result->status = $ctx->response->status;
        $ctx->result->status_text = $ctx->response->status_text;
    }

    // The error for a far end's refusal, with its status and the start of its text.
    public static function failed(ProjectNameContext $ctx, array $answer, string $what,
        string $code = 'binary_link_failed'): ProjectNameError
    {
        $response = new ProjectNameResponse($answer);
        $err = $ctx->make_error($code, $what . ' (' . ProjectNameResultBody::answerDetail($ctx, $response) . ').');
        $err->status = $response->status;
        return $err;
    }

    public static function directAllowed(ProjectNameContext $root): void
    {
        if (!ProjectNameOption::allows(
            ProjectNameOption::option($root, ProjectNameOption::derived('allowop')), 'direct')) {
            $shown = ProjectNameOption::option($root, ProjectNameOption::entry('allow.op'));
            throw new ProjectNameError('direct_allow', 'ProjectNameSDK: direct: operation not allowed by SDK option ' .
                ProjectNameOption::path('allow.op') . ' value: "' . ProjectNameOption::listed($shown) . '"');
        }
    }

    // Runs a call that is no operation, so that has no hooks, and gives its
    // failure as direct() does. An error is made anew: a transport may share one.
    public static function hookless(ProjectNameContext $root, ?array $ctrl, \ArrayObject $transfer, callable $run): void
    {
        $ctx = ($root->utility->make_context)(
            ['opname' => 'direct', 'ctrl' => ['transfer' => $transfer] + ($ctrl ?? [])], $root);
        $ctx->result = new ProjectNameResult([]);
        $transfer['via'] = 'link';
        try {
            $run($ctx);
            $ctx->result->ok = true;
        } catch (\Throwable $thrown) {
            $own = self::raised($ctx, $thrown);
            $prefix = 'ProjectNameSDK: direct: ';
            $err = $ctx->make_error($own->sdk_code, (str_starts_with($own->msg, $prefix) ? '' : $prefix) . $own->msg);
            $err->resume = $own->resume;
            $err->timeout = $own->timeout;
            $err->cause = $own->cause;
            $err->status = $ctx->result->status;
            $ctx->ctrl->err = ($ctx->utility->clean)($ctx, $err);
            if (false !== $ctx->ctrl->throw_err) {
                throw $err;
            }
        }
    }
}
