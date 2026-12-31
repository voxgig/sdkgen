<?php
// php upload.php <BinaryTest.php>: uploads read from small chunks through cURL's multi interface, as the SDK's
// Fetcher does, against the binary suite's own server; prints when each read came and how long each wait took.
$test = str_replace("\r\n", "\n", file_get_contents($argv[1]));
1 === preg_match("/private const SERVER = <<<'SERVER'\n(.*?)\n        SERVER;/s", $test, $m) or exit("no server\n");
$server = preg_replace('/^        /m', '', $m[1]);
$server = str_replace('$body .= $got;', '$body .= $got; $seen[] = sprintf("%.3f:%d", microtime(true), strlen($body));', $server);
$server = str_replace("'body' => base64_encode(\$body)", "'len' => strlen(\$body), 'seen' => \$seen ?? []", $server);
echo 'php ', PHP_VERSION, ' ', PHP_OS_FAMILY, ', curl ', json_encode(array_intersect_key(curl_version(),
    ['version' => 1, 'ssl_version' => 1, 'host' => 1])), "\n";

function upload(string $server, string $label, array $chunks, array $o = []): void
{
    $proc = proc_open([PHP_BINARY, '-r', $server], [0 => ['pipe', 'r'], 1 => ['pipe', 'w']], $pipes);
    $port = trim((string)fgets($pipes[1]));
    $source = (function () use ($chunks) { foreach ($chunks as $c) { yield str_repeat('x', $c); } })();
    $rest = '';
    $reads = [];
    $began = microtime(true);
    $since = fn () => round(microtime(true) - $began, 3);
    $ch = curl_init("http://127.0.0.1:{$port}/x");
    curl_setopt($ch, CURLOPT_CUSTOMREQUEST, 'PUT');
    curl_setopt($ch, CURLOPT_UPLOAD, true);
    curl_setopt($ch, CURLOPT_READFUNCTION, function ($_c, $_f, int $length) use (&$source, &$rest, &$reads, $since, $o) {
        $out = $rest;
        while ('' === $out || (($o['fill'] ?? false) && strlen($out) < $length)) {
            if (!$source->valid()) {
                break;
            }
            $out .= $source->current();
            $source->next();
        }
        $rest = substr($out, $length);
        $out = substr($out, 0, $length);
        $reads[] = $since() . ':' . strlen($out) . '/' . $length;
        return $out;
    });
    $headers = ['Expect:', 'content-type: image/png'];
    if ($o['sized'] ?? false) {
        curl_setopt($ch, CURLOPT_INFILESIZE, array_sum($chunks));
    } else {
        $headers[] = 'Transfer-Encoding: chunked';
    }
    curl_setopt($ch, CURLOPT_HTTPHEADER, $headers);
    $status = 0;
    curl_setopt($ch, CURLOPT_HEADERFUNCTION, function ($_c, $line) use (&$status) {
        if (1 === preg_match('/^HTTP\/\S+ (\d+)/', $line, $m)) { $status = (int)$m[1]; }
        return strlen($line);
    });
    curl_setopt($ch, CURLOPT_WRITEFUNCTION, fn ($_c, $piece) => strlen($piece));
    if ($o['verbose'] ?? false) {
        curl_setopt($ch, CURLOPT_VERBOSE, true);
    }
    $multi = curl_multi_init();
    curl_multi_add_handle($multi, $ch);
    $waits = [];
    $pumps = 0;
    $limit = $o['limit'] ?? 12.0;
    do {
        do {
            $st = curl_multi_exec($multi, $running);
        } while (CURLM_CALL_MULTI_PERFORM === $st);
        $pumps++;
        if (0 === $running) {
            break;
        }
        $at = microtime(true);
        $n = curl_multi_select($multi, 1.0);
        $took = microtime(true) - $at;
        $waits[] = $n . ':' . round($took, 3);
        if (-1 === $n) {
            usleep(20000);
        }
    } while (microtime(true) - $began < $limit);
    $info = curl_multi_info_read($multi);
    echo "{$label}: ", 0 === $running ? 'done' : 'STALLED', ' after ', $since(), 's, status ', $status, ', result ',
        is_array($info) ? curl_strerror($info['result']) : '-', ', ', count($reads), ' reads, ', $pumps, " pumps\n";
    echo '  reads ', implode(' ', array_slice($reads, 0, 6)), ' ... ', implode(' ', array_slice($reads, -4)), "\n";
    echo '  waits ', implode(' ', array_slice($waits, 0, 10)), ' ... ', implode(' ', array_slice($waits, -4)), "\n";
    curl_multi_remove_handle($multi, $ch);
    curl_close($ch);
    curl_multi_close($multi);
    stream_set_blocking($pipes[1], false);
    $ready = [$pipes[1]];
    $none = null;
    if (0 === $running || stream_select($ready, $none, $none, 3)) {
        stream_set_blocking($pipes[1], true);
        $line = json_decode((string)fgets($pipes[1]), true);
        echo '  the server read ', $line['len'] ?? '?', ' bytes in ', count($line['seen'] ?? []), " chunks\n";
    } else {
        echo "  the server read no whole request\n";
    }
    foreach ($pipes as $p) { fclose($p); }
    proc_terminate($proc);
    proc_close($proc);
}

upload($server, '2 chunks', [3, 5000]);
upload($server, '64 of 512', array_fill(0, 64, 512));
upload($server, '64 of 512, buffers filled', array_fill(0, 64, 512), ['fill' => true]);
upload($server, '64 of 512, content length', array_fill(0, 64, 512), ['sized' => true]);
upload($server, '8 of 4096', array_fill(0, 8, 4096));
upload($server, '20 of 16384', array_fill(0, 20, 16384));
upload($server, '3 of 512, verbose', array_fill(0, 3, 512), ['verbose' => true, 'limit' => 6.0]);
upload($server, '10 of 512, verbose', array_fill(0, 10, 512), ['verbose' => true, 'limit' => 6.0]);
