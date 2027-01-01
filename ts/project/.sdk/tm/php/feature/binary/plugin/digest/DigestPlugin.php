<?php
declare(strict_types=1);

// ProjectName SDK binary feature: digest plugin

// A hash fed chunk by chunk, read as base64.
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
            // The hash that an upload in parts states, by the name that the model gives it.
            // SHA-1 and MD5 are for an API that asks for one, and verify no file.
            'checksum' => function (string $name): array {
                $hash = hash_init($name);
                return [
                    'update' => function (string $chunk) use ($hash): void { hash_update($hash, $chunk); },
                    'digest' => fn (bool $hex = false): string => $hex ? hash_final(hash_copy($hash)) :
                        base64_encode(hash_final(hash_copy($hash), true)),
                ];
            },
        ];
    }
}
