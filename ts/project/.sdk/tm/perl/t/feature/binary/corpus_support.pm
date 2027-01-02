# ProjectName SDK binary feature: what the runners of its shared cases have in common
#
# A case is a conversation: calls, and for each the requests that it sends, with
# their answers.

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use Scalar::Util ();
use Test::More ();
use Time::HiRes ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/binary_support.pm"));

package ProjectNameBinaryCorpus;

our %ORIGIN = (api => 'https://api.example.test', far => 'https://files.example.test',
  other => 'https://other.example.test');

my %TRANSPORT = map { ($_ => 1) } qw(accept accept-encoding connection content-length host user-agent);

# The client's own secrets, and what the signature of every link begins with.
my $COOKIE = 'sid-w5Nc8Jd2';
our @OWN = (@ProjectNameBinarySupport::SECRETS[0, 1], $ProjectNameBinarySupport::BASIC, $COOKIE);
our $STEM = ProjectNameBinarySupport::signature('');
my $CANARY = $ProjectNameBinarySupport::CANARY;

our $BLOCK = pack 'C*', map { ($_ * 7 + ($_ >> 8)) & 255 } 0 .. 65535;

my %TIME_AS = (
  iso => \&ProjectNameBinarySupport::iso_time,
  seconds => sub { $_[0] },
  millis => sub { 1000 * $_[0] },
  local => sub { substr(ProjectNameBinarySupport::iso_time($_[0]), 0, 19) },
  offset => sub { substr(ProjectNameBinarySupport::iso_time($_[0] + 7200), 0, 19) . '+02:00' },
  http => sub {
    my ($wday, $month, $day, $time, $year) = split ' ', scalar gmtime $_[0];
    return sprintf '%s, %02d %s %s %s GMT', $wday, $day, $month, $year, $time;
  },
);

