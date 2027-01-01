<?php
declare(strict_types=1);

// ProjectName SDK binary feature: session-google plugin
//
// Google's resumable upload: ranges put to the URL that opening one answers. Its
// status says whether the file is there, and a header how much of it is until then.

require_once __DIR__ . '/../../../../utility/Media.php';
require_once __DIR__ . '/../../../../utility/Transfer.php';

class ProjectNameBinarySessionGooglePlugin
{
    private const REVISION = 'google resumable upload';
    private const PARTIAL = 308;
    // Each append but the last is a multiple of this.
    private const GRAIN = 262144;

    // How many bytes are held: none where the answer names no range, UNFIT for
    // one that cannot be read.
    private static function offsetOf(array $headers): int
    {
        $range = ProjectNameMedia::headerValue($headers, 'range');
        if ('' === $range) {
            return 0;
        }
        $last = 1 === preg_match('/^\s*bytes=0-(\d+)\s*\z/i', $range, $m) ?
            (int)ProjectNameTransfer::headerInteger(['last' => $m[1]], 'last') : ProjectNameTransfer::UNFIT;
        return ProjectNameTransfer::UNFIT === $last ? $last : $last + 1;
    }

    public static function plugin(): array
    {
        return [
            'name' => 'session-google',
            'dialect' => 'google',
            'revision' => self::REVISION,
            'link' => [
                'signals' => true,
                'grain' => self::GRAIN,
                'sized' => true,
                'partial' => [self::PARTIAL],
                'offset' => fn (?int $size): array => [
                    'method' => 'PUT', 'headers' => ['content-length' => '0', 'content-range' => "bytes */{$size}"],
                ],
                'append' => fn (int $offset, int $length, ?int $size, bool $_last): array => [
                    'method' => 'PUT', 'headers' => ['content-range' =>
                        'bytes ' . (0 === $length ? '*' : $offset . '-' . ($offset + $length - 1)) . "/{$size}"],
                ],
                'abandon' => fn (): array => ['method' => 'DELETE', 'headers' => ['content-length' => '0']],
                'told' => fn (array $answer): array => match ($answer['status']) {
                    self::PARTIAL => ['offset' => self::offsetOf($answer['headers']), 'complete' => false],
                    200, 201 => ['offset' => 'offset' === $answer['phase'] ? $answer['size'] : null,
                        'complete' => true],
                    default => [],
                },
                'far' => [
                    'asked' => function (string $method, array $headers): array {
                        $range = trim(ProjectNameMedia::headerValue($headers, 'content-range'));
                        $from = 1 === preg_match('/^bytes (\d+)/', $range, $m) ?
                            ProjectNameTransfer::headerInteger(['at' => $m[1]], 'at') : null;
                        if ('DELETE' === $method) {
                            return ['phase' => 'abandon'];
                        }
                        return null === $from && !str_ends_with($range, '/0') ? ['phase' => 'offset'] :
                            ['phase' => 'append', 'offset' => $from ?? 0];
                    },
                    'answer' => fn (array $held): array => 'abandon' === $held['phase'] ? ['status' => 499] :
                        ($held['complete'] ? ['status' => 200, 'json' => $held['record']] :
                        ['status' => self::PARTIAL, 'headers' =>
                            0 === $held['offset'] ? [] : ['range' => 'bytes=0-' . ($held['offset'] - 1)]]),
                ],
            ],
        ];
    }
}
