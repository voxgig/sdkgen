<?php
// What a child can write to its STDOUT pipe before anyone reads it: the child notes each size it got through.
$child = 'for ($n = 1024; $n <= 262144; $n += 1024) { fwrite(STDOUT, str_repeat("x", 1023) . "\n"); fflush(STDOUT); file_put_contents($argv[1], (string)$n); }';
$note = tempnam(sys_get_temp_dir(), 'pip');
$proc = proc_open([PHP_BINARY, '-r', $child, '--', $note], [0 => ['pipe', 'r'], 1 => ['pipe', 'w']], $pipes);
sleep(3);
echo PHP_VERSION, ' ', PHP_OS_FAMILY, ': a child writes ', (int)file_get_contents($note), " bytes in pieces of 1 KB before its reader reads\n";
foreach ([4000, 7000, 8000, 12000, 20000, 44000, 60000, 70000] as $size) {
    $one = 'fwrite(STDOUT, str_repeat("x", (int)$argv[2]) . "\n"); fflush(STDOUT); file_put_contents($argv[1], "written");';
    file_put_contents($note, '');
    $p = proc_open([PHP_BINARY, '-r', $one, '--', $note, (string)$size], [0 => ['pipe', 'r'], 1 => ['pipe', 'w']], $q);
    usleep(1500000);
    echo "  one write of {$size}: ", 'written' === file_get_contents($note) ? 'returns' : 'waits for the reader', "\n";
    proc_terminate($p);
}
proc_terminate($proc);
