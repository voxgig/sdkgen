#!perl
# ProjectName SDK server variables
#
# A templated base URL takes each {name} from the `server` option. A missing
# or empty value fails construction; test mode fills in test-<name>.

use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Cwd ();

use ProjectNameSDK;
require(Cwd::abs_path("$FindBin::Bin/runner.pm"));

# A client of options written where the generator sets them, and the base it holds.
sub client { return ProjectNameSDK->new(ProjectNameTestRunner::at_path($_[0])) }
sub base_of { return ProjectNameTestRunner::at_home($_[0]->options_map())->{base} }

# A variable no API declares, so the API's own server defaults cannot fill it.
my $base = 'https://api.example.test/bot{zzvar}';

for my $server ({}, { 'zzvar' => '' }) {
  my $client = eval { client({ 'base' => $base, 'server' => $server, 'auth' => undef }) };
  my $err = $@;
  ok(!defined $client, 'construction fails without a value for zzvar');
  is(ref $err ? $err->{code} : '', 'server_var_required', 'the error carries its code');
  like("$err", qr/the server variable 'zzvar' is required/, 'the error names the variable');
  like("$err", qr/\Q$base\E/, 'the error quotes the base URL');
}

my $filled = client({ 'base' => $base, 'server' => { 'zzvar' => 'T1' }, 'auth' => undef });
is(base_of($filled), 'https://api.example.test/botT1',
  'a server value fills the base');

my $testmode = client({ 'base' => $base, 'test' => { 'active' => 1 } });
is(base_of($testmode), 'https://api.example.test/bottest-zzvar',
  'the test option fills test-<name>');

my $mock = ProjectNameSDK->test(undef, ProjectNameTestRunner::at_path({ 'base' => $base }));
is(base_of($mock), 'https://api.example.test/bottest-zzvar',
  'the test feature fills test-<name>');

done_testing();
