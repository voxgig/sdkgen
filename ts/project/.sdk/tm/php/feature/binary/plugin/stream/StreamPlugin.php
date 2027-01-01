<?php
declare(strict_types=1);

// ProjectName SDK binary feature: stream plugin

require_once __DIR__ . '/../../../../utility/Binary.php';

// Content read as it is sent, once: an iterable of byte chunks, or a stream
// resource. It is never buffered to be sent again.
class ProjectNameBinaryStreamSource extends ProjectNameBinarySourceBase
{
    private const CHUNK = 65536;
    private bool $spent = false;
    private bool $ended = false;

    public function __construct(ProjectNameContext $ctx, private mixed $stream, array $opts = [])
    {
        parent::__construct($opts);
        if (!is_iterable($stream) && !is_resource($stream)) {
            throw $ctx->make_error('binary_source_refused', 'binary()->stream() takes an iterable of ' .
                'chunks or a stream resource.');
        }
        $size = $opts['size'] ?? null;
        if (null !== $size && !(is_int($size) && 0 <= $size)) {
            throw $ctx->make_error('binary_source_refused', 'The size given to binary()->stream() is not ' .
                'a whole number of bytes.');
        }
        $this->declared = $size;
    }

    private ?int $declared = null;

    public function kind(): string
    {
        return 'stream';
    }

    // A request that ended before this source was read to its end closes
    // the caller's stream.
    public function release(): void
    {
        if ($this->ended) {
            return;
        }
        $this->ended = true;
        if (is_resource($this->stream)) {
            @fclose($this->stream);
        } elseif (is_object($this->stream) && method_exists($this->stream, 'close')) {
            $this->stream->close();
        }
    }

    public function size(): ?int
    {
        return $this->declared;
    }

    public function spent(): bool
    {
        return $this->spent;
    }

    public function open(ProjectNameContext $ctx): iterable
    {
        return $this->openAt($ctx, 0);
    }

    // From an offset, the bytes before it are read and dropped: a stream
    // cannot seek, and is read once either way.
    public function openAt(ProjectNameContext $ctx, int $offset): iterable
    {
        if ($this->spent) {
            throw $ctx->make_error('binary_source_spent', 'A stream source is read once, and this one ' .
                'has been: build a new one to send it again.');
        }
        $this->spent = true;
        return 0 === $offset ? $this->chunks($ctx) : $this->from($this->chunks($ctx), $offset);
    }

    private function from(\Generator $chunks, int $offset): \Generator
    {
        $count = 0;
        foreach ($chunks as $chunk) {
            $count += strlen($chunk);
            $skip = max(0, $offset - ($count - strlen($chunk)));
            if ($skip < strlen($chunk)) {
                yield 0 === $skip ? $chunk : substr($chunk, $skip);
            }
        }
    }

    private function chunks(ProjectNameContext $ctx): \Generator
    {
        $count = 0;
        $last = '';
        $size = $this->declared;
        $take = function (string $chunk) use ($ctx, $size, &$count, &$last): string {
            $count += strlen($chunk);
            if (null !== $size && $size < $count) {
                throw $ctx->make_error('binary_source_refused', "A stream source gave more than the {$size} " .
                    'bytes it declared.');
            }
            // A request is whole with the bytes declared, so the last go once the
            // source has ended.
            if ($count === $size) {
                $last .= $chunk;
                return '';
            }
            return $chunk;
        };
        try {
            if (is_resource($this->stream)) {
                while (!feof($this->stream)) {
                    $piece = fread($this->stream, self::CHUNK);
                    if (false === $piece || '' === $piece) {
                        break;
                    }
                    yield $take($piece);
                }
            } else {
                foreach ($this->stream as $chunk) {
                    yield $take(ProjectNameBinaryUtility::toBytes($chunk));
                }
            }
        } catch (ProjectNameError $err) {
            throw $err;
        } catch (\Throwable $err) {
            // The caller's own text can name a path: only its class is told.
            $parts = explode('\\', get_class($err));
            $failed = $ctx->make_error('binary_source_refused', 'The stream source failed while it was ' .
                'sent (' . end($parts) . ').');
            $failed->cause = $err;
            throw $failed;
        }
        if ('' !== $last) {
            yield $last;
        }
        $this->ended = true;
        if (null !== $size && $count !== $size) {
            throw $ctx->make_error('binary_source_refused', "A stream source gave {$count} of the {$size} " .
                'bytes it declared.');
        }
    }
}


// A download as it arrives, one chunk in memory. Its last read verifies the
// length and the digest; it does not resume.
class ProjectNameBinaryReadStream implements \IteratorAggregate
{
    private bool $taken = false;

    public function __construct(private iterable $chunks, private \ArrayObject $transfer)
    {
    }

    public function info(): ?array
    {
        return $this->transfer['info'] ?? null;
    }

    public function getIterator(): \Generator
    {
        if ($this->taken) {
            return;
        }
        $this->taken = true;
        $done = false;
        try {
            yield from $this->chunks;
            $done = true;
        } finally {
            // A reader that stopped early lets the response go.
            if (!$done) {
                $this->cancel();
            }
        }
        ($this->transfer['tick'])(true);
    }

    public function cancel(): void
    {
        $this->taken = true;
        $cancel = $this->transfer['cancel'] ?? null;
        if (is_callable($cancel)) {
            $cancel();
        }
    }
}


// Where pipe() writes: a stream resource, which stays the caller's to close,
// or a callable given each chunk.
class ProjectNameBinaryStreamPlugin
{
    public static function plugin(): array
    {
        return [
            'name' => 'stream',
            'source' => fn (ProjectNameContext $ctx, mixed $stream, array $opts) =>
                new ProjectNameBinaryStreamSource($ctx, $stream, $opts),
            'readable' => fn (iterable $chunks, \ArrayObject $transfer) =>
                new ProjectNameBinaryReadStream($chunks, $transfer),
            'sink' => function (ProjectNameContext $ctx, mixed $target): array {
                if (is_resource($target)) {
                    return [
                        'write' => function (string $chunk) use ($target): void {
                            for ($at = 0; $at < strlen($chunk);) {
                                $wrote = fwrite($target, substr($chunk, $at));
                                if (false === $wrote || 0 === $wrote) {
                                    throw new \RuntimeException('pipe(): the stream refused the write');
                                }
                                $at += $wrote;
                            }
                        },
                        'commit' => function () use ($target): void {
                            if (!fflush($target)) {
                                throw new \RuntimeException('pipe(): the stream refused the write');
                            }
                        },
                        'abort' => fn () => null,
                    ];
                }
                if (is_callable($target)) {
                    return ['write' => fn (string $chunk) => $target($chunk), 'commit' => fn () => null,
                        'abort' => fn () => null];
                }
                throw $ctx->make_error('binary_sink_required', 'pipe() takes a stream resource or a callable.');
            },
        ];
    }
}
