<?php
declare(strict_types=1);

namespace ProjectNameBinarySuite;

// ProjectName SDK: the far ends of a file that goes by a link, in a process of their own
//
// PHP serves nothing while it waits, so a case hands its far ends over as data: what the
// API answers, which hands the links out, and the storage that they lead to, another origin
// by its port. Each line of JSON on stdin is answered by one on stdout.

class LinkFar
{
    public const SIZE = 70000;
    public const HUGE = 64 << 20;
    public const ETAG = '"v1"';
    // Of a body, what is shown beside its length and digest.
    private const SHOWN = 100000;

    protected array $listens = [];
    protected array $ports = [];
    // Connections that wait for their client to let them go, and how many it has.
    protected array $held = [];
    protected int $left = 0;
    protected ?float $due = null;

    protected array $plan = [];
    protected array $came = ['asked' => [], 'took' => []];
    protected array $sessions = [];
    protected int $links = 0;
    protected int $appends = 0;

    protected mixed $sock = null;
    protected ?\stdClass $req = null;
    protected ?\Closure $usual = null;

    // The same bytes each time, a piece at a time.
    public static function pieces(int $size): \Generator
    {
        static $block = null;
        $block ??= implode('', array_map(fn (int $i): string => chr(($i * 7 + ($i >> 8)) & 255), range(0, 65535)));
        for (; 0 < $size; $size -= strlen($block)) {
            yield substr($block, 0, $size);
        }
    }

    public static function file(int $size = self::SIZE): string
    {
        return implode('', iterator_to_array(self::pieces($size), false));
    }

    public function serve(): void
    {
        foreach (['api', 'far'] as $name) {
            $this->listens[$name] = stream_socket_server('tcp://127.0.0.1:0');
            $this->ports[$name] = (int)substr(strrchr(stream_socket_get_name($this->listens[$name], false), ':'), 1);
        }
        $this->tell($this->ports);
        for (;;) {
            // A question comes last, since its answer counts the requests made before it.
            $ready = [...array_values($this->listens), ...$this->held, STDIN];
            $none = null;
            $wait = null === $this->due ? 120000000 : max(0, (int)(1e6 * ($this->due - microtime(true))));
            $any = stream_select($ready, $none, $none, intdiv($wait, 1000000), $wait % 1000000);
            if (null !== $this->due && $this->due <= microtime(true)) {
                $this->signal();
            } elseif (!$any) {
                return;
            }
            foreach ($any ? $ready : [] as $one) {
                if (STDIN !== $one) {
                    in_array($one, $this->held, true) ? $this->gone($one) : $this->take($one);
                } elseif (!$this->told((string)fgets(STDIN))) {
                    return;
                }
            }
        }
    }

    protected function tell(array $line): void
    {
        fwrite(STDOUT, json_encode($line, JSON_INVALID_UTF8_SUBSTITUTE) . "\n");
        fflush(STDOUT);
    }

    protected function told(string $line): bool
    {
        $plan = json_decode($line, true);
        if (is_array($plan)) {
            [] === $plan ? $this->tell($this->seen()) : $this->planned($plan);
        }
        return is_array($plan);
    }

    // What has come since the plan, which an empty one asks for.
    protected function seen(): array
    {
        return $this->came + ['left' => $this->left, 'sessions' => array_map(fn (\stdClass $one): array =>
            ['at' => $one->at, 'gone' => $one->gone, 'took' => $one->took,
                'sha' => hash_final(hash_copy($one->hash))], $this->sessions)];
    }

    // A plan replaces the last one, and forgets what has come so far.
    protected function planned(array $plan): void
    {
        array_map(fclose(...), $this->held);
        $this->held = [];
        $this->left = $this->appends = 0;
        $this->links = $plan['before'];
        $this->due = null;
        $this->came = ['asked' => [], 'took' => []];
        $this->sessions = true === ($plan['afresh'] ?? null) ? [] : $this->sessions;
        $this->plan = $plan;
        $this->tell([]);
    }

    protected function signal(): void
    {
        touch($this->plan['signal']);
        $this->due = null;
    }

    protected function gone(mixed $sock): void
    {
        $this->held = array_filter($this->held, fn (mixed $one): bool => $sock !== $one);
        $this->left++;
        fclose($sock);
    }

