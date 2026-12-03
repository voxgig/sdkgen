#!perl
# ProjectName SDK construction
#
# make_options over a config that declares a credential, its servers and its
# features: a client without the credential is refused unless exempt, a server
# is chosen by name, and only a generated feature can be switched on.

use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";

use ProjectNameSDK;

my $CONFIG = {
  'main' => { 'name' => 'Probe' },
  'feature' => { 'secrets' => {}, 'test' => {} },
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

refused({ 'auth' => undef, 'feature' => { 'nosuch' => { 'active' => 1 } } }, 'feature_unknown',
  'an unknown feature', "no feature is named 'nosuch'", 'the SDK generates secrets, test');
refused({ 'auth' => undef, 'feature' => [{ 'name' => 'nosuch', 'active' => 1 }] }, 'feature_unknown',
  'an unknown feature in the list form', "'nosuch'");
refused({ 'feature' => { 'nosuch' => { 'active' => 1 }, 'secrets' => { 'active' => 1 } } },
  'feature_unknown', 'an unknown feature beside the secrets exemption', "'nosuch'");
refused({ 'auth' => undef, 'clean' => { 'values' => 'nosuch' },
  'feature' => { 'nosuch' => { 'active' => 1 } } }, 'feature_unknown', 'an unknown feature, cleaned',
  "no feature is named '[redacted]'");

{
  package ConstructionCarrier;
  sub new { return bless {}, shift }
  sub get_name { return 'nosuch' }
}

for my $case (
  [{ 'feature' => { 'nosuch' => { 'active' => 0 } } }, 'an unknown inactive feature'],
  [{ 'feature' => { 'nosuch' => {} } }, 'an unknown feature with no active flag'],
  [{ 'feature' => { 'nosuch' => { 'active' => 1 } }, 'extend' => [ConstructionCarrier->new] },
    'a name an extend instance carries'],
) {
  my $opts = eval { construct({ %{ $case->[0] }, 'auth' => undef }) };
  ok(defined $opts, $case->[1] . ' constructs') or diag("$@");
}

done_testing();
