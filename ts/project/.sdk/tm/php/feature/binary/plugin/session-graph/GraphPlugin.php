<?php
declare(strict_types=1);

// ProjectName SDK binary feature: session-graph plugin
//
// Microsoft Graph's upload session: ranges put to the URL that
// createUploadSession answers, which says in JSON what it still expects.

require_once __DIR__ . '/../../../../utility/Media.php';
require_once __DIR__ . '/../../../../utility/Transfer.php';

class ProjectNameBinarySessionGraphPlugin
{
    private const REVISION = 'microsoft graph 1.0';
    // Each append but the last is a multiple of this, and each is under 60 MiB.
    private const GRAIN = 327680;
    private const MOST = 191 * self::GRAIN;

    private static function start(string $form, mixed $text): int
    {
        return is_string($text) && 1 === preg_match($form, $text, $m) ?
            (int)ProjectNameTransfer::headerInteger(['at' => $m[1]], 'at') : ProjectNameTransfer::UNFIT;
    }

    // The lowest start of the ranges a session expects: its list need not name
    // each of them. UNFIT where the answer holds no list that can be read.
    private static function offsetOf(mixed $record, ?int $size): ?int
    {
        $ranges = is_array($record) ? ($record['nextExpectedRanges'] ?? null) : null;
        if (!is_array($ranges) || !array_is_list($ranges)) {
            return ProjectNameTransfer::UNFIT;
        }
        // UNFIT is less than any offset.
        $starts = array_map(fn ($range): int => self::start('/^\s*(\d+)\s*-\s*\d*\s*\z/', $range), $ranges);
        return [] === $starts ? $size : min($starts);
    }

    public static function plugin(): array
    {
        return [
            'name' => 'session-graph',
            'dialect' => 'graph',
            'revision' => self::REVISION,
            'link' => [
                'signals' => true,
                'grain' => self::GRAIN,
                'most' => self::MOST,
                'empty' => false,
                'sized' => true,
                'bodied' => true,
                'offset' => fn (?int $_size): array => ['method' => 'GET', 'headers' => []],
                'append' => fn (int $offset, int $length, ?int $size, bool $_last): array => [
                    'method' => 'PUT',
                    'headers' => ['content-range' => "bytes {$offset}-" . ($offset + $length - 1) . "/{$size}"],
                ],
                'abandon' => fn (): array => ['method' => 'DELETE', 'headers' => []],
                // An offset read never completes an upload: the URL is gone once one is.
                'told' => function (array $answer): array {
                    ['phase' => $phase, 'status' => $status, 'record' => $record] = $answer;
                    if ('append' === $phase && in_array($status, [200, 201], true)) {
                        return ['complete' => true];
                    }
                    return 200 <= $status && $status < 300 ? [
                        'offset' => self::offsetOf($record, $answer['size']), 'complete' => false,
                        'expires' => is_array($record) ? ($record['expirationDateTime'] ?? null) : null,
                    ] : [];
                },
                'far' => [
                    'asked' => fn (string $method, array $headers): array => match ($method) {
                        'GET' => ['phase' => 'offset'],
                        'DELETE' => ['phase' => 'abandon'],
                        default => ['phase' => 'append', 'offset' =>
                            self::start('/^bytes (\d+)/', ProjectNameMedia::headerValue($headers, 'content-range'))],
                    },
                    'answer' => function (array $held): array {
                        $append = 'append' === $held['phase'];
                        if ('abandon' === $held['phase']) {
                            return ['status' => 204];
                        }
                        if ($held['complete']) {
                            return $append ? ['status' => 201, 'json' => $held['record']] : ['status' => 404];
                        }
                        return ['status' => $append ? 202 : 200, 'json' => [
                            'expirationDateTime' => $held['expires'], 'nextExpectedRanges' => ["{$held['offset']}-"],
                        ]];
                    },
                ],
            ],
        ];
    }
}
