#!perl
# ProjectName SDK server variables
#
# A templated base URL takes each {name} from the `server.variable` option.
# A missing or empty value fails construction; test mode fills in test-<name>.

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

# Auth switched off, so a secured API's own credential check stays out of it.
my $OFF = { 'auth' => { 'active' => 0 } };

# A variable no API declares, so the API's own server defaults cannot fill it.
my $base = 'https://api.example.test/bot{zzvar}';

# The value as the error tells a caller to pass it, wherever the model places it.
my $PASSED = "{ zzvar: '...' }";
my $VARPATH = ProjectNameTestRunner::option_table()->{'server.variable'}{path};
$PASSED = "{ $_: $PASSED }" for reverse split /\./, $VARPATH;

for my $server ({}, { 'zzvar' => '' }) {
  my $client = eval { client({ 'base' => $base, 'server' => { 'variable' => $server }, %$OFF }) };
  my $err = $@;
  ok(!defined $client, 'construction fails without a value for zzvar');
  is(ref $err ? $err->{code} : '', 'server_var_required', 'the error carries its code');
  like("$err", qr/the server variable 'zzvar' is required/, 'the error names the variable');
  like("$err", qr/\Q$base\E/, 'the error quotes the base URL');
  like("$err", qr/pass \Q$PASSED\E in the SDK options/, 'the error says where the value goes');
}

# The URL it quotes can carry userinfo, so the refusal is cleaned.
{
  my $client = eval { client({ 'base' => 'https://probe:ZZPASS7@api.example.test/bot{zzvar}',
    'clean' => { 'values' => ['ZZPASS7'] }, %$OFF }) };
  my $err = $@;
  is(ref $err ? $err->{code} : '', 'server_var_required', 'a URL holding userinfo is refused');
  unlike("$err" . (ref $err ? $err->{msg} : ''), qr/ZZPASS7/, 'the refusal is cleaned');
}

my $filled = client({ 'base' => $base, 'server' => { 'variable' => { 'zzvar' => 'T1' } }, %$OFF });
is(base_of($filled), 'https://api.example.test/botT1',
  'a server value fills the base');

my $testmode = client({ 'base' => $base, 'test' => { 'active' => 1 } });
is(base_of($testmode), 'https://api.example.test/bottest-zzvar',
  'the test option fills test-<name>');

my $mock = ProjectNameSDK->test(undef, ProjectNameTestRunner::at_path({ 'base' => $base }));
is(base_of($mock), 'https://api.example.test/bottest-zzvar',
  'the test feature fills test-<name>');

done_testing();
