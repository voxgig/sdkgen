<?php
declare(strict_types=1);

// ProjectName SDK binary feature: session-rufh plugin
//
// "Resumable Uploads for HTTP", pinned to draft-ietf-httpbis-resumable-upload-16
// (interop version 11): appends carry Upload-Offset and Upload-Complete, the
// last one true, and a server's Upload-Limit max-append-size bounds each.

require_once __DIR__ . '/../../../../utility/Media.php';
require_once __DIR__ . '/../../../../utility/Transfer.php';

// Each offset or size: digits only, null when absent, UNFIT past a safe integer.
class ProjectNameBinarySessionRufhPlugin
{
    private const REVISION = 'draft-ietf-httpbis-resumable-upload-16';
    private const INTEROP_VERSION = '11';
    private const APPEND_TYPE = 'application/partial-upload';

    // A header's value without the parameters a structured field may carry.
    private static function bareItem(mixed $headers, string $name): string
    {
        return trim(explode(';', ProjectNameMedia::headerValue($headers, $name))[0]);
    }

    private static function integerOf(mixed $headers, string $name): ?int
    {
        return ProjectNameTransfer::headerInteger([$name => self::bareItem($headers, $name)], $name);
    }

    // Upload-Complete is a structured boolean; anything else says nothing.
    public static function completeOf(mixed $headers): ?bool
    {
        $text = self::bareItem($headers, 'upload-complete');
        return '?1' === $text ? true : ('?0' === $text ? false : null);
    }

    // Upload-Limit is a structured dictionary; only max-append-size bounds an append.
    public static function limitOf(mixed $headers): ?int
    {
        foreach (explode(',', ProjectNameMedia::headerValue($headers, 'upload-limit')) as $item) {
            if (1 === preg_match('/^\s*max-append-size\s*=\s*(\d+)\s*(?:;.*)?$/D', $item, $m) &&
                strlen(ltrim($m[1], '0')) < 17) {
                $n = (int)$m[1];
                if (0 < $n && $n <= ProjectNameTransfer::MAX_SAFE) {
                    return $n;
                }
            }
        }
        return null;
    }

    public static function plugin(): array
    {
        $offsetHeaders = fn (): array => ['upload-draft-interop-version' => self::INTEROP_VERSION];
        $appendHeaders = fn (int $offset, int $length, bool $last): array => [
            'upload-draft-interop-version' => self::INTEROP_VERSION,
            'upload-offset' => (string)$offset,
            'upload-complete' => $last ? '?1' : '?0',
            'content-type' => self::APPEND_TYPE,
        ];
        $offsetOf = fn (mixed $headers): ?int => self::integerOf($headers, 'upload-offset');
        $sizeOf = fn (mixed $headers): ?int => self::integerOf($headers, 'upload-length');
        return [
            'name' => 'session-rufh',
            'dialect' => 'ietf',
            'revision' => self::REVISION,
            'offsetHeaders' => $offsetHeaders,
            'appendHeaders' => $appendHeaders,
            'offsetOf' => $offsetOf,
            'sizeOf' => $sizeOf,
            'limitOf' => fn (mixed $headers): ?int => self::limitOf($headers),
            'completeOf' => fn (mixed $headers): ?bool => self::completeOf($headers),
            'link' => [
                'signals' => true,
                'offset' => fn (?int $_size): array => ['method' => 'HEAD', 'headers' => $offsetHeaders()],
                'append' => fn (int $offset, int $length, ?int $_size, bool $last): array =>
                    ['method' => 'PATCH', 'headers' => $appendHeaders($offset, $length, $last)],
                'abandon' => fn (): array => ['method' => 'DELETE', 'headers' => $offsetHeaders()],
                'told' => fn (array $answer): array => [
                    'offset' => $offsetOf($answer['headers']), 'size' => $sizeOf($answer['headers']),
                    'limit' => self::limitOf($answer['headers']), 'complete' => self::completeOf($answer['headers']),
                ],
                'far' => [
                    'asked' => fn (string $method, array $headers): array =>
                        'PATCH' === $method ? ['phase' => 'append', 'offset' => $offsetOf($headers)] :
                            ['phase' => 'HEAD' === $method ? 'offset' : 'abandon'],
                    'answer' => fn (array $held): array => [
                        'status' => 'append' === $held['phase'] && $held['complete'] ? 200 : 204,
                        'headers' => $offsetHeaders() + ('abandon' === $held['phase'] ? [] : [
                            'upload-offset' => (string)$held['offset'],
                            'upload-complete' => $held['complete'] ? '?1' : '?0',
                        ]) + ('offset' !== $held['phase'] || null === $held['size'] ? [] :
                            ['upload-length' => (string)$held['size']]),
                    ],
                ],
            ],
        ];
    }
}
