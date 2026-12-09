<?php
declare(strict_types=1);

// ProjectName SDK binary feature: digest plugin

// A hash fed chunk by chunk, read once as base64. MD5 is not one.
class ProjectNameBinaryDigestPlugin
{
    private const ALGORITHMS = ['sha-256' => 'sha256', 'sha-512' => 'sha512'];

    public static function plugin(): array
    {
        return [
            'name' => 'digest',
            'hasher' => function (string $algorithm): array {
                $hash = hash_init(self::ALGORITHMS[$algorithm]);
                return [
                    'update' => function (string $chunk) use ($hash): void { hash_update($hash, $chunk); },
                    'digest' => fn (): string => base64_encode(hash_final($hash, true)),
                ];
            },
        ];
    }
}