    protected function take(mixed $listen): void
    {
        $this->sock = @stream_socket_accept($listen, 5);
        $line = false === $this->sock ? false : fgets($this->sock);
        if (false === $line) {
            return;
        }
        stream_set_timeout($this->sock, 10);
        [$method, $url] = explode(' ', $line);
        $names = $headers = [];
        while (!in_array($line = fgets($this->sock), ["\r\n", "\n", false], true)) {
            [$name, $value] = explode(':', $line, 2);
            $names[] = strtolower($name);
            $headers[strtolower($name)] = trim($value);
        }
        $far = $listen === $this->listens['far'] || str_starts_with($url, '/files/');
        $this->req = (object)['method' => $method, 'url' => $url, 'names' => $names, 'headers' => $headers,
            'size' => null, 'whole' => false];
        $own = $this->plan[$far ? 'holds' : 'hands'] ?? [];
        $this->usual = $far ? (isset($this->plan['session']) ? $this->session(...) : $this->store(...)) :
            $this->hand(...);
        $nth = array_push($this->came[$far ? 'took' : 'asked'], $this->req);
        $this->act($own[$nth] ?? $own[0] ?? null);
        if (!in_array($this->sock, $this->held, true)) {
            fclose($this->sock);
        }
    }

    // What a case says of a request, which no rule leaves to the usual answer.
    protected function act(?array $rule): void
    {
        [$what, $one, $two, $three] = ($rule ?? ['usual']) + [null, null, null, null];
        switch ($what) {
            case 'usual':
                ($this->usual)();
                return;
            case 'say':
                $this->reply($one, $two ?? [], $three ?? '');
                return;
            case 'file':
                $this->store();
                return;
            case 'huge':
                $this->begin(200, ['content-length' => self::HUGE]);
                foreach (self::pieces(self::HUGE) as $piece) {
                    $this->send($piece);
                }
                return;
            // Begins a file, and ends the connection there; `stall` holds it, and `wait`
            // holds one that got no answer.
            case 'cut':
            case 'stall':
                $this->begin(200, ['content-length' => self::SIZE, 'etag' => self::ETAG]);
                $this->send(substr(self::file(), 0, 1000));
                // no break
            case 'wait':
                if ('cut' !== $what) {
                    $this->held[] = $this->sock;
                }
                return;
            case 'lose':
                return;
            // Each of these comes before another: the body is read, whole or its first piece,
            // the caller's signal is set, at once or soon, or time goes by.
            case 'read':
                $this->read();
                break;
            case 'bite':
                $this->body()->current();
                break;
            case 'signal':
                $this->signal();
                break;
            case 'soon':
                $this->due = microtime(true) + 0.1;
                break;
            case 'sleep':
                usleep(1000 * $two);
                break;
        }
        $this->act($one);
    }

    protected function begin(int $status, array $headers): void
    {
        $head = "HTTP/1.1 {$status} X\r\n";
        foreach ($headers as $name => $value) {
            $head .= "{$name}: {$value}\r\n";
        }
        $this->send($head . "connection: close\r\n\r\n");
    }

    // A client that has gone is no fault.
    protected function send(string $bytes): void
    {
        @fwrite($this->sock, $bytes);
    }

    protected function reply(int $status, array $headers = [], string $body = ''): void
    {
        $this->read();
        $this->begin($status, $headers + ['content-length' => strlen($body)]);
        $this->send($body);
    }

    // The request's body in pieces, as far as it comes.
    protected function body(): \Generator
    {
        $headers = $this->req->headers;
        if ('100-continue' === strtolower($headers['expect'] ?? '')) {
            $this->send("HTTP/1.1 100 Continue\r\n\r\n");
        }
        if ('chunked' !== strtolower($headers['transfer-encoding'] ?? '')) {
            yield from $this->ofBody((int)($headers['content-length'] ?? 0));
            return;
        }
        do {
            $size = trim((string)fgets($this->sock));
            yield from $this->ofBody((int)hexdec($size));
            fgets($this->sock);
        } while (!in_array($size, ['0', ''], true));
        $this->req->whole = '0' === $size;
    }

    protected function ofBody(int $left): \Generator
    {
        while (0 < $left && '' !== ($piece = (string)@fread($this->sock, min(65536, $left)))) {
            $left -= strlen($piece);
            yield $piece;
        }
        $this->req->whole = 0 === $left;
    }

    protected function read(): void
    {
        if (null !== $this->req->size) {
            return;
        }
        $this->req->size = 0;
        $shown = '';
        $hash = hash_init('sha256');
        foreach ($this->body() as $piece) {
            hash_update($hash, $piece);
            $this->req->size += strlen($piece);
            $shown .= strlen($shown) < self::SHOWN ? $piece : '';
        }
        $this->req->sha = hash_final($hash);
        $this->req->body = base64_encode(substr($shown, 0, self::SHOWN));
    }

