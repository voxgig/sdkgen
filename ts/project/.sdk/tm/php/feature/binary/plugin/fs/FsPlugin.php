<?php
declare(strict_types=1);

// ProjectName SDK binary feature: fs plugin
//
// The one part of the SDK that opens a file: a path named in the caller's
// own code is read as a source, and a download is written beside its
// destination, owner-only and created afresh, then moved into place whole.

require_once __DIR__ . '/../../../../utility/BinaryUtility.php';

// A local file the caller named in their own code. The only reader of a
// path in the SDK: a string anywhere else is content.
class ProjectNameBinaryPathSource extends ProjectNameBinarySourceBase
{
    private const CHUNK = 65536;
    private string $path;
    private int $bytes;

    public function __construct(ProjectNameContext $ctx, mixed $path, array $opts = [])
    {
        parent::__construct(['name' => $opts['name'] ?? (is_string($path) ? basename($path) : null),
            'type' => $opts['type'] ?? null]);
        if (!is_string($path) || '' === $path) {
            throw $ctx->make_error('binary_source_refused', 'binary()->path() takes the path of a file.');
        }
        clearstatcache(true, $path);
        if (!@is_file($path) || !@is_readable($path)) {
            throw $ctx->make_error('binary_source_refused', 'The file given to binary()->path() cannot be read.');
        }
        $this->path = $path;
        $this->bytes = (int)filesize($path);
    }

    public function kind(): string
    {
        return 'path';
    }

    public function size(): ?int
    {
        return $this->bytes;
    }

    public function replayable(): bool
    {
        return true;
    }

    public function open(ProjectNameContext $ctx): iterable
    {
        $changed = fn () => $ctx->make_error('binary_source_refused', 'The file given to binary()->path() ' .
            'changed size since it was named.');
        $file = @fopen($this->path, 'rb');
        if (false === $file) {
            throw $ctx->make_error('binary_source_refused', 'The file given to binary()->path() cannot be read.');
        }
        try {
            if (fstat($file)['size'] !== $this->bytes) {
                throw $changed();
            }
            for ($left = $this->bytes; 0 < $left;) {
                $piece = fread($file, min(self::CHUNK, $left));
                if (false === $piece || '' === $piece) {
                    throw $changed();
                }
                $left -= strlen($piece);
                yield $piece;
            }
        } finally {
            fclose($file);
        }
    }
}


class ProjectNameBinaryFsPlugin
{
    private static function exists(ProjectNameContext $ctx): ProjectNameError
    {
        return $ctx->make_error('binary_exists', 'The destination exists; pass overwrite: true to replace it.');
    }

    // The caller's destination, checked before any request: a link, a
    // directory or a special file there is refused, and an existing file is
    // kept unless overwrite.
    public static function target(ProjectNameContext $ctx, mixed $path, ?array $opts): string
    {
        if (!is_string($path) || '' === $path) {
            throw $ctx->make_error('binary_path_refused', 'save() takes the path of the file to write.');
        }
        $file = str_starts_with($path, '/') ? $path : getcwd() . '/' . $path;
        clearstatcache(true, $file);
        $stat = @lstat($file);
        if (false === $stat) {
            return $file;
        }
        $kind = $stat['mode'] & 0170000;
        if (0100000 !== $kind) {
            $what = 0120000 === $kind ? 'link' : (0040000 === $kind ? 'directory' : 'special file');
            throw $ctx->make_error('binary_path_refused', "The destination is a {$what}, which a download " .
                'never writes through.');
        }
        if (true !== ($opts['overwrite'] ?? null)) {
            throw self::exists($ctx);
        }
        return $file;
    }

    public static function directory(ProjectNameContext $ctx, mixed $dir): string
    {
        $real = is_string($dir) ? realpath($dir) : false;
        if (false === $real || !is_dir($real)) {
            throw $ctx->make_error('binary_path_refused', 'saveInto() takes an existing directory.');
        }
        return $real;
    }

