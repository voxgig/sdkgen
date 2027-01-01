# ProjectName SDK binary feature: what the suites of its links and uploads share

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use JSON::PP ();
use MIME::Base64 ();
use Scalar::Util ();
use Time::HiRes ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
use lib "$__dir/../../../lib";
use ProjectNameSDK;
require(Cwd::abs_path("$__dir/../../runner.pm"));


package ProjectNameBinarySupport;

our $TRUE = Voxgig::Struct::JTRUE();
our $FALSE = Voxgig::Struct::JFALSE();
our $JSON = JSON::PP->new->canonical->allow_nonref->allow_blessed->convert_blessed->allow_unknown;

sub sdk {
  my ($opts) = @_;
  return ProjectNameSDK->new(ProjectNameTestRunner::at_path($opts));
}

our $PROBE = sdk({ base => 'http://127.0.0.1:1', auth => { active => $FALSE } });
our $CONFIG = ProjectNameConfig::shared_config();
# The plugins this SDK was generated with, as the active feature holds them.
our %PLUGINS = map { ($_ => 1) } @{ sdk({ base => 'http://127.0.0.1:1', auth => { active => $FALSE },
  feature => { binary => { active => $TRUE } } })->{_binary}->plugins };

sub has { return $PLUGINS{ $_[0] } ? 1 : 0 }

sub featured { return defined(($CONFIG->{feature} || {})->{ $_[0] }) ? 1 : 0 }

sub accessors {
  my ($client) = @_;
  my $found = ProjectNameTestRunner::accessors($client);
  return { map { ($_ => $found->{$_}) } grep { $CONFIG->{entity}{$_} } keys %$found };
}

sub action_of { return ($_[0]->{select} || {})->{'$action'} }

# What a call on a point needs: a value for each path parameter and each field
# its selector requires (the match), and those with its action (the data).
sub needs {
  my ($point) = @_;
  my @names = map { /\A\{(.+)\}\z/ ? $1 : () } grep { defined $_ && !ref $_ } @{ $point->{parts} || [] };
  push @names, map { $_->{name} } @{ ($point->{args} || {})->{params} || [] };
  push @names, @{ ($point->{select} || {})->{exist} || [] };
  my %match = map { ($_ => 'p1') } grep { defined $_ } @names;
  my $action = action_of($point);
  return (\%match, { %match, (defined $action ? ('$action' => $action) : ()) });
}

# Headers that state a transfer's length, range or condition.
my @TRANSFER_HEADERS = qw(accept-encoding content-length if-match if-none-match if-range range);
# Headers that the client, a transfer, or a feature that is on, sends by itself.
my @SET_HEADERS = (@TRANSFER_HEADERS, qw(accept content-digest content-type cookie idempotency-key repr-digest
  traceparent user-agent x-client-id x-request-id x-span-id x-trace-id),
  map { lc $_ } keys %{ ($CONFIG->{options} || {})->{headers} || {} });

