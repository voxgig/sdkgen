#!perl
# ProjectName SDK netsim test
#
# Network-behaviour simulation over the offline mock transport. The test
# feature accepts an optional "net" config so unit tests can exercise slow,
# failing and offline conditions without a live server. These checks drive
# the transport through direct(), which needs no entity, so they run for
# every generated SDK regardless of its API shape.

use strict;
use warnings;
use Test::More;
use Cwd ();
use FindBin;
use lib "$FindBin::Bin/../lib";
use Time::HiRes ();

use ProjectNameSDK;
require(Cwd::abs_path("$FindBin::Bin/runner.pm"));

# A project may start retry for every client, whose next attempt would succeed.
sub once {
  return ProjectNameTestRunner::at_path({ 'feature' => { 'retry' => { 'active' => 0 } } });
}

{
  my $sdk = ProjectNameSDK->test({ 'net' => { 'offline' => 1 } }, undef);
  my $res = $sdk->direct({ 'path' => '/ping' });
  ok(!$res->{ok}, 'offline network must fail the call');
  ok(defined $res->{err}, 'offline network yields an error');
}

{
  my $sdk = ProjectNameSDK->test({ 'net' => { 'fail' => { 'times' => 1, 'status' => 503 } } }, once());
  my $res = $sdk->direct({ 'path' => '/ping' });
  ok(!$res->{ok}, 'a simulated failure fails the call');
  is($res->{status}, 503, 'simulated failure status is surfaced');
}

for my $opts (undef, { 'net' => { 'fail' => { 'times' => 1, 'status' => 503 } } }) {
  my $res = ProjectNameSDK->test($opts, once())->direct({ 'path' => '/ping' });
  ok(!exists $res->{text}, 'a test-mode result has no text');
}

{
  my $sdk = ProjectNameSDK->test({ 'net' => { 'error' => { 'times' => 1 } } }, once());
  my $res = $sdk->direct({ 'path' => '/ping' });
  ok(!$res->{ok}, 'a simulated connection error fails the call');
  like('' . $res->{err}, qr/connection error/i, 'a simulated connection error says so');
}

{
  my $delay = 60;
  my $sdk = ProjectNameSDK->test({ 'net' => { 'latency' => { 'min' => $delay, 'max' => $delay } } }, undef);
  my $start = Time::HiRes::time();
  $sdk->direct({ 'path' => '/ping' });
  my $elapsed = int((Time::HiRes::time() - $start) * 1000);
  # Generous lower bound to stay robust on slow CI.
  ok($elapsed >= $delay - 25, "expected >= @{[$delay - 25]}ms latency, got ${elapsed}ms");
}

{
  my $sdk = ProjectNameSDK->test(undef, undef);
  ok(defined $sdk, 'plain test SDK still works with no net simulation');
}

done_testing();
