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
    private array $id;
    /** @var resource[] */
    private array $held = [];

    public function __construct(ProjectNameContext $ctx, mixed $path, array $opts = [])
    {
        parent::__construct(['name' => $opts['name'] ?? (is_string($path) ? basename($path) : null),
            'type' => $opts['type'] ?? null]);
        if (!is_string($path) || '' === $path) {
            throw $ctx->make_error('binary_source_refused', 'binary()->path() takes the path of a file.');
        }
        clearstatcache(true, $path);
        $stat = @stat($path);
        if (false === $stat) {
            throw $ctx->make_error('binary_source_refused', 'The file given to binary()->path() cannot be read.');
        }
        if (0100000 !== ($stat['mode'] & 0170000)) {
            throw $ctx->make_error('binary_source_refused', 'The path given to binary()->path() is not a file.');
        }
        $this->path = $path;
        $this->bytes = (int)$stat['size'];
        $this->id = [$stat['dev'], $stat['ino']];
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

    // The open file is what is checked: a regular file, the one named, of
    // the size it had.
    public function open(ProjectNameContext $ctx): iterable
    {
        $changed = fn () => $ctx->make_error('binary_source_refused', 'The file given to binary()->path() ' .
            'changed size since it was named.');
        $moved = fn () => $ctx->make_error('binary_source_refused', 'The path given to binary()->path() is no ' .
            'longer the file it named.');
        // php opens a file only blocking: a FIFO is refused by the look just
        // before the open, and the window between them is the platform's.
        clearstatcache(true, $this->path);
        $before = @stat($this->path);
        if (false !== $before && (0100000 !== ($before['mode'] & 0170000) ||
            !ProjectNameBinaryFsPlugin::sameFile([$before['dev'], $before['ino']], $this->id))) {
            throw $moved();
        }
        error_clear_last();
        $file = false === $before ? false : @fopen($this->path, 'rb');
        if (false === $file) {
            throw ProjectNameBinaryFsPlugin::failed($ctx, 'binary_source_refused',
                'The file given to binary()->path() cannot be opened');
        }
        $this->held[] = $file;
        try {
            $stat = fstat($file);
            if (0100000 !== ($stat['mode'] & 0170000) ||
                !ProjectNameBinaryFsPlugin::sameFile([$stat['dev'], $stat['ino']], $this->id)) {
                throw $moved();
            }
            if ($stat['size'] !== $this->bytes) {
                throw $changed();
            }
            for ($left = $this->bytes; 0 < $left;) {
                error_clear_last();
                $piece = @fread($file, min(self::CHUNK, $left));
                if (false === $piece) {
                    throw ProjectNameBinaryFsPlugin::failed($ctx, 'binary_source_refused',
                        'The file given to binary()->path() cannot be read');
                }
                if ('' === $piece) {
                    throw $changed();
                }
                $left -= strlen($piece);
                yield $piece;
            }
        } finally {
            $this->held = array_values(array_filter($this->held, fn ($h) => $h !== $file));
            if (is_resource($file)) {
                fclose($file);
            }
        }
    }

    // A reader left before its end holds its file open: closed here.
    public function release(): void
    {
        foreach ($this->held as $file) {
            if (is_resource($file)) {
                fclose($file);
            }
        }
        $this->held = [];
    }
}


class ProjectNameBinaryFsPlugin
{
    // The errno names a platform message reports by its text.
    private const ERRNO = [
        'No such file or directory' => 'ENOENT', 'Permission denied' => 'EACCES',
        'Not a directory' => 'ENOTDIR', 'Is a directory' => 'EISDIR', 'File exists' => 'EEXIST',
        'File name too long' => 'ENAMETOOLONG', 'No space left on device' => 'ENOSPC',
        'Read-only file system' => 'EROFS', 'Too many levels of symbolic links' => 'ELOOP',
        'Operation not permitted' => 'EPERM', 'Invalid cross-device link' => 'EXDEV',
        'Disk quota exceeded' => 'EDQUOT', 'Input/output error' => 'EIO',
    ];

    private static function exists(ProjectNameContext $ctx): ProjectNameError
    {
        return $ctx->make_error('binary_exists', 'The destination exists; pass overwrite: true to replace it.');
    }

    // Where the platform reports no inode, any file is the same one.
    public static function sameFile(array $a, array $b): bool
    {
        return 0 === (int)$a[1] || 0 === (int)$b[1] || ($a[0] === $b[0] && $a[1] === $b[1]);
    }

    // A file system failure as the SDK's own error, named by its errno alone:
    // a platform message holds the path. The cause is kept, unserialised.
    public static function failed(ProjectNameContext $ctx, string $code, string $what): ProjectNameError
    {
        $last = error_get_last();
        $text = null === $last ? '' : (string)$last['message'];
        $at = strrpos($text, ': ');
        $reason = trim(false === $at ? $text : substr($text, $at + 2));
        $err = $ctx->make_error($code, $what . ' (' . (self::ERRNO[$reason] ?? 'Error') . ').');
        $err->cause = $last;
        return $err;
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
        error_clear_last();
        $parent = @stat(dirname($file));
        if (false === $parent) {
            throw self::failed($ctx, 'binary_path_refused', "The destination's directory cannot be used");
        }
        if (0040000 !== ($parent['mode'] & 0170000)) {
            throw $ctx->make_error('binary_path_refused', "The destination's directory is not a directory.");
        }
        $stat = @lstat($file);
        if (false === $stat) {
            // php's lstat reports no errno: a name too long is the one failure
            // left once the directory is usable.
            if (255 < strlen(basename($file))) {
                throw $ctx->make_error('binary_path_refused', 'The destination cannot be inspected (ENAMETOOLONG).');
            }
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

    // Exclusive creation ('x') never follows a link at the part's name.
    // Where the platform has no file modes the chmod is a no-op and
    // exclusivity stays.
    public static function sink(ProjectNameContext $ctx, string $file, ?array $opts): array
    {
        $overwrite = true === ($opts['overwrite'] ?? null);
        $part = dirname($file) . '/.' . ProjectNameBinaryUtility::cutUtf8(basename($file), 232) . '.' .
            bin2hex(random_bytes(8)) . '.part';
        $old = umask(0077);
        error_clear_last();
        try {
            $handle = @fopen($part, 'xb');
        } finally {
            umask($old);
        }
        if (false === $handle) {
            throw self::failed($ctx, 'binary_path_refused', 'The partial file cannot be created');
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
                error_clear_last();
                if (!@rename($part, $file)) {
                    throw self::failed($ctx, 'binary_path_refused', 'The download cannot be moved into place');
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
            error_clear_last();
            if (!@rename($part, $file)) {
                throw self::failed($ctx, 'binary_path_refused', 'The download cannot be moved into place');
            }
        };

        return [
            'write' => function (string $chunk) use ($handle, $ctx): void {
                for ($at = 0; $at < strlen($chunk);) {
                    error_clear_last();
                    $wrote = @fwrite($handle, substr($chunk, $at));
                    if (false === $wrote || 0 === $wrote) {
                        throw self::failed($ctx, 'binary_path_refused', 'The download cannot be written');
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
