#!perl
# ProjectName SDK file content rule test
#
# The content rule a file flow's steps share with apidef, which pins the same
# rows in its own content fixture: bytes as hex, text as a JSON string.

use strict;
use warnings;
use Test::More;
use FindBin;
use Cwd ();
use JSON::PP ();

require(Cwd::abs_path("$FindBin::Bin/runner.pm"));

my @ROWS = (
  ['bytes', 8, 0, '000007070e0e1515'],
  ['bytes', 6, 250, 'fafa01010808'],
  ['bytes', 1, 9, '09'],
  ['bytes', 0, 3, ''],
  ['text', 6, 0, q{"  ''.."}],
  ['text', 4, 94, '"~~%%"'],
  ['text', 3, 95, '"\\n\\n&"'],
);

for my $row (@ROWS) {
  my ($content, $size, $seed, $want) = @$row;
  my $got = ProjectNameTestRunner::file_content($content, $size, $seed);
  is('bytes' eq $content ? unpack('H*', $got) : JSON::PP->new->allow_nonref->encode($got), $want,
    "$content $size $seed");
}

my $bytes = join ' ', unpack('(H2)*', ProjectNameTestRunner::file_content('bytes', 512, 1));
for my $pair (qw(00 ff 0d 0a 22 2d)) {
  like($bytes, qr/\b$pair $pair\b/, "bytes hold $pair $pair");
}
my $text = ProjectNameTestRunner::file_content('text', 192, 1);
for my $pair ("\n\n", '""', '--') {
  ok(index($text, $pair) >= 0, 'text holds ' . JSON::PP->new->allow_nonref->encode($pair));
}

done_testing();
