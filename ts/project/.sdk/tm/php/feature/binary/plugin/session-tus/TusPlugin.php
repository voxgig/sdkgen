<?php
declare(strict_types=1);

// ProjectName SDK binary feature: session-tus plugin
//
// tus 1.0.0, the core protocol: the client sends Tus-Resumable on every
// request, appends with Upload-Offset, and reads the offset back from the
// answer. No extension is asked for.

require_once __DIR__ . '/../../../../utility/Transfer.php';

// Each offset or size: digits only, null when absent, UNFIT past a safe integer.
class ProjectNameBinarySessionTusPlugin
{
    private const VERSION = '1.0.0';
    private const APPEND_TYPE = 'application/offset+octet-stream';

    public static function plugin(): array
    {
        $offsetHeaders = fn (): array => ['tus-resumable' => self::VERSION];
        $appendHeaders = fn (int $offset, int $length, bool $last): array => [
            'tus-resumable' => self::VERSION,
            'upload-offset' => (string)$offset,
            'content-type' => self::APPEND_TYPE,
        ];
        $offsetOf = fn (mixed $headers): ?int => ProjectNameTransfer::headerInteger($headers, 'upload-offset');
        $sizeOf = fn (mixed $headers): ?int => ProjectNameTransfer::headerInteger($headers, 'upload-length');
        return [
            'name' => 'session-tus',
            'dialect' => 'tus',
            'revision' => 'tus 1.0.0',
            'offsetHeaders' => $offsetHeaders,
            'appendHeaders' => $appendHeaders,
            'offsetOf' => $offsetOf,
            'sizeOf' => $sizeOf,
            'link' => [
                'signals' => false,
                'offset' => fn (?int $_size): array => ['method' => 'HEAD', 'headers' => $offsetHeaders()],
                'append' => fn (int $offset, int $length, ?int $_size, bool $last): array =>
                    ['method' => 'PATCH', 'headers' => $appendHeaders($offset, $length, $last)],
                'abandon' => fn (): array => ['method' => 'DELETE', 'headers' => $offsetHeaders()],
                'told' => fn (array $answer): array =>
                    ['offset' => $offsetOf($answer['headers']), 'size' => $sizeOf($answer['headers'])],
                'far' => [
                    'asked' => fn (string $method, array $headers): array =>
                        'PATCH' === $method ? ['phase' => 'append', 'offset' => $offsetOf($headers)] :
                            ['phase' => 'HEAD' === $method ? 'offset' : 'abandon'],
                    'answer' => fn (array $held): array => [
                        'status' => 'offset' === $held['phase'] ? 200 : 204,
                        'headers' => $offsetHeaders() +
                            ('abandon' === $held['phase'] ? [] : ['upload-offset' => (string)$held['offset']]) +
                            ('offset' !== $held['phase'] || null === $held['size'] ? [] :
                                ['upload-length' => (string)$held['size']]),
                    ],
                ],
            ],
        ];
    }
}