# A case with each word replaced, as `#SIG1` by the signature of the first link, and
# `{ in => 60 }` by a time so many seconds from `$now`. A null of its JSON is undef.
sub filled_in {
  my ($node, $now, $words) = @_;
  return undef if !defined $node || Voxgig::Struct::is_jnull($node);
  return [map { filled_in($_, $now, $words) } @$node] if 'ARRAY' eq ref $node;
  if (Voxgig::Struct::ismap($node)) {
    return $TIME_AS{ $node->{as} // 'iso' }->($now + $node->{in}) if defined $node->{in};
    return { map { (filled_in($_, $now, $words) => filled_in($node->{$_}, $now, $words)) } keys %$node };
  }
  return $node if ref $node || Voxgig::Struct::_is_number_sv($node);
  return $node =~ s{#([A-Z]+)([0-9]?)}{
    'SIG' eq $1 ? ProjectNameBinarySupport::signature($2) : $words->{"$1$2"} // $words->{$1} // $&
  }ger;
}

sub shown { return $ProjectNameBinarySupport::JSON->encode($_[0]) }

sub _map { return ref $_[0] && !Voxgig::Struct::is_jbool($_[0]) && 'HASH' eq (Scalar::Util::reftype($_[0]) // '') }

# How a value differs from what a case says of it, if anything: a map names only what
# the case is about, null is nothing, and `#ANY` is anything else.
sub differs {
  my ($got, $want, $at) = @_;
  if (_map($want)) {
    return map { differs(_map($got) ? $got->{$_} : undef, $want->{$_}, "$at.$_") } sort keys %$want;
  }
  if ('ARRAY' eq ref $want) {
    return map { differs('ARRAY' eq ref $got ? $got->[$_] : undef, $want->[$_], "$at.$_") } 0 .. $#$want;
  }
  $got = undef if Voxgig::Struct::is_jnull($got);
  return () if !defined $want ? !defined $got : defined $got && ('#ANY' eq $want || "$got" eq "$want");
  return "$at is " . shown($got) . ', not ' . shown($want);
}

# A map with what a case states in place of its members, deep within it, where null
# takes one out.
sub changed {
  my ($held, $given) = @_;
  return $given unless _map($given);
  my $own = _map($held) ? { %$held } : {};
  for my $name (keys %$given) {
    my $value = changed($own->{$name}, $given->{$name});
    if (defined $value) { $own->{$name} = $value }
    else { delete $own->{$name} }
  }
  return $own;
}

sub _bytes { my ($text) = @_; utf8::encode($text) if utf8::is_utf8($text); return $text }

# The words that a text does not have in their order, and those it is to lack.
sub misses {
  my ($text, $want, $at) = @_;
  $text = _bytes($text);
  my ($from, @out) = (0);
  for my $word (map { _bytes($_) } @{ $want->{has} || [] }) {
    my $found = index $text, $word, $from;
    if (0 > $found) { push @out, "$at lacks $word" }
    else { $from = $found + length $word }
  }
  return @out, map { "$at has $_" } grep { 0 <= index $text, _bytes($_) } @{ $want->{lacks} || [] };
}

# The answer of an endpoint that has this for its record, where the model takes it from.
sub recorded {
  my ($point, $record, $headers) = @_;
  my $res = ($point->{transform} || {})->{res};
  my ($path) = (defined $res && !ref $res ? $res : '') =~ /\A`(body.*)`\z/s;
  my $json = {};
  ProjectNameBinarySupport::place($json, $path // 'body', $record);
  return { headers => { 'content-type' => 'application/json', %{ $headers || {} } }, body => { json => $json->{body} } };
}

# The first plugin, feature or option of a case that this SDK does not have.
sub lacks_of {
  my ($kase, @plugins) = @_;
  my @clients = ($kase, grep { ref } map { $_->{client} } @{ $kase->{steps} });
  my $option = ProjectNameSchema::option();
  my @lacking = (
    (grep { !ProjectNameBinarySupport::has($_) } @plugins, @{ $kase->{plugin} || [] }),
    (grep { !ProjectNameBinarySupport::featured($_) } map { $_->{name} } map { @{ $_->{feature} || [] } } @clients),
    (grep { defined(($option->{$_} || {})->{retired}) } map { keys %{ $_->{options} || {} } } @clients));
  return $lacking[0];
}

# Runs each case of a section that this SDK can drive, and says how many that were.
# `missing` answers what a case needs that this SDK lacks, and `run` runs one.
sub run_section {
  my ($corpus, $name, %kind) = @_;
  my $section = "feature.binary.$name";
  return Test::More::subtest($section => sub {
    my $held = (($corpus->{feature} || {})->{binary} || {})->{$name};
    Test::More::plan(skip_all => "$section: no such section in this project's corpus") unless defined $held;
    my @cases = @{ $held->{set} || [] };
    Test::More::ok(0 < @cases, "corpus section $section holds cases");
    my $ran = 0;
    for my $raw (@cases) {
      my $kase = filled_in($raw, 0, {});
      my $lacking = $kind{missing}->($kase);
      Test::More::diag("skip \"$kase->{name}\": needs $lacking, which this SDK does not have"), next
        if defined $lacking;
      $ran++;
      my @found;
      local $SIG{__WARN__} = sub { push @found, "warned: $_[0]" };
      push @found, "threw: $@" unless eval { push @found, $kind{run}->($raw); 1 };
      Test::More::ok(!@found, $kase->{name}) or Test::More::diag(map { "$kase->{name}: $_\n" } @found);
    }
    Test::More::diag("$section: ran $ran of " . @cases . ' case(s)');
    Test::More::diag("$section: inert (this SDK can drive none of its cases)") unless $ran;
  });
}

sub corpus {
  open my $fh, '<:raw', "$__dir/../../../SDKREL/.sdk/test/test.json" or return undef;
  return Voxgig::Struct::parse_json(do { local $/; <$fh> });
}

# One case as it runs. Each kind of case is a class of its own, which says what the calls
# are made on (`start`), what a mock holds (`mocked`), a step's `call`, the `token` that
# it leaves, how its `outcome` differs, and how a request is held (`check`) and answered
# (`reply`).
package ProjectNameBinaryCorpusWorld;

*differs = \&ProjectNameBinaryCorpus::differs;
*misses = \&ProjectNameBinaryCorpus::misses;

sub new {
  my ($class, $kase, %more) = @_;
  # `own` is what of the client's own the API was sent first, as it is then to be each
  # time, `open` says that a client of this case holds no credential, `wire` what a step
  # has yet to send, and `at` the number of the step and of its request.
  return bless { kase => $kase, open => 0, wire => [], at => [0, 0], lines => [], found => [], %more }, $class;
}

# Runs the steps. What is wrong with the case: a control must have a finding of its
# own, and no other case has any.
sub run {
  my ($self) = @_;
  my $control = $self->{kase}{control};
  $self->run_step($_) for @{ $self->{kase}{steps} };
  return @{ $self->{found} } unless defined $control;
  my @other = grep { 0 != index $_, "$control: " } @{ $self->{found} };
  return @other < @{ $self->{found} } ? @other : 'the check that it is a control of found nothing';
}

# Bytes as a case writes them: a text, JSON after `pad` spaces, or a part of its file,
# `from` where and how many, else to the file's end.
sub bytes_of {
  my ($self, $body) = @_;
  return '' unless defined $body;
  return ProjectNameBinaryCorpus::_bytes($body) unless ref $body;
  return ProjectNameBinaryCorpus::_bytes((' ' x ($body->{pad} // 0))
    . Voxgig::Struct::jsonify($body->{json}, { indent => 0 })) if exists $body->{json};
  my $from = $body->{from} // 0;
  my $stop = defined $body->{size} ? $from + $body->{size} : $self->{kase}{file}{size};
  return $stop <= $from ? '' : substr $BLOCK x (1 + int($stop / length $BLOCK)), $from, $stop - $from;
}

sub note {
  my ($self, $kind, @what) = @_;
  push @{ $self->{found} }, map { "$kind: step $self->{at}[0] request $self->{at}[1]: $_" } @what;
  return;
}

# Holds what a request carries against the case. A bare one has nothing of the client's,
# and no header that neither the case names nor a transport adds.
sub _check_carried {
  my ($self, $want, $got, $bare) = @_;
  my ($headers, $stated) = ($got->{headers}, $want->{headers} || {});
  my $length = length $got->{body};
  $self->note(wire => differs($headers, $stated, 'its header'));
  $self->note(wire => differs($headers->{'content-length'} // $length, $length, 'its length'));
  my $all = join "\n", $got->{url}, ProjectNameBinaryCorpus::_bytes(ProjectNameBinaryCorpus::shown($headers)),
    $got->{body};
  $self->note(wire => misses($all, $want, 'it'));
  if ($bare) {
    $self->note(bare => map { "it has a header that no one stated: $_" }
      grep { !$TRANSPORT{$_} && !exists $stated->{$_} } sort keys %$headers);
    $self->note(bare => misses($all, { lacks => [@OWN, $CANARY] }, 'it'));
    return;
  }
  my $own = join ',', grep { 0 <= index $all, $_ } $CANARY, @OWN;
  $self->{own} //= $own;
  $self->note(wire => differs($headers, { 'x-canary' => $CANARY }, 'its header'));
  $self->note(wire => differs($own, $self->{own}, 'what it has of the client'));
  return;
}

# A fault of the runner's own, which an SDK would take for a lost request.
sub _sure {
  my ($self, $what) = @_;
  my $out;
  return $out if eval { $out = $what->(); 1 };
  $self->note(wire => "the runner failed: " . (my $err = $@));
  die $err;
}

# The transport of a case: holds each request against the next one expected, and answers it.
sub _answer {
  my ($self, $url, $fetchdef) = @_;
  $self->{at}[1]++;
  my $expected = shift(@{ $self->{wire} }) || {};
  my ($want, $res) = ($expected->{req}, $expected->{res} || {});
  my $sent = $fetchdef->{headers} || {};
  my ($body, $whole) = ($fetchdef->{body} // '', '');
  my $next = ref $body ? ProjectNameUtilities::chunk_reader($body) : undef;
  while (defined(my $chunk = $next ? $next->() : undef)) { $whole .= $chunk }
  my $got = { url => "$url", method => uc($fetchdef->{method} // 'GET'),
    headers => { map { (lc $_ => "$sent->{$_}") } keys %$sent },
    body => $next ? $whole : ProjectNameBinaryCorpus::_bytes($body) };
  $got->{headers}{'x-added'} = $CANARY if 'bare' eq ($self->{kase}{control} // '');
  unless ($want) {
    $self->note(wire => "it is one more than the case has: $got->{method} $got->{url}");
    return (undef, 'the case answers no such request');
  }
  $self->_sure(sub { $self->_check_carried($want, $got, $self->check($want, $got)) });
  Time::HiRes::sleep($res->{delay} / 1000) if defined $res->{delay};
  return (undef, 'the connection was lost') if ProjectNameHelpers::is_true($res->{lost});
  my $said = $self->_sure(sub { $self->reply($want, $res, $got) });
  my $text = $self->bytes_of($said->{body});
  my $status = $said->{status} // 200;
  my $read = sub { local $SIG{__WARN__} = sub { }; '' eq $text ? undef : Voxgig::Struct::parse_json($text) };
  my $headers = $said->{headers} || {};
  # A body that is no JSON is marked, as the SDK's own transport marks it, and a
  # download is a stream.
  my $made = { status => $status, statusText => '', headers => { map { (lc $_ => $headers->{$_}) } keys %$headers },
    json => $read, unreadable => (eval { $read->(); 1 } ? 0 : 1) };
  my @parts = ($text);
  return { %$made, stream => sub { shift @parts } }
    if 'read' eq (($fetchdef->{transfer} || {})->{direction} // '') && 200 <= $status && $status < 300;
  return { %$made, body => $text };
}

sub _open_client {
  my ($self, $how) = @_;
  my $lines = $self->{lines} = [];
  Scalar::Util::weaken(my $world = $self);
  my $kase = $self->{kase};
  my @feature = map { 'test' eq $_->{name} ? $self->mocked($_) : $_ } @{ $how->{feature} // $kase->{feature} // [] };
  push @feature, { name => 'log', active => $ProjectNameBinarySupport::TRUE, logger => sub { push @$lines, "$_[0]" } }
    if ProjectNameBinarySupport::featured('log');
  # What the project starts for every client would add to the requests of a case.
  my %named = map { ($_->{name} => 1) } @feature;
  push @feature, map { +{ name => $_, active => $ProjectNameBinarySupport::FALSE } } grep {
    !$named{$_} && ProjectNameTestRunner::turned_on({}, $_)
  } sort keys %{ $ProjectNameBinarySupport::CONFIG->{feature} || {} };
  my $headers = { headers => { 'x-canary' => $CANARY, cookie => "sid=$COOKIE" } };
  my $opts = { base => $kase->{origin}{api}, path => { prefix => '', suffix => '' },
    system => { fetch => sub { $world->_answer(@_) } },
    %{ $self->{open} ? $headers : ProjectNameBinarySupport::credentialed($headers) },
    %{ $how->{options} // $kase->{options} // {} }, feature => \@feature };
  $self->{client} = ProjectNameSDK->new(ProjectNameTestRunner::filled(ProjectNameTestRunner::translated($opts)));
  $self->start;
  return;
}

sub run_step {
  my ($self, $step) = @_;
  $self->{at} = [$self->{at}[0] + 1, 0];
  $self->{wire} = [@{ $step->{wire} || [] }];
  $self->_open_client(ref $step->{client} ? $step->{client} : {}) if !$self->{client} || defined $step->{client};
  my $ctrl = { explain => {}, %{ $step->{ctrl} || {} } };
  my ($began, $got, $err) = (Time::HiRes::time());
  local $SIG{ALRM} = sub { die "the call did not end in 10 seconds\n" };
  alarm 10;
  $err = $@ || 'it failed without a word' unless eval { $got = $self->call($step, $ctrl); 1 };
  alarm 0;
  my $took = int(1000 * (Time::HiRes::time() - $began));
  my $left = $self->token;
  $self->{token} = $left if defined $left;
  $self->note(wire => @{ $self->{wire} } . ' more were to follow') if @{ $self->{wire} };
  my $out = $step->{out} || {};
  $self->note(out => $self->_ended($out, $err, $took), $self->outcome($out, $got, $left));

  # A token's own URL is all that shows a link.
  my $lacks = { lacks => [@OWN, $STEM, @{ $self->{kase}{secret} || [] }] };
  my %shown = (error => defined $err ? ProjectNameBinarySupport::quoted($err) : '', log => join("\n", @{ $self->{lines} }),
    explain => ProjectNameBinaryCorpus::shown($ctrl->{explain}), feature => ProjectNameBinarySupport::kept($self->{client}),
    token => ProjectNameBinaryCorpus::shown({ %{ $left || {} }, url => '' }));
  $self->note(secret => misses($shown{$_}, $lacks, "its $_")) for sort keys %shown;
  return;
}

# How a call ended, against what the case says of it.
sub _ended {
  my ($self, $out, $err, $took) = @_;
  my $want = $out->{err};
  my @found = $took < ($out->{took} // 0) ? "it took no more than $took ms" : ();
  push @found, 'the call was to fail' if defined $want && !defined $err;
  my $code = defined $err ? ProjectNameBinarySupport::code_of($err) : '';
  push @found, "the call failed: $code $err" if !defined $want && defined $err;
  if (defined $want && defined $err) {
    my $status = Scalar::Util::blessed($err) && $err->can('status') ? $err->status : undef;
    push @found, differs({ code => $code, status => $status },
      { map { ($_ => $want->{$_}) } grep { exists $want->{$_} } qw(code status) }, 'the error');
    push @found, misses("$err" =~ s/\$client->binary->/client.binary./gr, $want, "the message $err");
  }
  return @found, map { differs(ProjectNameBinarySupport::record($self->{client}, $_), $out->{kept}{$_}, $_) }
    sort keys %{ $out->{kept} || {} };
}

1;
