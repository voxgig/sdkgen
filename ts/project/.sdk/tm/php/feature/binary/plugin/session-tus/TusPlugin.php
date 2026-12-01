<?php
declare(strict_types=1);

// ProjectName SDK binary feature: session-tus plugin
//
// tus 1.0.0, the core protocol: the client sends Tus-Resumable on every
// request, appends with Upload-Offset, and reads the offset back from the
// answer. No extension is asked for.

require_once __DIR__ . '/../../../../utility/TransferUtility.php';

// Each offset or size: digits only, null when absent, UNFIT past a safe integer.
class ProjectNameBinarySessionTusPlugin
{
    private const VERSION = '1.0.0';
    private const APPEND_TYPE = 'application/offset+octet-stream';

    public static function plugin(): array
    {
        return [
            'name' => 'session-tus',
            'dialect' => 'tus',
            'revision' => 'tus 1.0.0',
            'offsetHeaders' => fn (): array => ['tus-resumable' => self::VERSION],
            'appendHeaders' => fn (int $offset, int $length, bool $last): array => [
                'tus-resumable' => self::VERSION,
                'upload-offset' => (string)$offset,
                'content-type' => self::APPEND_TYPE,
            ],
            'offsetOf' => fn (mixed $headers): ?int => ProjectNameTransfer::headerInteger($headers, 'upload-offset'),
            'sizeOf' => fn (mixed $headers): ?int => ProjectNameTransfer::headerInteger($headers, 'upload-length'),
        ];
    }
}
