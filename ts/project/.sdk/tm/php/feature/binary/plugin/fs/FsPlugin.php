<?php
declare(strict_types=1);

// ProjectName SDK binary feature: fs plugin
//
// The one part of the SDK that opens a file: a path named in the caller's
// own code is read as a source, and a download is written beside its
// destination, owner-only and created afresh, then moved into place whole.

require_once __DIR__ . '/../../../../utility/Binary.php';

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

    public function open(ProjectNameContext $ctx): iterable
    {
        return $this->openAt($ctx, 0);
    }

    // The open file is what is checked: a regular file, the one named, of
    // the size it had. It is read from the offset on.
    public function openAt(ProjectNameContext $ctx, int $offset): iterable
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
            if (0 < $offset && 0 !== fseek($file, $offset)) {
                throw $changed();
            }
            for ($left = $this->bytes - $offset; 0 < $left;) {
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

    // The platform's file calls a sink makes, replaced only by this SDK's own
    // tests.
    private static \Closure|string $fwrite = 'fwrite';
    private static \Closure|string $ftruncate = 'ftruncate';
    private static \Closure|string $fflush = 'fflush';
    private static \Closure|string $fsync = 'fsync';
    private static \Closure|string $fclose = 'fclose';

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

    // On Windows a drive's letter or either separator starts a whole path.
    private static function absolute(string $path): string
    {
        $whole = '\\' === DIRECTORY_SEPARATOR ? '/^([a-z]:|[\/\\\\])/i' : '/^\//';
        return 1 === preg_match($whole, $path) ? $path : getcwd() . '/' . $path;
    }

    // The caller's destination, checked before any request: a link, a
    // directory or a special file there is refused, and an existing file is
    // kept unless overwrite.
    public static function target(ProjectNameContext $ctx, mixed $path, ?array $opts): string
    {
        if (!is_string($path) || '' === $path) {
            throw $ctx->make_error('binary_path_refused', 'save() takes the path of the file to write.');
        }
        $file = self::absolute($path);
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

    private const CHUNK = 65536;
    // What follows a destination's prefix in its partial's name.
    private const PART_TAIL = '/^[0-9a-f]{16}\.part$/D';

    // The start of every partial file of a destination.
    public static function partPrefix(string $file): string
    {
        return '.' . ProjectNameBinaryUtility::cutUtf8(basename($file), 232) . '.';
    }

    private static function idOf(array $stat): array
    {
        return [$stat['dev'], $stat['ino']];
    }

    // The partial a resume token names, opened before any request and
    // checked on the open handle: this destination's own, never through a
    // link, a regular file with one name, of the process's user, holding
    // exactly the bytes the token binds. Everything after uses the handle.
    // php's fopen has no no-follow flag: a link is refused by the look
    // before the open, and the name is held to the opened file after it.
    public static function resumePart(ProjectNameContext $ctx, string $file, array $token): array
    {
        $refused = fn (string $why) => $ctx->make_error('binary_resume_invalid', 'The resume token does ' .
            'not fit this download: ' . $why . '.');
        $name = $token['part'] ?? null;
        $prefix = self::partPrefix($file);
        if (!is_string($name) || !str_starts_with($name, $prefix) ||
            1 !== preg_match(self::PART_TAIL, substr($name, strlen($prefix)))) {
            throw $refused('it names no partial file of this destination');
        }
        $part = dirname($file) . '/' . $name;
        clearstatcache(true, $part);
        $before = @lstat($part);
        if (false !== $before && 0120000 === ($before['mode'] & 0170000)) {
            throw $refused('its partial file cannot be opened (ELOOP)');
        }
        if (false !== $before && 0100000 !== ($before['mode'] & 0170000)) {
            throw $refused('its partial file is not a file of this download alone');
        }
        error_clear_last();
        $handle = false === $before ? false : @fopen($part, 'r+b');
        if (false === $handle) {
            throw $refused('its partial file cannot be opened (' . self::errno() . ')');
        }
        $open = true;
        $close = function () use (&$open, $handle): bool {
            if (!$open) {
                return true;
            }
            $open = false;
            return (self::$fclose)($handle);
        };
        try {
            $stat = fstat($handle);
            $uid = function_exists('posix_getuid') ? posix_getuid() : null;
            if (0100000 !== ($stat['mode'] & 0170000) || 1 !== (int)$stat['nlink'] ||
                (null !== $uid && $uid !== (int)$stat['uid'])) {
                throw $refused('its partial file is not a file of this download alone');
            }
            clearstatcache(true, $part);
            $named = @lstat($part);
            if (false === $named || 0100000 !== ($named['mode'] & 0170000) ||
                !self::sameFile(self::idOf($named), self::idOf($stat))) {
                throw $refused('its partial file is not a file of this download alone');
            }
            $offset = $token['offset'] ?? null;
            if ($stat['size'] !== $offset) {
                throw $refused('its partial file holds ' . $stat['size'] . ' bytes, not ' . $offset);
            }
            $hash = hash_init('sha256');
            fseek($handle, 0);
            for ($at = 0; $at < $stat['size'];) {
                $piece = fread($handle, min(self::CHUNK, $stat['size'] - $at));
                if (false === $piece || '' === $piece) {
                    break;
                }
                hash_update($hash, $piece);
                $at += strlen($piece);
            }
            if (base64_encode(hash_final(hash_copy($hash), true)) !== ($token['sha256'] ?? null)) {
                throw $refused('its partial file does not hold the bytes it was kept with');
            }
            return ['part' => $part, 'handle' => $handle, 'id' => self::idOf($stat), 'size' => $stat['size'],
                'hash' => $hash, 'close' => $close];
        } catch (\Throwable $err) {
            $close();
            throw $err;
        }
    }

    private static function errno(): string
    {
        $last = error_get_last();
        $text = null === $last ? '' : (string)$last['message'];
        $at = strrpos($text, ': ');
        return self::ERRNO[trim(false === $at ? $text : substr($text, $at + 2))] ?? 'Error';
    }

    // A temporary file beside the destination, owner-only and created
    // afresh ('x' never follows a link at the part's name), or a kept
    // partial already opened; moved into place whole, removed, or kept for
    // a later resume. A running SHA-256 of what it holds binds a token.
    // Where the platform has no file modes the chmod is a no-op and
    // exclusivity stays.
    public static function sink(ProjectNameContext $ctx, string $file, ?array $opts, ?array $kept = null): array
    {
        $overwrite = true === ($opts['overwrite'] ?? null);
        if (null === $kept) {
            $part = dirname($file) . '/' . self::partPrefix($file) . bin2hex(random_bytes(8)) . '.part';
            $old = umask(0077);
            error_clear_last();
            try {
                $handle = @fopen($part, 'x+b');
            } finally {
                umask($old);
            }
            if (false === $handle) {
                throw self::failed($ctx, 'binary_path_refused', 'The partial file cannot be created');
            }
            @chmod($part, 0600);
            $open = true;
            $close = function () use (&$open, $handle): bool {
                if (!$open) {
                    return true;
                }
                $open = false;
                return (self::$fclose)($handle);
            };
            $id = self::idOf(fstat($handle));
            $hash = hash_init('sha256');
            $position = 0;
        } else {
            ['part' => $part, 'handle' => $handle, 'close' => $close, 'id' => $id, 'hash' => $hash] = $kept;
            $position = $kept['size'];
        }

        // Only the file this sink wrote is ever moved into place or removed.
        $ours = function (string $path) use ($id): bool {
            clearstatcache(true, $path);
            $now = @lstat($path);
            return false !== $now && 0100000 === ($now['mode'] & 0170000) && self::sameFile(self::idOf($now), $id);
        };
        $replaced = fn () => $ctx->make_error(null === $kept ? 'binary_path_refused' : 'binary_resume_invalid',
            'The partial file was replaced while it was written.');

        $move = function () use ($ctx, $part, $file, $overwrite): void {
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

        $place = function () use ($ours, $replaced, $move, $part, $file): void {
            if (!$ours($part)) {
                throw $replaced();
            }
            $move();
            if (!$ours($file)) {
                @unlink($file);
                throw $replaced();
            }
        };

        $writing = fn () => self::failed($ctx, 'binary_path_refused', 'The download cannot be written');

        return [
            'part' => basename($part),
            'size' => function () use (&$position): int { return $position; },
            'write' => function (string $chunk) use ($handle, &$position, &$hash, $writing): void {
                if (0 !== fseek($handle, $position)) {
                    throw $writing();
                }
                $start = $position;
                for ($at = 0; $at < strlen($chunk);) {
                    error_clear_last();
                    $wrote = @(self::$fwrite)($handle, substr($chunk, $at));
                    if (false === $wrote || 0 === $wrote) {
                        $err = $writing();
                        // A chunk is kept whole or not at all; a partial that cannot be cut
                        // back keeps the position of what it holds.
                        if ($start < $position && @(self::$ftruncate)($handle, $start)) {
                            $position = $start;
                        }
                        throw $err;
                    }
                    $at += $wrote;
                    $position += $wrote;
                }
                hash_update($hash, $chunk);
            },
            'truncate' => function () use ($ctx, $handle, &$position, &$hash): void {
                error_clear_last();
                if (!@(self::$ftruncate)($handle, 0)) {
                    throw self::failed($ctx, 'binary_path_refused', 'The partial file cannot be truncated');
                }
                $position = 0;
                $hash = hash_init('sha256');
            },
            'sha256' => function () use (&$hash): string {
                return base64_encode(hash_final(hash_copy($hash), true));
            },
            // The partial's bytes so far, for a digest carried over from a token.
            'read' => function () use ($handle, &$position): \Generator {
                $end = $position;
                for ($at = 0; $at < $end;) {
                    fseek($handle, $at);
                    $piece = fread($handle, min(self::CHUNK, $end - $at));
                    if (false === $piece || '' === $piece) {
                        return;
                    }
                    $at += strlen($piece);
                    yield $piece;
                }
            },
            'keep' => function () use ($handle, $close): void {
                @fflush($handle);
                if (function_exists('fsync')) {
                    @fsync($handle);
                }
                $close();
            },
            'commit' => function () use ($handle, $close, $place, $writing): void {
                error_clear_last();
                if (!@(self::$fflush)($handle) || (function_exists('fsync') && !@(self::$fsync)($handle)) ||
                    !$close()) {
                    throw $writing();
                }
                $place();
            },
            'abort' => function () use ($close, $part, $ours): void {
                $close();
                if ($ours($part)) {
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
            'resumePart' => fn (ProjectNameContext $ctx, string $file, array $token) =>
                self::resumePart($ctx, $file, $token),
            'sink' => fn (ProjectNameContext $ctx, string $file, ?array $opts, ?array $kept = null) =>
                self::sink($ctx, $file, $opts, $kept),
        ];
    }
}