    // The API's usual answer: that of the operation that ends a write, or of the one that
    // hands a link out, signed by how many it has.
    protected function hand(): void
    {
        $end = $this->plan['end'] ?? null;
        $to = $this->req->method . ' ' . explode('?', $this->req->url)[0];
        if (null !== $end && $to === $end['to']) {
            $this->reply(200, $end['headers'], $end['body']);
            return;
        }
        $this->links++;
        $signed = fn (string $text): string => str_replace('{n}', (string)$this->links, $text);
        $link = $this->plan['link'] ?? ['headers' => [], 'body' => '{}'];
        $this->reply(200, array_map($signed, $link['headers']), $signed($link['body']));
    }

    // The storage's usual answer: the file, or a part of it, to a GET.
    protected function store(): void
    {
        $out = ['etag' => self::ETAG];
        if ('GET' !== $this->req->method) {
            $this->reply(200, $out);
            return;
        }
        $file = self::file();
        $out += ['content-type' => $this->plan['media'] ?? 'application/octet-stream',
            'content-disposition' => 'attachment; filename="take.bin"'];
        if (1 !== preg_match('/^bytes=(\d+)-(\d+)$/', $this->req->headers['range'] ?? '', $part)) {
            $this->reply(200, $out, $file);
            return;
        }
        $this->reply(206, $out + ['content-range' => "bytes {$part[1]}-{$part[2]}/" . self::SIZE],
            substr($file, (int)$part[1], $part[2] - $part[1] + 1));
    }

    // The storage as the far end of an upload session at each URL. Of the nth append it
    // keeps the bytes that `keeps` says, and `breaks` can answer it instead.
    protected function session(): void
    {
        $headers = $this->req->headers;
        $one = $this->sessions[$this->req->url] ??= (object)['at' => 0, 'done' => false, 'gone' => false,
            'took' => [], 'hash' => hash_init('sha256')];
        if ($one->gone || 'DELETE' === $this->req->method) {
            $this->reply($one->gone ? 404 : 204);
            $one->gone = true;
            return;
        }
        $ranged = 1 === preg_match('~^bytes (\d+)-\d+/(\d+)$~', $headers['content-range'] ?? '', $part);
        if (!$ranged && 'PATCH' !== $this->req->method) {
            $this->holds($one, 200);
            return;
        }
        $first = (int)($ranged ? $part[1] : $headers['upload-offset']);
        $nth = ++$this->appends;
        if ($first !== $one->at) {
            $this->reply(409);
            return;
        }
        $left = $this->plan['keeps'][$nth] ?? PHP_INT_MAX;
        $this->req->size = 0;
        foreach ($this->body() as $piece) {
            $kept = substr($piece, 0, $left);
            $left -= strlen($kept);
            hash_update($one->hash, $kept);
            $one->at += strlen($kept);
            $this->req->size += strlen($piece);
        }
        $one->took[] = $one->at - $first;
        $one->done = $ranged ? $one->at === (int)$part[2] :
            '?1' === ($headers['upload-complete'] ?? null) && (int)$headers['content-length'] === $one->at - $first;
        $this->usual = fn () => $this->holds($one, 202);
        $this->act($this->plan['breaks'][$nth] ?? null);
    }

    protected function holds(\stdClass $one, int $status): void
    {
        $dialect = $this->plan['session'];
        $json = ['content-type' => 'application/json'];
        if ($one->done && in_array($dialect, ['google', 'graph'], true)) {
            $this->reply(201, $json, '{"id":"far-1","name":"take.bin"}');
        } elseif ('graph' === $dialect) {
            $this->reply($status, $json, json_encode(['nextExpectedRanges' => [$one->at . '-']]));
        } elseif ('google' === $dialect) {
            $this->reply(308, 0 === $one->at ? [] : ['range' => 'bytes=0-' . ($one->at - 1)]);
        } else {
            $this->reply(204, ['upload-offset' => $one->at, 'tus-resumable' => '1.0.0'] +
                ('ietf' === $dialect ? ['upload-complete' => $one->done ? '?1' : '?0'] : []) +
                (isset($this->plan['length']) ? ['upload-length' => $this->plan['length']] : []));
        }
    }
}

if (__FILE__ === realpath($_SERVER['SCRIPT_FILENAME'] ?? '')) {
    (new LinkFar())->serve();
}
