#!perl
# ProjectName SDK construction
#
# make_options over a config that declares a credential and two servers: a
# client without the credential is refused unless exempt, and a server is
# chosen by name.

use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";

use ProjectNameSDK;

my $CONFIG = {
  'main' => { 'name' => 'Probe' },
  'options' => {
    'base' => 'https://{region}.api.example.test',
    'server' => { 'region' => 'eu' },
  },
  'servers' => [
    { 'name' => 'production', 'url' => 'https://{region}.api.example.test',
      'variables' => { 'region' => 'eu' } },
    { 'name' => 'sandbox', 'url' => 'https://sandbox.example.test' },
  ],
  'credential' => ['apikey', 'secret'],
};

sub construct {
  my ($options) = @_;
  my $client = ProjectNameSDK->test(undef, undef);
  my $utility = $client->get_utility;
  my $ctx = $utility->{make_context}->({ 'options' => $options, 'config' => $CONFIG }, undef);
  $ctx->{client} = $client;
  $ctx->{utility} = $utility;
  return $utility->{make_options}->($ctx);
}

sub refused {
  my ($options, $code, $label, @words) = @_;
  my $opts = eval { construct($options) };
  my $err = $@;
  ok(!defined $opts, "$label: construction fails");
  is(ref $err ? $err->{code} : '', $code, "$label: the error carries $code");
  like("$err", qr/\Q$_\E/, "$label: the error names $_") for @words;
}

refused({}, 'auth_required', 'no credential', 'apikey and secret options', 'auth => undef');
refused({ 'apikey' => 'k1' }, 'auth_required', 'a key alone', 'the secret option');
refused({ 'apikey' => 'k1', 'secret' => '' }, 'auth_required', 'an empty secret', 'the secret option');
refused({ 'feature' => { 'secrets' => { 'active' => 0 } } }, 'auth_required', 'secrets off');

for my $case (
  [{ 'apikey' => 'k1', 'secret' => 's1' }, 'both credentials'],
  [{ 'auth' => undef }, 'auth undef'],
  [{ 'test' => { 'active' => 1 } }, 'the test option'],
  [{ 'feature' => { 'test' => { 'active' => 1 } } }, 'the test feature'],
  [{ 'feature' => { 'secrets' => { 'active' => 1 } } }, 'the secrets feature'],
) {
  my $opts = eval { construct($case->[0]) };
  ok(defined $opts, 'exempt: ' . $case->[1]) or diag("$@");
}

for my $case (
  [{ 'server' => 'sandbox' }, 'https://sandbox.example.test', 'a name'],
  [{ 'server' => 'production' }, 'https://eu.api.example.test', 'a templated name'],
  [{ 'server' => 'sandbox', 'base' => 'http://localhost:9000' }, 'http://localhost:9000', 'base wins'],
  [{}, 'https://eu.api.example.test', 'no server'],
  [{ 'server' => { 'region' => 'us' } }, 'https://us.api.example.test', 'the map form'],
) {
  my $opts = construct({ %{ $case->[0] }, 'auth' => undef });
  is($opts->{base}, $case->[1], 'server: ' . $case->[2]);
}

refused({ 'auth' => undef, 'server' => 'prod' }, 'server_unknown', 'an unknown server',
  "'prod'", 'production, sandbox');
refused({ 'auth' => undef, 'server' => 'prod', 'test' => { 'active' => 1 } }, 'server_unknown',
  'an unknown server in test mode');

done_testing();