# What a slot's entity holds: what the endpoint requires, less each transfer header, and
# less any other header sent by itself where the endpoint is its operation's only one.
sub held {
  my ($slot) = @_;
  my $lone = 1 == @{ $CONFIG->{entity}{ $slot->{entity} }{op}{ $slot->{op} }{points} };
  my %own = map { ($_ => 1) } $lone ? @SET_HEADERS : @TRANSFER_HEADERS;
  my ($match) = needs($slot->{point});
  for my $arg (@{ ($slot->{point}{args} || {})->{header} || [] }) {
    delete $match->{ $arg->{name} } if $own{ lc($arg->{orig} // $arg->{name}) };
  }
  return $match;
}

sub bound {
  my ($ent, $slot) = @_;
  return '' eq $slot->{slot} ? $ent->binary : $ent->binary($slot->{slot});
}

sub handle {
  my ($client, $slot) = @_;
  my $accessor = $slot->{accessor};
  my $ent = $client->$accessor();
  $ent->data_set(held($slot));
  $ent->match_set(held($slot));
  return ($ent, bound($ent, $slot));
}

# The slots, as the generator makes them: each link a point states, by its slot and
# direction, an action's first, then a plain load's, then a plain create's or update's,
# whose answer alone states one: its `kind` is `record`. One that opens an upload session
# of `@sessions` comes after any to the file. `complete` is the operation that ends a write.
sub link_slots {
  my (@sessions) = @_;
  my $acc = accessors($PROBE);
  my @out;
  for my $entity (grep { defined $acc->{$_} } sort keys %{ $CONFIG->{entity} }) {
    my $ops = $CONFIG->{entity}{$entity}{op} || {};
    my (@found, @rank, %seen);
    for my $op (qw(load list create update patch remove)) {
      for my $point (@{ ($ops->{$op} || {})->{points} || [] }) {
        my $action = action_of($point);
        my $kind = defined $action ? 'action' : 'load' eq $op ? 'load' : 'record';
        for my $fact (@{ $point->{links} || [] }) {
          my $session = $fact->{session};
          next if defined $session && !('write' eq $fact->{dir} && grep { $_ eq $session } @sessions);
          push @rank, (defined $action ? 0 : { load => 1, create => 2 }->{$op} // 3) + (defined $session ? 4 : 0);
          push @found, { entity => $entity, accessor => $acc->{$entity}, slot => $fact->{slot}, op => $op,
            action => $action, point => $point, way => $fact->{dir}, kind => $kind, complete => $fact->{complete} };
        }
      }
    }
    push @out, grep { !$seen{"$_->{slot}\0$_->{way}"}++ }
      @found[sort { $rank[$a] <=> $rank[$b] || $a <=> $b } 0 .. $#found];
  }
  return @out;
}

# The operations that move the slot's bytes themselves, each with the type it declares.
sub direct_ways {
  my ($entity, $slot, $way) = @_;
  my $side = 'read' eq $way ? 'response' : 'body';
  my @out;
  for my $op ('read' eq $way ? qw(load) : qw(create update patch)) {
    my ($point) = grep {
      my $of = $_->{$side};
      'HASH' eq ref $of && 'raw' eq ($of->{kind} // '') && $of->{binary} && $slot eq (action_of($_) // '')
    } @{ ($CONFIG->{entity}{$entity}{op}{$op} || {})->{points} || [] };
    push @out, { op => $op, media => $point->{$side}{media} } if $point;
  }
  return @out;
}

sub direct_ops { return map { $_->{op} } direct_ways(@_) }

# Runs with the slot's links stated as `$facts`, in place of the model's.
sub stating {
  my ($slot, $facts, $what) = @_;
  my ($point, $entity) = ($slot->{point}, $CONFIG->{entity}{ $slot->{entity} });
  my @kept = map { [$_, $_->{links}] } $point, $entity;
  $point->{links} = $facts;
  $entity->{links} = [@{ $entity->{links} || [] }, map { $_->{url} } @$facts];
  my @out;
  my $done = eval { @out = $what->(); 1 };
  my $err = $@;
  for my $pair (@kept) {
    my ($node, $links) = @$pair;
    if (defined $links) { $node->{links} = $links }
    else { delete $node->{links} }
  }
  die $err unless $done;
  return @out;
}

sub place { return ProjectNameTestRunner::place(@_[0 .. 2], 1) }

# The endpoint that ends a write of the slot.
sub completing {
  my ($slot) = @_;
  my ($op, $action) = @{ $slot->{complete} || {} }{qw(op action)};
  return undef unless defined $op;
  my ($point) = grep { ($action // '') eq (action_of($_) // '') }
    @{ ($CONFIG->{entity}{ $slot->{entity} }{op}{$op} || {})->{points} || [] };
  return $point;
}

# Puts each part of a link in a record where the model's `$fact` says that it stands.
# Answers the headers that state the others.
sub linked {
  my ($record, $fact, $parts) = @_;
  my %headers;
  my $put = sub {
    my ($path, $value) = @_;
    return if !defined $path || ref $path || !defined $value;
    if ($path =~ /\Aheader:(.*)\z/s) { $headers{$1} = "$value" }
    else { place($record, $path, $value) }
  };
  $put->($fact->{$_}, $parts->{$_}) for grep { 'complete' ne $_ } sort keys %$parts;
  my $fields = ($fact->{complete} || {})->{fields} || {};
  $put->($fields->{$_}, $parts->{part}) for sort keys %$fields;
  return \%headers;
}

sub refused {
  my ($what) = @_;
  die "expected a refusal\n" if eval { $what->(); 1 };
  return $@;
}

sub code_of { return Scalar::Util::blessed($_[0]) && $_[0]->can('code') ? $_[0]->code : '' }

# Each link's own signature, a secret by its length.
sub signature { return 'Zq8tLmW2xYb4Rk0c' . $_[0] }

our $CANARY = 'canary-t7Yh3Kq9';
our @SECRETS = ('cred-t5Rw8Zp1', 'cred-u6Sx9Aq2', 'cred-bought-m3Nj7', $CANARY);
# The credential the client's scheme sends, as the scheme places it.
our $BASIC = MIME::Base64::encode_base64("$SECRETS[0]:$SECRETS[1]", '');
my $AUTH = defined((ProjectNameTestRunner::at_home($CONFIG->{options} || {}) || {})->{auth});

sub credentialed {
  my ($extra) = @_;
  my $opts = $AUTH ? ProjectNameTestRunner::credential($SECRETS[0], $SECRETS[1]) : {};
  place($opts, 'auth.active', $TRUE) if $AUTH;
  return { %$opts, headers => { 'x-canary' => $CANARY, cookie => "sid=$CANARY" }, %{ $extra || {} } };
}

sub quoted {
  my ($err) = @_;
  return join "\n", "$err", $JSON->encode(Scalar::Util::blessed($err) && $err->can('to_h') ? $err->to_h : "$err");
}

# What a feature keeps, and what a link call is filed under.
sub kept {
  my ($client) = @_;
  return $JSON->encode([map { record($client, $_) }
    qw(audit cache clienttrack cost debug idempotency metrics proxy rbac retry telemetry)]);
}

sub record {
  my ($client, $feature) = @_;
  return $client->{"_$feature"};
}

# (Num $at) -> Str, the time of an ISO 8601 text, in UTC
sub iso_time {
  my ($at) = @_;
  my ($sec, $min, $hour, $day, $month, $year) = gmtime(int $at);
  return sprintf '%04d-%02d-%02dT%02d:%02d:%02d.%03dZ', $year + 1900, $month + 1, $day, $hour, $min, $sec,
    1000 * ($at - int $at);
}

sub in_future { return iso_time(Time::HiRes::time() + $_[0]) }

1;