    // A name joined to the directory, which the result must stay inside.
    public static function inside(ProjectNameContext $ctx, string $dir, string $name): string
    {
        if ('' === $name || '.' === $name || '..' === $name || 1 === preg_match('/[\\\\\/]/', $name)) {
            throw $ctx->make_error('binary_path_refused', 'The file name does not stay inside the directory.');
        }
        return rtrim($dir, '/') . '/' . $name;
    }

    // The longest prefix of text within max bytes, never inside a character.
    private static function cutUtf8(string $text, int $max): string
    {
        if (strlen($text) <= $max) {
            return $text;
        }
        $end = $max;
        while (0 < $end && 0x80 === (ord($text[$end]) & 0xC0)) {
            $end--;
        }
        return substr($text, 0, $end);
    }

    // Exclusive creation ('x') never follows a link at the part's name.
    // Where the platform has no file modes the chmod is a no-op and
    // exclusivity stays.
    public static function sink(ProjectNameContext $ctx, string $file, ?array $opts): array
    {
        $overwrite = true === ($opts['overwrite'] ?? null);
        $part = dirname($file) . '/.' . self::cutUtf8(basename($file), 232) . '.' . bin2hex(random_bytes(8)) . '.part';
        $old = umask(0077);
        try {
            $handle = fopen($part, 'xb');
        } finally {
            umask($old);
        }
        if (false === $handle) {
            throw $ctx->make_error('binary_path_refused', 'The destination directory cannot be written.');
        }
        @chmod($part, 0600);
        $open = true;
        $close = function () use (&$open, $handle): void {
            if ($open) {
                $open = false;
                fclose($handle);
            }
        };

        $place = function () use ($ctx, $part, $file, $overwrite): void {
            clearstatcache(true, $file);
            if ($overwrite) {
                $stat = @lstat($file);
                if (false !== $stat && 0100000 !== ($stat['mode'] & 0170000)) {
                    throw $ctx->make_error('binary_path_refused', 'The destination became a link or a directory.');
                }
                if (!rename($part, $file)) {
                    throw $ctx->make_error('binary_path_refused', 'The download could not be moved into place.');
                }
                return;
            }
            if (@link($part, $file)) {
                unlink($part);
                return;
            }
            if (false !== @lstat($file)) {
                throw self::exists($ctx);
            }
            // Where a hard link cannot be made: check, then rename.
            if (!rename($part, $file)) {
                throw $ctx->make_error('binary_path_refused', 'The download could not be moved into place.');
            }
        };

        return [
            'write' => function (string $chunk) use ($handle, $ctx): void {
                for ($at = 0; $at < strlen($chunk);) {
                    $wrote = fwrite($handle, substr($chunk, $at));
                    if (false === $wrote || 0 === $wrote) {
                        throw $ctx->make_error('binary_path_refused', 'The download could not be written.');
                    }
                    $at += $wrote;
                }
            },
            'commit' => function () use ($handle, $close, $place): void {
                fflush($handle);
                if (function_exists('fsync')) {
                    fsync($handle);
                }
                $close();
                $place();
            },
            'abort' => function () use ($close, $part): void {
                $close();
                if (file_exists($part)) {
                    @unlink($part);
                }
            },
        ];
    }

    public static function plugin(): array
    {
        return [
            'name' => 'fs',
            'source' => fn (ProjectNameContext $ctx, mixed $path, array $opts) =>
                new ProjectNameBinaryPathSource($ctx, $path, $opts),
            'target' => fn (ProjectNameContext $ctx, mixed $path, ?array $opts) => self::target($ctx, $path, $opts),
            'directory' => fn (ProjectNameContext $ctx, mixed $dir) => self::directory($ctx, $dir),
            'inside' => fn (ProjectNameContext $ctx, string $dir, string $name) => self::inside($ctx, $dir, $name),
            'sink' => fn (ProjectNameContext $ctx, string $file, ?array $opts) => self::sink($ctx, $file, $opts),
        ];
    }
}
