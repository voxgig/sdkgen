#!perl
# ProjectName SDK pipeline test
#
# Direct unit tests for the operation-pipeline utilities. The generated
# entity tests exercise the happy path; these drive the error and edge
# branches (missing spec/response/result, 4xx handling, transport
# failures, feature ordering, auth header shaping) that a normal
# success-path op never reaches. All utilities are reached through the
# client's utility view, so this suite is API-agnostic.

use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Scalar::Util ();
use Data::Dumper ();
use Compress::Zlib ();
use IO::Select ();
use IO::Socket::INET ();
use JSON::PP ();
use Math::BigFloat ();
use Math::BigInt ();
use MIME::Base64 ();
use POSIX ();
use Tie::Hash ();
use Time::HiRes ();
use Time::Piece ();
use Cwd ();

use ProjectNameSDK;

require(Cwd::abs_path("$FindBin::Bin/runner.pm"));

my $client = ProjectNameSDK->test(undef, undef);
my $utility = $client->get_utility;

# Fake client so the exact options shape is controlled (prepare_auth).
{
  package PipelineOptClient;

  sub new {
    my ($class, $options) = @_;
    return bless { options => $options }, $class;
  }

  sub options {
    my ($self) = @_;
    my $out = Voxgig::Struct::clone($self->{options});
    return Voxgig::Struct::ismap($out) ? $out : {};
  }
}

# Fake entity whose make() records data_set payloads (make_result list op).
{
  package PipelineFakeEntityRec;

  sub new { my ($class, $made) = @_; return bless { made => $made }, $class }
  sub data_set { my ($self, $d) = @_; push @{ $self->{made} }, $d; return }

  package PipelineFakeEntity;

  sub new { my ($class, $made) = @_; return bless { made => $made }, $class }
  sub make { my ($self) = @_; return PipelineFakeEntityRec->new($self->{made}) }
}

sub make_ctx {
  my (%args) = @_;
  my $u = $args{utility} || $utility;
  my $c = $args{client} || $client;
  my $ctx = $u->{make_context}->({
    'opname' => ($args{opname} || 'load'),
    'client' => $c,
    'utility' => $u,
  }, undef);
  if (!defined $ctx->{options} && $c->can('options')) {
    $ctx->{options} = $c->options;
  }
  return $ctx;
}

# Transport-shaped response with a re-readable body + lowercase headers.
sub resp {
  my ($status, $data, $headers) = @_;
  my $h = {};
  for my $k (keys %{ $headers || {} }) {
    $h->{lc $k} = $headers->{$k};
  }
  return ProjectNameResponse->new({
    'status' => $status,
    'statusText' => ($status < 400 ? 'OK' : 'ERR'),
    'body' => 'body',
    'json' => sub { $data },
    'headers' => $h,
  });
}

# A transport's answer whose body counts the times it is let go, and that
# count; `reads` gives it a json().
sub counted {
  my ($status, $reads) = @_;
  my $let = { 'released' => 0 };
  my $answer = { 'status' => $status, 'statusText' => ($status < 400 ? 'OK' : 'ERR'),
    'headers' => {}, 'body' => 'body', 'cancel' => sub { $let->{released}++ } };
  $answer->{json} = sub { { 'ok' => ($status < 400 ? 1 : 0) } } if $reads;
  return ($answer, $let);
}

sub spec_of {
  my (%map) = @_;
  return ProjectNameSpec->new({
    'step' => 's', 'method' => 'GET', 'headers' => {}, %map });
}

# A utility view whose fetcher is overridden.
sub util_with {
  my ($fetcher) = @_;
  my $u = $client->get_utility;
  $u->{fetcher} = $fetcher;
  return $u;
}

sub is_sdk_error {
  my ($err) = @_;
  return Scalar::Util::blessed($err) && $err->isa('ProjectNameError');
}


# === make_point ===

{
  my $ctx = make_ctx(opname => 'nope');
  my (undef, $err) = $utility->{make_point}->($ctx);
  is($err->{code}, 'point_op_allow', 'make_point rejects a disallowed operation');
}

{
  my $plain = { 'method' => 'GET', 'parts' => ['episode', '{id}'], 'select' => { 'exist' => ['id'] } };
  my $audio = { 'method' => 'GET', 'parts' => ['episode', '{id}', 'audio'],
    'select' => { 'exist' => ['id'], '$action' => 'audio' } };
  my $point = sub {
    my ($allow, $reqmatch) = @_;
    my $ctx = make_ctx();
    $ctx->{op} = ProjectNameOperation->new({
      'name' => 'load', 'entity' => 'episode', 'input' => 'match', 'points' => [$plain, $audio] });
    $ctx->{options} = ProjectNameTestRunner::at_path({ 'allow' => { 'op' => [$allow] } });
    $ctx->{reqmatch} = $reqmatch;
    $ctx->{match} = {};
    my ($out, $err) = $utility->{make_point}->($ctx);
    return defined $err ? $err->{code} : $out;
  };
  my $AUDIO = { '$action' => 'audio', 'id' => 'e1' };
  my $RECORD = { 'id' => 'e1' };
  is($point->('episode.load:audio', $AUDIO), $audio, 'an allow list entry may name an action');
  is($point->('episode.load:audio', $RECORD), 'point_op_allow', 'an action entry does not admit its operation');
  is($point->('Episode.Load:AUDIO', $AUDIO), $audio, 'an action entry matches in any case');
  is($point->('episode.load:video', $AUDIO), 'point_op_allow', 'another action entry does not admit');
  is($point->('episode.load', $AUDIO), $audio, 'an operation entry admits its actions');
  is($point->('load', $AUDIO), $audio, 'an op-name entry admits its actions');
  is($point->('load', $RECORD), $plain, 'an op-name entry admits the operation');
  is($point->('list', $RECORD), 'point_op_allow', 'another op-name entry does not admit');

  my $ctx = make_ctx();
  $ctx->{op} = ProjectNameOperation->new({
    'name' => 'load', 'entity' => 'episode', 'input' => 'match', 'points' => [{ 'parts' => ['a'] }] });
  $ctx->{options} = ProjectNameTestRunner::at_path({ 'allow' => { 'op' => ['list'] } });
  $ctx->{reqmatch} = { '$action' => 'audio' };
  my (undef, $err) = $utility->{make_point}->($ctx);
  like($err->{msg}, qr/Operation "load:audio"/, 'an allow-list refusal names the action');
}

{
  my $ctx = make_ctx();
  $ctx->{op}{points} = [];
  my (undef, $err) = $utility->{make_point}->($ctx);
  is($err->{code}, 'point_no_points', 'make_point rejects an operation with no endpoints');
}

{
  my $ctx = make_ctx();
  my $point = { 'parts' => ['a'], 'args' => { 'params' => [] } };
  $ctx->{op}{points} = [$point];
  my ($out, $err) = $utility->{make_point}->($ctx);
  ok(!defined $err, 'make_point single point: no error');
  is($out, $point, 'make_point returns the single point');
}

{
  my $ctx = make_ctx();
  my $preset = { 'parts' => ['a'] };
  $ctx->{out}{point} = $preset;
  my ($out, $err) = $utility->{make_point}->($ctx);
  ok(!defined $err, 'make_point preset: no error');
  is($out, $preset, 'make_point short-circuits a feature-supplied point');
}

{
  # The PrePoint short-circuit analog: a feature (e.g. rbac) places an
  # error in ctx.out.point; make_point must fail before any network.
  my $ctx = make_ctx();
  my $denial = $ctx->make_error('rbac_denied', 'denied');
  $ctx->{out}{point} = $denial;
  my ($out, $err) = $utility->{make_point}->($ctx);
  ok(!defined $out, 'make_point feature error: no point');
  is($err->{code}, 'rbac_denied', 'make_point surfaces a feature-supplied error');
}


# === make_spec ===

{
  my $ctx = make_ctx();
  my $preset = spec_of('method' => 'GET');
  $ctx->{out}{spec} = $preset;
  my ($out, $err) = $utility->{make_spec}->($ctx);
  ok(!defined $err, 'make_spec preset: no error');
  is($out, $preset, 'make_spec short-circuits a feature-supplied spec');
}


# === what a call passes ===

# Objects that hold fields, a text, what JSON makes of them, a set, a stream, a
# date as DateTime has it, and names as HTTP::Headers and Hash::MultiValue do.
{
  package PipelineHome;
  sub new { my ($class, %held) = @_; return bless { %held }, $class }

  package PipelineLabel;
  use overload '""' => sub { $_[0]{text} }, 'fallback' => 1;
  our @ISA = ('PipelineHome');

  package PipelineShown;
  our @ISA = ('PipelineHome');
  sub TO_JSON { return { 'shown' => JSON::PP::true() } }

  package PipelineEndless;
  our @ISA = ('PipelineHome');
  sub TO_JSON { return { 'more' => PipelineEndless->new } }

  package PipelineSet;
  our @ISA = ('PipelineHome');
  sub isa { return 'Set::Object' eq $_[1] || UNIVERSAL::isa(@_) }
  sub members { return @{ $_[0]{members} } }

  package PipelineReader;
  our @ISA = ('PipelineHome');
  sub read { $_[1] = shift(@{ $_[0]{left} }) // ''; return length $_[1] }

  package PipelineDay;
  our @ISA = ('PipelineHome');
  sub isa { return 'DateTime' eq $_[1] || UNIVERSAL::isa(@_) }
  sub ymd { return '2026-01-02' }
  sub hms { return '03:04:05' }
  sub nanosecond { return $_[0]{nanosecond} // 0 }
  sub offset { return $_[0]{offset} // 0 }
  sub time_zone { return $_[0] }
  sub is_floating { return $_[0]{floating} }

  package PipelineHeaders;
  our @ISA = ('PipelineHome');
  sub scan { my ($self, $each) = @_; $each->('x-a', $_) for @{ $self->{'x-a'} }; return }

  package PipelineParams;
  our @ISA = ('PipelineHome');
  sub as_hashref_mixed { return { %{ $_[0]{names} } } }
}

my $DAY = '2026-01-02T03:04:05+09:00';
sub day { return PipelineDay->new('offset' => 32400) }
sub midnight { return scalar(Time::Piece->strptime('2026-01-02', '%Y-%m-%d')) }
sub label { return PipelineLabel->new('text' => $_[0]) }
sub jsoned { return Voxgig::Struct::jsonify($_[0], { 'indent' => 0 }) }
sub coded { my ($err) = @_; return "$err->{code}: $err->{msg}" }

# A refusal of a value that has no text, and what an error says from there on.
sub no_text { my ($at, $kind) = @_; return qq(request_param_encode: the value of "$at" has no text ($kind)) }
sub refusal { my ($err) = @_; return ref $err ? coded($err) =~ s/: \K.*?(?=the value)//r : $err }

for my $case (
  [day(), $DAY], [PipelineDay->new('nanosecond' => 250_000_000), '2026-01-02T03:04:05.250Z'],
  [PipelineDay->new('floating' => 1), '2026-01-02T03:04:05'], [midnight(), '2026-01-02T00:00:00Z'],
  [JSON::PP::true(), Voxgig::Struct::JTRUE()], [\0, Voxgig::Struct::JFALSE()],
  [Math::BigInt->new(5), 5], [Math::BigFloat->new('1.5'), 1.5], [label('5 EUR'), '5 EUR'],
  [PipelineShown->new, { 'shown' => Voxgig::Struct::JTRUE() }], [PipelineSet->new('members' => ['b', 'a']), ['a', 'b']],
  [PipelineHome->new('since' => [day()]), { 'since' => [$DAY] }],
  (map { tie my %held, 'Tie::StdHash'; $held{at} = $_; [\%held, { 'at' => ref $_ ? $DAY : $_ }] } day(), 'noon'),
) {
  my ($given, $want) = @$case;
  is(jsoned(ProjectNameUtilities::plain({ 'deep' => [$given, undef] })), jsoned({ 'deep' => [$want, undef] }),
    'a call passes: ' . (ref $given) . ' is read as ' . jsoned($want));
}

{
  my $given = { 'n' => 1, 'b' => [{ 'c' => undef }], 'call' => sub { 1 }, 'stream' => \*STDIN, 'ref' => \'text',
    'reader' => PipelineReader->new, 'file' => ProjectNameBinary->bytes('hi') };
  is(ProjectNameUtilities::plain($given), $given, 'a call passes: a value that needs no change is the same reference');
  my $changed = ProjectNameUtilities::plain({ %$given, 'at' => day() });
  is_deeply([map { "$changed->{$_}" } sort keys %$given], [map { "$given->{$_}" } sort keys %$given],
    'a call passes: and so is each beside one that changes');
  is($changed->{at}, $DAY, 'a call passes: which goes out in its JSON form');

  my $own = { 'at' => day(), 'days' => [day()] };
  ProjectNameUtilities::plain($own);
  is_deeply([ref $own->{at}, ref $own->{days}[0]], [('PipelineDay') x 2],
    'a call passes: a hash and a list of the program keep what they hold');
}

for my $form ([{ 'due' => day() }, { 'id' => PipelineSet->new('members' => [1, 2]) }],
  [PipelineHome->new('due' => day()), PipelineHome->new('id' => [1, 2])]) {
  my $ctx = $utility->{make_context}->({ 'opname' => 'update', 'client' => $client, 'utility' => $utility,
    'reqdata' => $form->[0], 'reqmatch' => $form->[1] }, undef);
  is_deeply([$ctx->{reqdata}, $ctx->{reqmatch}], [{ 'due' => $DAY }, { 'id' => [1, 2] }],
    'a call passes: an operation reads the match and the data of a ' . ref($form->[0]) . ' so');
}

# The body a request goes out with, or the code and the text of its error.
sub passed_body {
  my ($body) = @_;
  my $ctx = make_ctx();
  $ctx->{spec} = spec_of('base' => 'http://h', 'path' => 'a', 'method' => 'POST', 'body' => $body);
  my ($fetchdef, $err) = $utility->{make_fetch_def}->($ctx);
  return defined $err ? coded($err) : $fetchdef->{body};
}

for my $case (
  [{ 'at' => day(), 'on' => [JSON::PP::true(), \0], 'big' => Math::BigInt->new('12345678901234567890123') },
    qq({"at":"$DAY","big":12345678901234567890123,"on":[true,false]})],
  [PipelineHome->new('none' => undef, 'street' => 's'), '{"none":null,"street":"s"}'],
  [PipelineHome->new, '{}'], [[], '[]'], [day(), qq("$DAY")], [midnight(), '"2026-01-02T00:00:00Z"'],
  [label('a=1'), 'a=1'], [Math::BigInt->new('12345678901234567890123'), '12345678901234567890123'], [5, '5'], [2.5, '2.5'],
  [JSON::PP::true(), 'true'], [0, '0'], [\0, 'false'], ['a=1', 'a=1'], ["\xff", "\xff"], ['', ''], [undef, undef],
) {
  my ($body, $want) = @$case;
  is(passed_body($body), $want, 'a call passes: the body ' . ($want // 'undef') . ' for ' . (ref $body || 'a scalar'));
}

{
  my @left = ('a', 'b');
  my $pieces = sub { return shift @left };
  is(passed_body($pieces), $pieces, 'a call passes: a body in pieces goes on');
  is(scalar @left, 2, 'a call passes: and unread');
  is(passed_record({ '$body' => $pieces }, 'raw'), 'ab', 'a call passes: an operation reads one whole');
  is(passed_record({ '$body' => PipelineReader->new('left' => ['a', 'b']) }, 'raw'), 'ab',
    'a call passes: and an object with a read method');
}

# The first of forty maps that each hold them all. Read once for each way to
# them, these would take days.
sub linked {
  my @maps = map { { 'id' => $_ } } 0 .. 39;
  $_->{near} = [@maps] for @maps;
  return $maps[0];
}

{
  my $around = {};
  $around->{self} = $around;
  my $linked = linked();
  my %named = map { (sprintf('m%02d', $_->{id}) => $_) } @{ linked()->{near} };
  my $file = ProjectNameBinary->bytes('hi');
  my $start = time;
  for my $case (
    [{ 'items' => [{ 'v' => \'text' }] }, 'of "items.0.v" has no JSON form (SCALAR)'],
    [{ 'call' => sub { 1 } }, 'of "call" has no JSON form (CODE)'],
    [{ 'n' => [1, Math::BigInt->bnan] }, 'of "n.1" has no JSON form (Math::BigInt)'],
    [{ 'word' => qr/a/ }, 'of "word" has no JSON form (Regexp)'],
    [$around, 'of "self" has no JSON form (a circular reference)'],
    [$linked, 'of "near.0" has no JSON form (a circular reference)'],
    [\%named, 'of "m00.near.0" has no JSON form (a circular reference)'],
    [{ 'list' => [$file] }, 'of "list.0" has no JSON form (BinarySource)'],
    [{ 'file' => \*STDIN }, 'of "file" has no JSON form (GLOB)'],
    [$file, 'has no JSON form (BinarySource)'],
  ) {
    my ($body, $said) = @$case;
    is(passed_body($body), "request_body_encode: request body: the value $said",
      "a call passes: a body is refused where the value $said");
  }
  like(passed_body({ 'v' => PipelineEndless->new }),
    qr/\Arequest_body_encode: .*"v\.more\.more\..*has no JSON form \(a circular reference\)\z/,
    'a call passes: a body is refused where an object gives a new one of its kind each time');
  is(ProjectNameUtilities::source_in($linked), undef, 'a call passes: values that hold each other hold no file source');
  cmp_ok(time - $start, '<', 5, 'a call passes: each of many values that hold each other is read once');
}

{
  my $body = bless \(my $held = 'text'), 'PipelineHome';
  my $said = 'request body: the value has no JSON form (PipelineHome)';
  is(passed_record({ '$body' => $body }, 'raw'), $body, 'a call passes: a whole body JSON has no form for goes on');
  my $given;
  my $sdk = askable('system' => { 'fetch' => sub { $given = $_[1]{body}; return (answered(), undef) } });
  my $args = { 'path' => 'x', 'method' => 'PUT', 'body' => $body };
  is($sdk->prepare($args)->{body}, $body, 'a call passes: prepare answers it');
  $sdk->direct($args);
  is($given, $body, 'a call passes: a supplied transport receives it');
  is(coded(askable('base' => 'http://127.0.0.1:1')->direct($args)->{err}), "request_body_encode: $said",
    'a call passes: the SDK\'s own transport refuses it');
  is((ProjectNameUtilities::request_body({ 'body' => { 'kind' => 'json' } }, $body))[1], $said,
    'a call passes: and so does a request whose body is declared JSON');
}

subtest 'a GraphQL argument is its text' => sub {
  my $ctx = make_ctx(opname => 'update');
  $ctx->{op} = ProjectNameOperation->new({ 'name' => 'update', 'entity' => 'x', 'input' => 'data' });
  $ctx->{point} = { 'method' => 'POST', 'args' => { 'params' => [{ 'name' => 'id' }] },
    'transform' => { 'req' => '`reqdata`', 'res' => '`body`' },
    'graphql' => { 'doc' => 'doc', 'vars' => [{ 'name' => 'noteId', 'from' => 'id' }, { 'name' => 'input', 'from' => '' }] } };
  $ctx->{reqdata} = ProjectNameUtilities::record({ 'id' => PipelineLabel->new('text' => 'a 1'), 'n' => 1 });
  is_deeply($utility->{graphql_body}->($ctx), { 'query' => 'doc', 'variables' => { 'noteId' => 'a 1', 'input' => { 'n' => 1 } } });
};

subtest 'a GraphQL variable is the call\'s, else the entity\'s own, and else it is left out' => sub {
  my $ctx = make_ctx(opname => 'update');
  $ctx->{op} = ProjectNameOperation->new({ 'name' => 'update', 'entity' => 'x', 'input' => 'data' });
  $ctx->{point} = { 'args' => { 'params' => [{ 'name' => 'id' }, { 'name' => 'after' }] }, 'graphql' => { 'doc' => 'doc',
    'vars' => [map { { 'name' => $_ || 'input', 'from' => $_ } } 'id', 'after', ''] } };
  ($ctx->{reqdata}, $ctx->{data}) = ({ 'title' => 'T' }, { 'id' => 'i1', 'title' => 'S' });
  is_deeply($utility->{graphql_body}->($ctx),
    { 'query' => 'doc', 'variables' => { 'id' => 'i1', 'input' => { 'title' => 'T' } } });
};

# What an operation sends for a record: the body, or the code and the text of its error.
sub passed_record {
  my ($data, $kind, $req, %field) = @_;
  my $ctx = make_ctx(opname => 'create');
  $ctx->{op} = ProjectNameOperation->new({ 'name' => 'create', 'entity' => 'x', 'input' => 'data' });
  $ctx->{point} = { 'method' => 'POST', 'parts' => ['x'],
    'body' => { 'kind' => $kind // 'json', 'field' => [],
      'fields' => [{ 'name' => 'file', 'binary' => Voxgig::Struct::JTRUE(), %field }, { 'name' => 'q', %field }] },
    'transform' => { 'req' => $req // '`reqdata`', 'res' => '`body`' } };
  $ctx->{reqdata} = ProjectNameUtilities::record($data);
  $ctx->{spec} = spec_of('base' => 'http://h', 'path' => 'x', 'method' => 'POST');
  my $body = $utility->{prepare_body}->($ctx);
  return coded($body) if is_sdk_error($body);
  $ctx->{spec}{body} = $body;
  my ($fetchdef, $err) = $utility->{make_fetch_def}->($ctx);
  return defined $err ? coded($err) : $fetchdef->{body};
}

for my $req ('`reqdata`', { 'home' => '`reqdata.home`', 'list' => '`reqdata.list`', 'on' => '`reqdata.on`' }) {
  my $how = ref $req ? 'shaped' : 'as it is';
  is(passed_record({ 'home' => PipelineHome->new('since' => day()), 'list' => [], 'on' => \1 }, 'json', $req),
    qq({"home":{"since":"$DAY"},"list":[],"on":true}), "a call passes: a record $how sends what an object holds");
  is(passed_record({ 'list' => [{ 'v' => \'text' }] }, 'json', $req),
    'request_body_encode: request body: the value of "list.0.v" has no JSON form (SCALAR)',
    "a call passes: a record $how refuses what has no JSON form");
}

SKIP: {
  skip 'a call passes: this SDK sends no form', 1 unless ref $utility->{codec}{form} eq 'CODE';
  is(passed_record({ 'at' => day(), 'cost' => label('5 EUR'), 'n' => Math::BigInt->new('12345678901234567890123'),
    'on' => \1 }, 'form') =~ s/\+/%20/gr,
    'at=2026-01-02T03%3A04%3A05%2B09%3A00&cost=5%20EUR&n=12345678901234567890123&on=true',
    'a call passes: a form field keeps a value\'s text');
}

subtest 'a call passes: a form field takes a list or a map as JSON text, and refuses what has no form' => sub {
  plan skip_all => 'this SDK sends no form' unless ref $utility->{codec}{form} eq 'CODE';
  my $around = {};
  $around->{self} = $around;
  for my $name (qw(v file)) {
    my $texts = join '&', map { "$name=" . ProjectNameUtilities::form_escape($_) } '{"a":["5 EUR"]}', '["a",2]', 'b';
    is(passed_record({ $name => [{ 'a' => [label('5 EUR')] }, ['a', 2], 'b'] }, 'form'), $texts, "$name takes them");
    for my $case ([[1, \'text'], '.1', 'SCALAR'], [qr/a/, '', 'Regexp'], [$around, '.self', 'a circular reference'],
      [[[$around]], '.0.0.self', 'a circular reference'], [{ 'call' => sub { 1 } }, '.call', 'CODE']) {
      my ($val, $at, $kind) = @$case;
      is(passed_record({ $name => $val }, 'form'),
        "request_body_encode: request body: the value of \"$name$at\" has no JSON form ($kind)", "$name$at is refused");
    }
  }
  like(passed_record({ 'file' => sub { 1 } }, 'form'), qr/\Abinary_source_refused: /, 'a stream is no form\'s');
};

subtest 'a call passes: a file of a multipart body is taken or refused as a whole body is' => sub {
  plan skip_all => 'this SDK sends no multipart' unless ref $utility->{codec}{multipart} eq 'CODE';
  my $parts = sub {
    my $sent = passed_record({ 'file' => $_[0] }, 'multipart');
    return $sent unless $sent =~ /\A--/;
    my @parts = split /\r\n--/, $sent;
    return [map { (split /\r\n\r\n/, $_, 2)[1] } @parts[0 .. $#parts - 1]];
  };
  my $file = ProjectNameBinary->bytes('hi');
  for my $case (['hi', 'hi'], ["\xff", "\xff"], [$file, 'hi'], [7, '7'], [2.5, '2.5'], [JSON::PP::true(), 'true'],
    [Math::BigInt->new('12345678901234567890123'), '12345678901234567890123'], [label('hi'), 'hi'],
    [{ 'a' => [1] }, '{"a":[1]}'], [PipelineShown->new, '{"shown":true}'], [['a', undef, 2], 'a', '2']) {
    my ($val, @want) = @$case;
    is_deeply($parts->($val), \@want, "it takes $want[0]");
  }
  for my $case (\*STDIN, PipelineReader->new('left' => ['a']), sub { undef }, ['a', sub { undef }]) {
    is($parts->($case), 'binary_feature_inactive: The multipart field "file" holds a stream, which needs the '
      . 'binary feature: pass bytes or a source.', 'a ' . (ref $case) . ' is a stream');
  }
  for my $case ([qr/a/, '', 'Regexp'], [\'a', '', 'SCALAR'], [Math::BigInt->bnan, '', 'Math::BigInt'],
    [['a', qr/a/], '.1', 'Regexp'], [{ 'of' => \*STDIN }, '.of', 'GLOB']) {
    my ($val, $at, $kind) = @$case;
    is($parts->($val), "request_body_encode: request body: the value of \"file$at\" has no JSON form ($kind)",
      "file$at is refused, a $kind");
  }
  is(passed_record({ 'v' => \*STDIN }, 'multipart'),
    'request_body_encode: request body: the value of "v" has no JSON form (GLOB)', 'a field that is no file takes no stream');
};

SKIP: {
  my $ran = sub {
    my ($ent, $op, %given) = @_;
    my $sdk = $ent->{_client};
    my $ctx = $sdk->get_utility->{make_context}->({ 'opname' => $op, 'client' => $sdk, 'utility' => $sdk->get_utility,
      'entity' => $ent, %given }, undef);
    $ctx->{op} = ProjectNameOperation->new({ 'name' => $op, 'entity' => $ent->get_name, 'input' => 'data' });
    my ($res, $err) = $sdk->get_root_ctx->{utility}{fetcher}->($ctx, '', {});
    return coded($err) if defined $err;
    my $record = $res->{json}->();
    # The mock answers the key under the API's own name for it as well.
    return { map { ($_ => $record->{$_}) } grep { $_ eq 'id' || $record->{$_} ne $record->{id} } keys %$record };
  };
  my $first = an_entity(ProjectNameSDK->test);
  skip 'a call passes: this SDK has no entity', 4 unless defined $first;
  my $seed = { 'e1' => { 'at' => day(), 'from' => midnight(), 'home' => PipelineHome->new('on' => \0), 'tags' => [label('t')] } };
  my $ent = an_entity(ProjectNameSDK->test({ 'entity' => { $first->get_name => $seed } }));
  is_deeply($ran->($ent, 'load', 'reqmatch' => { 'id' => 'e1' }), { 'id' => 'e1', 'at' => $DAY, 'from' => '2026-01-02T00:00:00Z',
    'home' => { 'on' => Voxgig::Struct::JFALSE() }, 'tags' => ['t'] }, 'a call passes: test mode seeds a record so');
  is_deeply($ran->($ent, 'create', 'reqdata' => { 'id' => 'e2', 'at' => day() }), { 'id' => 'e2', 'at' => $DAY },
    'a call passes: and keeps the one of a create');
  my %mock = ('active' => JSON::PP::true(), 'entity' => { $first->get_name => $seed });
  for my $form (['map', { 'test' => { %mock } }], ['list', [{ 'name' => 'test', %mock }]]) {
    my $sdk = ProjectNameSDK->new(ProjectNameTestRunner::at_path({ 'feature' => $form->[1] }));
    is(jsoned($ran->(an_entity($sdk), 'load', 'reqmatch' => { 'id' => 'e1' })->{at}), qq("$DAY"),
      "a call passes: and so where the features are a $form->[0]");
  }
}

SKIP: {
  my $ent = an_entity(ProjectNameSDK->test);
  skip 'a call passes: this SDK has no entity', 2 unless defined $ent;
  $ent->data_set(PipelineHome->new('id' => 'e1', 'at' => day()));
  my $record = { 'id' => 'e1', 'at' => $DAY };
  is_deeply(Voxgig::Struct::parse_json(passed_body($ent)), $record, 'a call passes: an entity goes out as its data');
  is_deeply(Voxgig::Struct::parse_json(passed_record({ 'held' => $ent, 'list' => [$ent] })),
    { 'held' => $record, 'list' => [$record] }, 'a call passes: and so does one inside a record');
}

sub answered { return { 'status' => 200, 'statusText' => 'OK', 'headers' => {}, 'body' => '{}', 'json' => sub { {} } } }

sub askable {
  my (%options) = @_;
  return ProjectNameSDK->new(ProjectNameTestRunner::at_path({ 'base' => 'http://direct.test',
    'auth' => { 'active' => 0 }, 'feature' => { 'cache' => { 'active' => 0 } }, %options }));
}

# What a direct call sends: its method, URL and x-a header, or its error's code.
my ($ASKING, $ASKED);
sub asked {
  my ($args, %options) = @_;
  my %seam = ('system' => { 'fetch' => sub {
    my ($url, $init) = @_;
    my %head = map { (lc $_ => $init->{headers}{$_}) } keys %{ $init->{headers} };
    $ASKED = [$init->{method}, $url, $head{'x-a'}];
    return (answered(), undef);
  } });
  my $sdk = %options ? askable(%seam, %options) : ($ASKING //= askable(%seam));
  my $res = $sdk->direct(@$args);
  return defined $res->{err} ? $res->{err}{code} : $ASKED;
}

# A text outside ASCII goes out as the bytes of its UTF-8, however Perl holds it.
{
  my $euro = "caf\x{e9}\x{20ac}";
  utf8::encode(my $bytes = $euro);
  for my $form (['characters', $euro, 'caf%C3%A9%E2%82%AC'], ['bytes', $bytes, 'caf%C3%A9%E2%82%AC'],
    ['one byte a character', "caf\xe9", 'caf%C3%A9']) {
    my ($name, $text, $sent) = @$form;
    like(asked([{ 'path' => 'x/{id}', 'params' => { 'id' => $text }, 'query' => { $text => $text } }])->[1],
      qr{/x/\Q$sent?$sent=$sent\E\z}, "a URL holds a text's UTF-8, given as $name");
  }
}

{
  my $wanted = asked([{ 'path' => 'x/{id}', 'method' => 'POST', 'headers' => { 'x-a' => 'one' },
    'query' => { 'q' => [1, 2] }, 'params' => { 'id' => 7 } }]);
  like(join(' ', @$wanted), qr{\APOST \S+x/7\?q=1&q=2 one\z}, 'a call passes: hashes hold the names of a direct call');
  my @forms = (
    ['objects', PipelineHome->new('x-a' => 'one'), PipelineHome->new('q' => [1, 2]), PipelineHome->new('id' => 7)],
    ['lists', ['x-a' => 'one'], ['q' => 1, 'q' => 2], ['id' => 7]],
    ['lists of pairs', [['x-a', label('one')]], [['q', 1], ['q', 2]], [['id', '7']]],
    ['the objects of a web library', PipelineHeaders->new('x-a' => ['one']),
      PipelineParams->new('names' => { 'q' => [1, 2] }), { 'id' => Math::BigInt->new(7) }],
    ['a query as text', { 'x-a' => 'one' }, 'q=1&q=2', { 'id' => 7 }],
    ['a query after its mark', { 'x-a' => 'one' }, '?q=1&q=2', { 'id' => 7 }],
  );
  for my $form (@forms) {
    my ($name, $headers, $query, $params) = @$form;
    my %args = ('path' => label('x/{id}'), 'method' => label('post'), 'query' => $query, 'params' => $params);
    my %given = ('a hash' => [{ %args, 'headers' => $headers }], 'a list' => [%args, 'headers' => $headers],
      'an object' => [PipelineHome->new(%args, 'headers' => $headers)],
      'the control' => [{ %args, 'ctrl' => { 'headers' => $headers } }]);
    is_deeply(asked($given{$_}), $wanted, "a call passes: $name hold them too, given in $_") for sort keys %given;
  }
}

{
  my $none = asked([]);
  my %null = map { ($_ => undef) } qw(path method headers query params body ctrl);
  is_deeply([asked([undef]), asked([\%null])], [$none, $none],
    'a call passes: a direct call reads a null argument as one not given');
  like(asked([{ 'path' => 'x?z=0#end', 'query' => 'q=1' }])->[1], qr/x\?z=0&q=1#end\z/,
    'a call passes: a query given as text follows the one in the path');
}

# A double holds 2**53 and the number after it as one.
for ([12345678.9, '12345678.9'], [0.0005, '0.0005'], [0.00005, '0.00005'], [0.000001, '0.000001'],
  [0.0000005, '5e-7'], [-0.0000000015, '-1.5e-9'], [1767225600.123456, '1767225600.123456'],
  [0.1 + 0.2, '0.30000000000000004'], [2.0, '2'], [0 * -1.5, '0'], [1e20, '100000000000000000000'],
  [123456789012345683968.0, '123456789012345680000'], [1e21, '1e+21'], [1.5e300, '1.5e+300'],
  [9007199254740993, '9007199254740993'], [Math::BigInt->new(10)->bpow(30), '1' . '0' x 30],
  [Math::BigFloat->new('0.00005'), '0.00005'], [Math::BigFloat->new('1E+3'), '1000']) {
  my ($given, $text) = @$_;
  my $sent = $text =~ s/\+/%2B/r;
  my $out = asked([{ 'path' => 'x/{id}', 'params' => { 'id' => $given }, 'query' => { 'q' => [$given, 1] },
    'headers' => { 'x-a' => $given } }]);
  my $ctx = make_ctx();
  $ctx->{reqmatch} = { 'sid' => $given };
  $ctx->{point} = { 'args' => { 'cookie' => [{ 'name' => 'sid', 'orig' => 'sid', 'kind' => 'cookie' }] } };
  is_deeply([$out->[1] =~ s{.*/x/}{}r, $out->[2], $utility->{prepare_headers}->($ctx)->{cookie}, ProjectNameUtilities::item_text($given)],
    ["$sent?q=$sent&q=1", $text, "sid=$sent", $text], "a call passes: $text goes out as JavaScript writes it");
}

{
  my $ctx = { 'cleancfg' => ProjectNameCleanSupport::make_config({ 'keys' => ['apikey'] }) };
  ProjectNameCleanSupport::add_sensitive($ctx, { 'apikey' => 0.00005 });
  is($utility->{clean}->($ctx, 'q=0.00005'), 'q=[redacted]',
    'a call passes: a number that is a credential is a secret in the text it goes out in');
}

{
  my $query = { 'm' => { 'a' => 1, 'b' => undef }, 'q' => ['a', undef, 'b'], 'z' => undef };
  like(asked([{ 'path' => 'x', 'query' => $query }])->[1], qr/x\?a=1&b=&q=a&q=&q=b\z/,
    'a call passes: a null in a list or a map of the query goes out empty, and a null alone is not sent');
}

for my $case (
  [['a', 'b c'], 'a,b%20c'], [[\1, undef, 2.5], 'true,2.5'], ['a,b', 'a%2Cb'],
  [{ 'r' => 1, 'g' => JSON::PP::true(), 'n' => undef }, 'g,true,r,1'], [9007199254740993, '9007199254740993'],
  [Math::BigInt->new('12345678901234567890123'), '12345678901234567890123'], [label('a/b'), 'a%2Fb'],
  [[], undef], [[undef], undef], [{}, undef], [undef, undef],
) {
  my ($id, $route) = @$case;
  my $sent = asked([{ 'path' => 'x/{id}', 'params' => { 'id' => $id } }]);
  is(ref $sent ? $sent->[1] =~ s{.*/x/}{}r : $sent, $route // 'url_param_missing',
    'a call passes: a path takes ' . ($route // 'no value from ' . jsoned($id)));
}

for my $case (
  [5, '5'], [2.5, '2.5'], [JSON::PP::false(), 'false'], [['a', 1, undef], 'a,1'], [{ 'b' => 2, 'a' => 1 }, 'a,1,b,2'],
  [day(), $DAY], [label('5 EUR'), '5 EUR'], [undef, undef],
) {
  my ($given, $text) = @$case;
  is(asked([{ 'path' => 'x', 'headers' => { 'x-a' => $given } }])->[2], $text,
    'a call passes: a header goes out as ' . ($text // 'nothing'));
}

{
  my $ctx = $utility->{make_context}->({ 'opname' => 'load', 'client' => $client, 'utility' => $utility,
    'ctrl' => { 'headers' => PipelineHome->new('Cookie' => ['a=1', 'b=2']) }, 'reqmatch' => { 'tags' => ['a', 'b'] },
    'point' => { 'args' => { 'header' => [{ 'name' => 'tags', 'orig' => 'X-Tags', 'kind' => 'header' }] } } }, undef);
  my $headers = $utility->{prepare_headers}->($ctx);
  is_deeply([@{$headers}{qw(Cookie x-tags)}], ['a=1; b=2', 'a,b'],
    'a call passes: a list of cookies and one of a declared header go out as text');
}

for my $case (
  ['a b', 'sid=a%20b'], [day(), 'sid=2026-01-02T03%3A04%3A05%2B09%3A00'],
  [[1, undef, label('5 EUR')], 'sid=1; sid=; sid=5%20EUR'],
  [PipelineHome->new('b' => 2.5, 'a' => JSON::PP::true()), 'a=true; b=2.5'], [[], undef], [undef, undef],
) {
  my ($given, $text) = @$case;
  my $ctx = $utility->{make_context}->({ 'opname' => 'load', 'client' => $client, 'utility' => $utility,
    'point' => { 'args' => { 'cookie' => [{ 'name' => 'sid', 'orig' => 'sid', 'kind' => 'cookie' }] } } }, undef);
  $ctx->{reqmatch} = { 'sid' => $given };
  is($utility->{prepare_headers}->($ctx)->{cookie}, $text,
    'a call passes: a cookie argument, of a hook as well, goes out as ' . ($text // 'nothing'));
}

# What a hook left is still in the types it chose.
{
  my @arrived;
  no warnings qw(once redefine);
  local *ProjectNameHTTP::request = sub {
    push @arrived, $_[3];
    return { 'status' => 200, 'success' => 1, 'reason' => 'OK', 'headers' => {}, 'content' => '{}' };
  };
  my $sdk = askable();
  my $ctx = $sdk->get_utility->{make_context}->({ 'opname' => 'load', 'client' => $sdk,
    'utility' => $sdk->get_utility }, $sdk->get_root_ctx);
  my (undef, $err) = $sdk->get_root_ctx->{utility}{fetcher}->($ctx, 'http://h/x', { 'method' => 'POST',
    'body' => PipelineReader->new('left' => ['a', "\x{263a}"]),
    'headers' => { 'x-a' => ['a', 1], 'x-b' => \1, 'x-c' => undef } });
  is(defined $err ? "$err" : undef, undef, 'a call passes: the SDK\'s own transport takes what a hook left');
  is_deeply([$arrived[0]{content}, map { $arrived[0]{headers}{$_} } qw(x-a x-b x-c)], ["a\xe2\x98\xba", 'a,1', 'true', undef],
    'a call passes: it writes a header as text and reads a body in pieces whole');

  utf8::upgrade(my $marked = "caf\xe9");
  for my $form (['characters', $marked], ['bytes', "caf\xc3\xa9"], ['one byte a character', "caf\xe9"]) {
    my ($name, $text) = @$form;
    @arrived = ();
    askable()->direct({ 'path' => 'x', 'method' => 'POST', 'body' => { 'name' => $text } });
    is($arrived[0]{content}, qq({"name":"caf\xc3\xa9"}), "a JSON body holds a text's UTF-8, given as $name");
  }
}

for my $case (
  [1, 'takes a map of arguments, got number'], ['path', 'takes a map of arguments, got string'],
  [['path', 'x'], 'takes a map of arguments, got ARRAY'],
  (map { [{ 'headers' => $_->[0] }, qq("headers" takes names with their values, got $_->[1])] } ['X-A: 1', 'string'],
    [\'X-A', 'SCALAR'], [['X-A'], 'ARRAY'], [[['X-A', 1, 2]], 'ARRAY'], [PipelineReader->new, 'PipelineReader']),
  [{ 'query' => 5 }, '"query" takes names with their values, got number'],
  [{ 'params' => 'id' }, '"params" takes names with their values, got string'],
) {
  my ($args, $said) = @$case;
  $ASKED = undef;
  is(coded($ASKING->direct($args)->{err}), "request_args_invalid: raw request: $said", "a call passes: a raw request $said");
  is($ASKED, undef, 'a call passes: and is not sent');
  eval { $ASKING->prepare($args) };
  is(coded($@), "request_args_invalid: raw request: $said", 'a call passes: and so does prepare');
}

# The cookie header of a call that gives one cookie argument.
sub cookie_of {
  my ($name, $given) = @_;
  my $ctx = $utility->{make_context}->({ 'opname' => 'load', 'client' => $client, 'utility' => $utility,
    'point' => { 'args' => { 'cookie' => [{ 'name' => $name, 'orig' => $name, 'kind' => 'cookie' }] } } }, undef);
  $ctx->{reqmatch} = { $name => $given };
  return $utility->{prepare_headers}->($ctx)->{cookie};
}

# Perl's own text for these is Inf and NaN.
for my $case ([9**9**9, 'Infinity'], [-9**9**9, '-Infinity'], [9**9**9 - 9**9**9, 'NaN'], ['Inf', 'Inf']) {
  my ($given, $text) = @$case;
  my $out = asked([{ 'path' => 'x/{id}', 'params' => { 'id' => $given }, 'query' => { 'q' => [$given, 1] },
    'headers' => { 'x-a' => $given } }]);
  is_deeply([$out->[1] =~ s{.*/x/}{}r, $out->[2], cookie_of('sid', $given)], ["$text?q=$text&q=1", $text, "sid=$text"],
    "a call passes: $text goes out as JavaScript writes it");
}

# What has no text, with where in it that is and what the error calls it.
sub without_text {
  my ($ring, $listed, $source) = ({ 'n' => 1 }, [1], ProjectNameBinary->bytes('hi'));
  $ring->{self} = $ring;
  push @$listed, $listed;
  return ([sub { 1 }, '', 'CODE'], [\'text', '', 'SCALAR'], [qr/a/, '', 'Regexp'], [\*STDIN, '', 'GLOB'],
    [(bless \(my $held = 'text'), 'PipelineHome'), '', 'PipelineHome'], [Math::BigInt->bnan, '', 'Math::BigInt'],
    [$ring, '.self', 'a circular reference'], [$listed, '.1', 'a circular reference'], [[1, sub { 1 }], '.1', 'CODE'],
    [{ 'a' => qr/a/ }, '.a', 'Regexp'], [[$ring], '.0.self', 'a circular reference'],
    [{ 'a' => [{ 'b' => \'text' }] }, '.a.0.b', 'SCALAR'], [$source, '', 'BinarySource'],
    [[PipelineHome->new('k' => $source)], '.0.k', 'BinarySource']);
}

for my $case (without_text()) {
  my ($val, $at, $kind) = @$case;
  $ASKED = undef;
  for my $args ({ 'path' => 'x/{v}', 'params' => { 'v' => $val } }, { 'path' => 'x', 'query' => { 'q' => 1, 'v' => $val } },
    { 'path' => 'x', 'headers' => { 'v' => $val } }, { 'path' => 'x', 'ctrl' => { 'headers' => { 'v' => $val } } }) {
    my $where = join ' and ', grep { 'path' ne $_ } sort keys %$args;
    my $res = $ASKING->direct($args);
    is_deeply([$res->{ok}, refusal($res->{err})], [0, no_text("v$at", $kind)],
      "a call passes: a raw request refuses v$at, a $kind, in its $where");
    eval { $ASKING->prepare($args) };
    is(refusal($@), no_text("v$at", $kind), 'a call passes: and so does prepare');
  }
  is($ASKED, undef, 'a call passes: and nothing is sent');
}

{
  my $held = qq({"d":"$DAY","n":null,"t":"a\\"b, c"});
  for my $case (
    [{ 'a' => { 'b' => 1 } }, ['a', '{"b":1}'], [['a', '{"b":1}']]],
    [[{ 'a' => 1 }, 2], ['{"a":1}', '2'], [['q', '{"a":1}'], ['q', '2']]],
    [[[1, 2], PipelineSet->new('members' => [3])], ['[1,2]', '[3]'], [['q', '[1,2]'], ['q', '[3]']]],
    [{ 'a' => [1, 2.5] }, ['a', '[1,2.5]'], [['a', '[1,2.5]']]],
    [[[], {}], ['[]', '{}'], [['q', '[]'], ['q', '{}']]],
    [[{ 't' => 'a"b, c', 'n' => undef, 'd' => day() }], [$held], [['q', $held]]],
    [PipelineHome->new('a' => [{ 'n' => label('5 EUR') }]), ['a', '[{"n":"5 EUR"}]'], [['a', '[{"n":"5 EUR"}]']]],
    [[label('5 EUR'), 2], ['5 EUR', '2'], [['q', '5 EUR'], ['q', '2']]],
    [{ 'a' => label('5 EUR') }, ['a', '5 EUR'], [['a', '5 EUR']]],
  ) {
    my ($given, $items, $query) = @$case;
    my $pairs = join '&', map { "$_->[0]=" . ProjectNameHelpers::escurl($_->[1]) } @$query;
    my $out = asked([{ 'path' => 'x/{id}', 'params' => { 'id' => $given }, 'query' => { 'q' => $given },
      'headers' => { 'x-a' => $given } }]);
    is_deeply([$out->[1] =~ s{.*/x/}{}r, $out->[2], cookie_of('q', $given)],
      [join(',', map { ProjectNameHelpers::escurl($_) } @$items) . "?$pairs", join(',', @$items), $pairs =~ s/&/; /gr],
      'a call passes: a list or a map inside another goes out as its JSON text: ' . join(',', @$items));
  }
}

{
  # The query of a request whose one argument is declared so, or the refusal.
  my $query = sub {
    my ($val, %arg) = @_;
    my $ctx = make_ctx();
    $ctx->{point} = { 'args' => { 'query' => [{ 'name' => 'q', 'orig' => 'q', %arg }] } };
    $ctx->{spec} = spec_of('base' => 'http://h', 'path' => 'a', 'query' => { 'q' => $val });
    my ($fetchdef, $err) = $utility->{make_fetch_def}->($ctx);
    return defined $err ? refusal($err) : $fetchdef->{url} =~ s/\A[^?]*\?//r;
  };
  my ($one, $two) = map { ProjectNameHelpers::escurl($_) } '{"b":1}', '[1,2]';
  my $given = { 'a' => { 'b' => 1 }, 'c' => [1, 2] };
  my %plain = ('explode' => Voxgig::Struct::JFALSE());
  for my $case ([[500, 1000], '500,1000'], [PipelineSet->new('members' => ['Brand', 'a, b']), 'Brand,a, b'],
    [[1, undef, JSON::PP::true()], '1,true'], [[label('5 EUR'), day()], "5 EUR,$DAY"], [undef, '']) {
    my ($val, $text) = @$case;
    is($query->({ 'a' => $val, 'z' => 1 }, 'style' => 'deepObject'),
      'q%5Ba%5D=' . ProjectNameHelpers::escurl($text) . '&q%5Bz%5D=1', "a call passes: under deepObject, $text");
  }
  is($query->({ 'a' => $_, 'z' => 1 }, 'style' => 'deepObject'), 'q%5Bz%5D=1',
    'a call passes: a list without an item is not sent under deepObject') for [], [undef];
  is($query->({ 'a' => [1, sub { 1 }] }, 'style' => 'deepObject'), no_text('q.a.1', 'CODE'),
    'a call passes: an item without a text is refused under deepObject');

  # A value, the pairs that a form and a multipart body send for it, and a query's where they differ.
  for my $case (['x y', 'q=x y'], [{ 'b' => 1, 'c d' => 'x y' }, 'q[b]=1&q[c d]=x y'],
    [{ 'b' => { 'd' => { 'e' => JSON::PP::true() }, 'c' => 2 } }, 'q[b][c]=2&q[b][d][e]=true'],
    [['x y', 2, JSON::PP::true()], 'q[]=x y&q[]=2&q[]=true'],
    [[{ 'b' => 'p', 'c' => 2 }, { 'b' => 'r' }], 'q[0][b]=p&q[0][c]=2&q[1][b]=r'],
    [[1, { 'b' => 2 }, 'c'], 'q[0]=1&q[1][b]=2&q[2]=c'],
    [[[1, 2], PipelineSet->new('members' => [3])], 'q[0][]=1&q[0][]=2&q[1][]=3'],
    [{ 'b' => [1, 'x y'] }, 'q[b][]=1&q[b][]=x y', 'q[b]=1,x y'],
    [{ 'b' => { 'c' => [1, 2] } }, 'q[b][c][]=1&q[b][c][]=2'],
    [{ 'b' => [{ 'c' => 1, 'd' => [2, 3] }, 4] }, 'q[b][0][c]=1&q[b][0][d][]=2&q[b][0][d][]=3&q[b][1]=4'],
    [{ 'b' => [[1], 2] }, 'q[b][0][]=1&q[b][1]=2'], [[undef, 1], 'q[]=1'],
    [[undef, { 'b' => 1, 'c' => undef }], 'q[1][b]=1'],
    [{ 'b' => undef, 'c' => { 'd' => undef }, 'e' => [undef] }, '', 'q[b]='], [{}, ''], [[], ''],
    [{ 'b' => {}, 'c' => [], 'd' => [{}] }, ''], [{ 'b' => '', 'c' => [''] }, 'q[b]=&q[c][]=', 'q[b]=&q[c]='],
    [{ 'b' => day(), 'c' => [{ 'd' => 2 ** 53 }] }, "q[b]=$DAY&q[c][0][d]=9007199254740992"],
    [{ 'b' => label('5 EUR'), 'c' => [{ 'd' => PipelineHome->new('e' => 1) }] }, 'q[b]=5 EUR&q[c][0][d][e]=1']) {
    my ($val, $sent, $asked) = @$case;
    $asked //= $sent;
    my $pairs = sub { my ($esc, $text) = @_; return $text =~ s/([^=&]+)/$esc->($1)/ger };
    is($query->($val, 'style' => 'deepObject', @$_), $pairs->(\&ProjectNameHelpers::escurl, $asked) || 'http://h/a',
      "a call passes: under deepObject a query is $asked") for [], [%plain];
    is(passed_record({ 'q' => $val }, 'form', undef, 'style' => 'deepObject'),
      $pairs->(\&ProjectNameUtilities::form_escape, $sent), "a call passes: and a form is $sent")
      if ref $utility->{codec}{form} eq 'CODE';
    next unless ref $utility->{codec}{multipart} eq 'CODE';
    my $body = passed_record({ 'q' => $val }, 'multipart', undef, 'style' => 'deepObject');
    my ($edge) = $body =~ /\A(--.*?)(?:--)?\r\n/;
    is($body, join('', map { my ($name, $part) = split /=/, $_, 2;
      "$edge\r\nContent-Disposition: form-data; name=\"$name\"\r\n\r\n$part\r\n" } split /&/, $sent) . "$edge--\r\n",
      "a call passes: and a multipart body is $sent, each a part");
  }
  is($query->({ 'a' => [{ 'b' => sub { 1 } }] }, 'style' => 'deepObject'), no_text('q.a.0.b', 'CODE'),
    'a call passes: a value in brackets without a text is refused with its place');
  for my $kind (grep { ref $utility->{codec}{$_} eq 'CODE' } qw(form multipart)) {
    for my $case ([{ 'q' => [{ 'b' => \'x' }] }, 'q.0.b', 'SCALAR'],
      [{ 'file' => { 'b' => ProjectNameBinary->bytes('x') } }, 'file.b', 'BinarySource']) {
      my ($data, $at, $what) = @$case;
      is(passed_record($data, $kind, undef, 'style' => 'deepObject'),
        "request_body_encode: request body: the value of \"$at\" has no JSON form ($what)", "$at is refused in a $kind");
    }
  }
  is($query->($given, 'style' => 'form', %plain), "q=a,$one,c,$two", 'a call passes: so under form, not exploded');
  is($query->($given), "a=$one&c=$two", 'a call passes: so with no style declared');
  for my $case (['form', ','], ['spaceDelimited', '%20'], ['pipeDelimited', '%7C'], ['tabDelimited', '%09']) {
    my ($style, $between) = @$case;
    is($query->([{ 'b' => 1 }, [1, 2], 3], 'style' => $style, %plain), 'q=' . join($between, $one, $two, 3),
      "a call passes: so a list under $style");
  }
}

for my $no (JSON::PP::false(), Voxgig::Struct::JFALSE(), 0) {
  my $sdk = eval { ProjectNameSDK->new(ProjectNameTestRunner::at_path({ 'base' => 'http://h', 'auth' => { 'active' => $no },
    'feature' => { 'cache' => { 'active' => $no } } })) };
  is($@ || jsoned(ProjectNameTestRunner::walk($sdk->options, ProjectNameTestRunner::path_of('feature.cache.active'))),
    'false', 'a call passes: an option takes a ' . (ref $no || 'number') . ' as false');
}

SKIP: {
  skip 'a call passes: this SDK settles an option of names itself', 5
    if grep { !$ProjectNameOption::OPTION{$_}{active} } qw(headers params);
  my $wanted = asked([{ 'path' => 'x/{id}' }], 'headers' => { 'x-a' => 'one' }, 'params' => { 'id' => 7 });
  like(join(' ', @$wanted), qr{x/7 one\z}, 'a call passes: hashes hold the names of an option');
  for my $form ([PipelineHome->new('x-a' => 'one'), ['id' => 7]], [['x-a' => 'one'], PipelineHome->new('id' => 7)],
    [PipelineHeaders->new('x-a' => ['one']), [['id', label(7)]]]) {
    is_deeply(asked([{ 'path' => 'x/{id}' }], 'headers' => $form->[0], 'params' => $form->[1]), $wanted,
      'a call passes: an option takes them from a ' . join(' and a ', map { ref } @$form));
  }
  my $sdk = ProjectNameSDK->test({}, ProjectNameTestRunner::at_path({ 'params' => ['id' => midnight()] }));
  like($sdk->prepare({ 'path' => 'x/{id}' })->{url}, qr{x/2026-01-02T00%3A00%3A00Z\z}, 'a call passes: and so in test mode');
}


# === prepare_body ===

# The point is what the generated config holds for an update whose definition
# declares no body.
sub undeclared_body_spec {
  my ($data, $call) = @_;
  my $ctx = make_ctx(opname => 'update');
  $ctx->{op} = ProjectNameOperation->new({ 'name' => 'update', 'entity' => 'x', 'input' => 'data' });
  $ctx->{point} = {
    'method' => 'PUT', 'parts' => ['thing', '{id}', 'seen'], 'params' => ['id'],
    'args' => {
      'params' => [{ 'name' => 'id', 'orig' => 'id', 'kind' => 'param' }],
      'header' => [{ 'name' => 'trace', 'orig' => 'X-Trace', 'kind' => 'header' }],
      'query' => [{ 'name' => 'full', 'orig' => 'full', 'kind' => 'query' }],
      'path' => [{ 'name' => 'id' }],
    },
    'transform' => { 'req' => '`reqdata`', 'res' => '`body`' },
    'body' => { 'kind' => 'none' },
  };
  $ctx->{reqdata} = $data;
  $ctx->{ctrl}{headers} = $call;
  $ctx->{spec} = spec_of('base' => 'http://h', 'path' => 'a', 'method' => 'PUT',
    'headers' => { %{ $call || { 'content-type' => 'application/json' } } });
  $ctx->{spec}{params} = $utility->{prepare_params}->($ctx);
  $ctx->{spec}{body} = $utility->{prepare_body}->($ctx);
  my (undef, $err) = $utility->{make_fetch_def}->($ctx);
  die $err if $err;
  return $ctx->{spec};
}

{
  my $spec = undeclared_body_spec({ 'id' => 't1', 'trace' => 'a1', 'full' => 1 });
  ok(!defined $spec->{body}, 'an operation that declares no body sends its arguments without one');
  is_deeply($spec->{headers}, {}, 'and no content type for one');
  is_deeply($spec->{params}, { 'id' => 't1' }, 'its path is filled all the same');
}

{
  my $spec = undeclared_body_spec({ 'id' => 't1' }, { 'Content-Type' => 'text/plain' });
  ok(!defined $spec->{body}, 'a call that passes a content type sends no body for it');
  is_deeply($spec->{headers}, { 'Content-Type' => 'text/plain' },
    'without a body, the content type a call passes itself stays');
}

{
  my $spec = undeclared_body_spec({ 'id' => 't1', 'trace' => 'a1', 'note' => 'n' });
  is_deeply($spec->{body}, { 'note' => 'n' }, 'a name beyond the arguments is sent as the body');
  is_deeply($spec->{headers}, { 'content-type' => 'application/json' }, 'with the client\'s content type');
}


# === make_fetch_def ===

# The headers a request goes out with: the call's own, or else the client's.
sub sent_headers {
  my ($method, $body, $call) = @_;
  my $ctx = make_ctx();
  $ctx->{ctrl}{headers} = $call;
  $ctx->{spec} = spec_of('method' => $method, 'base' => 'http://h', 'path' => 'a', 'body' => $body,
    'headers' => { %{ $call || { 'content-type' => 'application/json' } } });
  my ($fetchdef, $err) = $utility->{make_fetch_def}->($ctx);
  die $err if $err;
  return $fetchdef->{headers};
}

{
  my $client = { 'content-type' => 'application/json' };
  my $own = { 'Content-Type' => 'text/plain' };
  is_deeply(sent_headers($_), {}, "a $_ without a body states no content type") for qw(POST PUT PATCH DELETE);
  is_deeply(sent_headers('DELETE', undef, $own), $own,
    'a DELETE without a body keeps the content type its call passes');
  is_deeply(sent_headers('DELETE', { 'x' => 1 }), $client, 'a DELETE with a body keeps that of the client');
  is_deeply(sent_headers($_), $client, "and so does a $_ without one") for qw(GET HEAD);
}


# === make_response ===

{
  my $ctx = make_ctx();
  $ctx->{spec} = undef;
  $ctx->{response} = resp(200);
  $ctx->{result} = ProjectNameResult->new({});
  my (undef, $err) = $utility->{make_response}->($ctx);
  is($err->{code}, 'response_no_spec', 'make_response guards missing spec');

  $ctx = make_ctx();
  $ctx->{spec} = spec_of();
  $ctx->{response} = undef;
  $ctx->{result} = ProjectNameResult->new({});
  (undef, $err) = $utility->{make_response}->($ctx);
  is($err->{code}, 'response_no_response', 'make_response guards missing response');

  $ctx = make_ctx();
  $ctx->{spec} = spec_of();
  $ctx->{response} = resp(200);
  $ctx->{result} = undef;
  (undef, $err) = $utility->{make_response}->($ctx);
  is($err->{code}, 'response_no_result', 'make_response guards missing result');
}

{
  my $ctx = make_ctx();
  $ctx->{spec} = spec_of();
  $ctx->{response} = resp(404, undef, { 'x-a' => '1' });
  $ctx->{result} = ProjectNameResult->new({});
  my (undef, $err) = $utility->{make_response}->($ctx);
  ok(!defined $err, 'make_response 4xx: no tuple error');
  ok(defined $ctx->{result}{err}, 'make_response 4xx sets result err');
  is($ctx->{result}{status}, 404, 'make_response 4xx status');
  is($ctx->{result}{headers}{'x-a'}, '1', 'make_response 4xx copies headers');
  ok(!$ctx->{result}{ok}, 'make_response 4xx not ok');
}

{
  my $ctx = make_ctx();
  $ctx->{spec} = spec_of();
  $ctx->{response} = resp(200, { 'v' => 1 });
  $ctx->{result} = ProjectNameResult->new({});
  my (undef, $err) = $utility->{make_response}->($ctx);
  ok(!defined $err, 'make_response 2xx: no error');
  ok($ctx->{result}{ok}, 'make_response 2xx marks ok');
  is_deeply($ctx->{result}{body}, { 'v' => 1 }, 'make_response 2xx parses body');
}

{
  my $ctx = make_ctx();
  $ctx->{ctrl}{explain} = {};
  $ctx->{spec} = spec_of();
  $ctx->{response} = resp(200, { 'v' => 2 });
  $ctx->{result} = ProjectNameResult->new({});
  $utility->{make_response}->($ctx);
  ok(defined $ctx->{ctrl}{explain}{result}, 'make_response records to ctrl explain');
}

{
  my $ctx = make_ctx();
  my $preset = resp(299);
  $ctx->{out}{response} = $preset;
  $ctx->{spec} = spec_of();
  $ctx->{response} = resp(200);
  $ctx->{result} = ProjectNameResult->new({});
  my ($out, $err) = $utility->{make_response}->($ctx);
  ok(!defined $err, 'make_response preset: no error');
  is($out, $preset, 'make_response short-circuits a feature-supplied response');
}

# A failed call's answer that offers no json(): no step reads its body.
{
  my %shapes;
  for my $shape (['its own error', 200, 0], ['a failed status', 503, 0], ['read by its json', 503, 1]) {
    my ($name, $status, $reads) = @$shape;
    my ($answer, $let) = counted($status, $reads);
    $answer->{err} = ProjectNameError->new('own', 'own') if 200 == $status;
    my $ctx = make_ctx();
    $ctx->{spec} = spec_of();
    $ctx->{response} = ProjectNameResponse->new($answer);
    $ctx->{result} = ProjectNameResult->new({});
    my (undef, $err) = $utility->{make_response}->($ctx);
    ok(!defined $err && defined $ctx->{result}{err}, "make_response: $name fails the call");
    $shapes{$name} = $let->{released};
  }
  is_deeply(\%shapes, { 'its own error' => 1, 'a failed status' => 1, 'read by its json' => 0 },
    'make_response: an unread answer to a failed call is let go once: the answers were let go '
      . join(', ', map { "$_ $shapes{$_}" } sort keys %shapes) . ' time(s)');
}


# === make_result ===

{
  my $ctx = make_ctx();
  $ctx->{spec} = undef;
  $ctx->{result} = ProjectNameResult->new({});
  my (undef, $err) = $utility->{make_result}->($ctx);
  is($err->{code}, 'result_no_spec', 'make_result guards missing spec');

  $ctx = make_ctx();
  $ctx->{spec} = spec_of();
  $ctx->{result} = undef;
  (undef, $err) = $utility->{make_result}->($ctx);
  is($err->{code}, 'result_no_result', 'make_result guards missing result');
}

{
  my $made = [];
  my $ctx = $utility->{make_context}->({
    'opname' => 'list',
    'client' => $client,
    'utility' => $utility,
    'entity' => PipelineFakeEntity->new($made),
  }, undef);
  $ctx->{spec} = spec_of();
  $ctx->{result} = ProjectNameResult->new({
    'ok' => 1, 'resdata' => [{ 'a' => 1 }, { 'a' => 2 }],
  });
  my ($result, $err) = $utility->{make_result}->($ctx);
  ok(!defined $err, 'make_result list op: no error');
  is(scalar @{ $result->{resdata} }, 2, 'make_result list op wraps resdata into entities');
  is(scalar @$made, 2, 'make_result list op called data_set per entry');
  is_deeply($made, [{ 'a' => 1 }, { 'a' => 2 }], 'make_result list op data_set payloads');
}

{
  my $made = [];
  my $ctx = $utility->{make_context}->({
    'opname' => 'list',
    'client' => $client,
    'utility' => $utility,
    'entity' => PipelineFakeEntity->new($made),
  }, undef);
  $ctx->{spec} = spec_of();
  $ctx->{result} = ProjectNameResult->new({ 'ok' => 1, 'resdata' => [] });
  my ($result, $err) = $utility->{make_result}->($ctx);
  ok(!defined $err, 'make_result empty list: no error');
  is_deeply($result->{resdata}, [], 'make_result empty list yields an empty resdata array');
}

{
  my $ctx = make_ctx();
  my $preset = ProjectNameResult->new({ 'ok' => 1 });
  $ctx->{out}{result} = $preset;
  my ($out, $err) = $utility->{make_result}->($ctx);
  ok(!defined $err, 'make_result preset: no error');
  is($out, $preset, 'make_result short-circuits a preset result');
}

# The first entity the client makes that has an operation, whatever this API
# names it.
sub an_entity {
  my ($sdk, $op) = @_;
  my $pkg = ref $sdk;
  no strict 'refs';
  for my $sym (sort keys %{"${pkg}::"}) {
    next unless $sym =~ /^[A-Z]/ && $sym ne 'TO_JSON';
    next unless defined &{"${pkg}::${sym}"};
    my $ent = eval { $sdk->$sym() };
    return $ent if Scalar::Util::blessed($ent) && $ent->can($op // 'make');
  }
  return undef;
}

# A hook that records each name it fires, in front of the client's own.
sub recording {
  my ($u, $fired) = @_;
  my $hook = $u->{feature_hook};
  $u->{feature_hook} = sub {
    my ($ctx, $name) = @_;
    push @$fired, $name;
    return $hook->($ctx, $name);
  };
}

SKIP: {
  my $sdk = ProjectNameSDK->test(undef, undef);
  my $ent = an_entity($sdk);
  skip 'this SDK has no entity', 3 unless defined $ent;
  my $u = $sdk->get_root_ctx->{utility};
  my @fired;
  recording($u, \@fired);

  my @items = ({ 'id' => 'item0' }, { 'id' => 'item1' }, { 'id' => 'item2' });
  my $ctx = $u->{make_context}->({ 'opname' => 'list' }, $ent->{_entctx});
  $ctx->{spec} = spec_of();
  $ctx->{result} = ProjectNameResult->new({ 'ok' => 1, 'resdata' => [map { +{ %$_ } } @items] });
  my ($result, $err) = $u->{make_result}->($ctx);
  ok(!defined $err, 'make_result listed records: no error');

  my @counts = map { my $name = $_; scalar grep { $_ eq $name } @fired }
    qw(PostConstructEntity SetData GetData);
  is_deeply(\@counts, [3, 3, 0], 'make_result fires each entity hook once per listed record');
  my @apart = grep { $_->{_utility} != $u } @{ $result->{resdata} };
  is(scalar @apart, 0, 'each listed record holds the client utility');
}

SKIP: {
  my $sdk = ProjectNameSDK->test(undef, undef);
  my $ent = an_entity($sdk);
  skip 'this SDK has no entity', 1 unless defined $ent;
  my @seen;
  recording($sdk->get_root_ctx->{utility}, \@seen);
  $ent->data_set({ 'id' => 'item0' });
  is_deeply(\@seen, ['SetData'], 'an entity sees a utility member the client sets after it was made');
}


# === make_request ===

{
  my $ctx = make_ctx();
  $ctx->{spec} = undef;
  my (undef, $err) = $utility->{make_request}->($ctx);
  is($err->{code}, 'request_no_spec', 'make_request guards a missing spec');
}

sub request_spec {
  return spec_of('base' => 'http://h', 'path' => 'a');
}

{
  my $boom = ProjectNameError->new('boom', 'boom');
  my $u = util_with(sub { return (undef, $boom) });
  my $ctx = make_ctx(utility => $u);
  $ctx->{spec} = request_spec();
  my ($response, $err) = $u->{make_request}->($ctx);
  ok(!defined $err, 'make_request transport error tuple: no tuple error');
  is($response->{err}, $boom, 'make_request transport error tuple lands on the response');
}

{
  my $u = util_with(sub { return (undef, undef) });
  my $ctx = make_ctx(utility => $u);
  $ctx->{spec} = request_spec();
  my ($response, $err) = $u->{make_request}->($ctx);
  ok(!defined $err, 'make_request nil transport: no tuple error');
  ok(defined $response->{err}, 'make_request nil transport result becomes a response error');
}

{
  my $u = util_with(sub {
    return ({ 'status' => 200, 'statusText' => 'OK', 'headers' => {},
      'json' => sub { { 'a' => 1 } }, 'body' => 'b' }, undef);
  });
  my $ctx = make_ctx(utility => $u);
  $ctx->{spec} = request_spec();
  my ($response, $err) = $u->{make_request}->($ctx);
  ok(!defined $err, 'make_request normal: no error');
  is($response->{status}, 200, 'make_request wraps a normal transport response');
}

{
  my $u = util_with(sub {
    return ({ 'status' => 200, 'statusText' => 'OK', 'headers' => {},
      'json' => sub { undef }, 'body' => 'b' }, undef);
  });
  my $ctx = make_ctx(utility => $u);
  $ctx->{ctrl}{explain} = {};
  $ctx->{spec} = request_spec();
  $u->{make_request}->($ctx);
  ok(defined $ctx->{ctrl}{explain}{fetchdef}, 'make_request records the fetchdef to ctrl explain');
}

{
  my $field = 'CANARY-PW-j4k8m2n6p0';
  my $sent;
  my $u = util_with(sub {
    my (undef, undef, $fetchdef) = @_;
    $sent = $fetchdef->{body};
    return ({ 'status' => 200, 'statusText' => 'OK', 'headers' => {},
      'json' => sub { undef }, 'body' => 'b' }, undef);
  });
  my $ctx = make_ctx(utility => $u);
  $ctx->{ctrl}{explain} = {};
  $ctx->{spec} = spec_of('base' => 'http://h', 'path' => 'a', 'method' => 'POST',
    'body' => { 'password' => $field, 'title' => 't' });
  $u->{make_request}->($ctx);
  $ctx->{ctrl}{explain}{spec} = $ctx->{spec};
  $ctx->{result}{ok} = 1;
  $u->{done}->($ctx);
  ok(defined $sent && !ref $sent && index($sent, $field) >= 0,
    'explain canary: the transport was handed the field');
  my $record = Data::Dumper->new([$ctx->{ctrl}{explain}])->Indent(0)->Terse(1)->Dump;
  ok(index($record, $field) < 0, 'explain canary: the cleaned record never carries the field');
  my $fetchdef = $ctx->{ctrl}{explain}{fetchdef};
  ok(!exists $fetchdef->{body}, 'explain canary: the cleaned record keeps no body');
  is($fetchdef->{bodySize}, length($sent), 'explain canary: the cleaned record keeps the body size');
  is($fetchdef->{method}, 'POST', 'explain canary: the cleaned record keeps the method');
}

{
  my $u = $client->get_utility;
  $u->{make_fetch_def} = sub {
    return (undef, ProjectNameError->new('fetchdef_boom', 'boom'));
  };
  my $ctx = make_ctx(utility => $u);
  $ctx->{spec} = request_spec();
  my ($response, $err) = $u->{make_request}->($ctx);
  ok(!defined $err, 'make_request fetchdef error: no tuple error');
  ok(defined $response->{err}, 'make_request fetchdef error surfaces as a response error');
  is($response->{err}{code}, 'fetchdef_boom', 'make_request fetchdef error code');
}

{
  my $ctx = make_ctx();
  my $preset = resp(201);
  $ctx->{out}{request} = $preset;
  $ctx->{spec} = request_spec();
  my ($out, $err) = $utility->{make_request}->($ctx);
  ok(!defined $err, 'make_request preset: no error');
  is($out, $preset, 'make_request short-circuits a feature-supplied request');
}

{
  my ($answer, $let) = counted(200, 1);
  my $boom = ProjectNameError->new('boom', 'boom');
  my $u = util_with(sub { return ($answer, $boom) });
  my $ctx = make_ctx(utility => $u);
  $ctx->{spec} = request_spec();
  my ($response, $err) = $u->{make_request}->($ctx);
  ok(!defined $err, 'make_request answer beside an error: no tuple error');
  is($response->{err}, $boom, 'make_request answer beside an error: the error lands on the response');
  is($let->{released}, 1, 'make_request: an answer beside an error is let go once: '
    . "the answer was let go $let->{released} time(s)");
}

{
  my ($answer, $let) = counted(200, 1);
  my $stopped = 0;
  my $u = util_with(sub { $stopped = 1; return ($answer, undef) });
  my $ctx = make_ctx(utility => $u);
  $ctx->{spec} = request_spec();
  $ctx->{ctrl}{signal} = sub { $stopped };
  my ($response, $err) = $u->{make_request}->($ctx);
  ok(!defined $err, 'make_request answer as the signal is set: no tuple error');
  is($response->{err} && $response->{err}->code, 'request_aborted',
    'make_request answer as the signal is set: the request is aborted');
  is($let->{released}, 1, 'make_request: an answer that comes as the signal is set is let go once: '
    . "the answer was let go $let->{released} time(s)");
}


# === direct ===

sub direct_via {
  my ($fetch) = @_;
  # A cache would read the answer itself, and retry ask for another.
  my $sdk = ProjectNameSDK->new(ProjectNameTestRunner::at_path({ 'auth' => { 'active' => 0 },
    'base' => 'http://direct.test/api', 'system' => { 'fetch' => $fetch },
    'feature' => { 'cache' => { 'active' => 0 }, 'retry' => { 'active' => 0 } } }));
  return $sdk->direct({ 'path' => '/thing' });
}

{
  my ($answer, $let) = counted(200, 1);
  my $res = direct_via(sub { return ($answer, 'read: connection reset by peer') });
  ok(!$res->{ok} && defined $res->{err}, 'direct: an answer beside an error fails the call');
  is($let->{released}, 1, 'direct: an answer returned beside an error is let go once: '
    . "the answer returned beside the error was let go $let->{released} time(s)");
}

{
  my %shapes;
  for my $shape (['no content', 204, 1], ['no reader', 200, 0], ['a null body', 200, 1], ['read', 200, 1]) {
    my ($name, $status, $reads) = @$shape;
    my ($answer, $let) = counted($status, $reads);
    $answer->{body} = undef if 'a null body' eq $name;
    my $res = direct_via(sub { return ($answer, undef) });
    ok($res->{ok}, "direct: $name, the call succeeds");
    $shapes{$name} = $let->{released};
  }
  is_deeply(\%shapes, { 'no content' => 1, 'no reader' => 1, 'a null body' => 1, 'read' => 0 },
    'direct: an answer whose body direct() does not read is let go once: the answers were let go '
      . join(', ', map { "$_ $shapes{$_}" } sort keys %shapes) . ' time(s)');
}


# === make_fetch_def ===

{
  my $ctx = make_ctx();
  $ctx->{spec} = undef;
  my (undef, $err) = $utility->{make_fetch_def}->($ctx);
  is($err->{code}, 'fetchdef_no_spec', 'make_fetch_def guards a missing spec');
}

{
  my $ctx = make_ctx();
  $ctx->{result} = undef;
  $ctx->{spec} = spec_of(
    'method' => 'POST', 'base' => 'http://h', 'path' => 'a',
    'body' => { 'x' => 1 });
  my ($fetchdef, $err) = $utility->{make_fetch_def}->($ctx);
  ok(!defined $err, 'make_fetch_def body: no error');
  ok(defined $fetchdef->{body} && !ref $fetchdef->{body},
    'make_fetch_def serialises a hash body');
  like($fetchdef->{url}, qr{http://h}, 'make_fetch_def url includes base');
  ok(defined $ctx->{result}, 'make_fetch_def lazily created a missing result');
}


# === make_url ===

# With no origin in the base, a path that starts with // names a host.
for my $case (
  ['http://h', '/v1//a', 'http://h/v1//a'],
  ['http://h', '//other.test/a', 'http://h//other.test/a'],
  ['', '//other.test/a', '/other.test/a'],
) {
  my ($base, $path, $url) = @$case;
  my $ctx = make_ctx();
  $ctx->{result} = ProjectNameResult->new({});
  $ctx->{spec} = spec_of('base' => $base, 'path' => $path, 'followed' => 1);
  my ($got, $err) = $utility->{make_url}->($ctx);
  ok(!defined $err, "make_url: no error for the followed link $path");
  is($got, $url, "make_url: the followed link $path is sent as written, and names no host");
}

# The parameters follow the query a path holds, and its fragment ends the URL.
for my $case (
  ['/x?page=2', {}, 'http://h/x?page=2'],
  ['/x?page=2', { 'size' => 5 }, 'http://h/x?page=2&size=5'],
  ['/x?page=2', { 'api_key' => 'KEY01' }, 'http://h/x?page=2&api_key=KEY01'],
  ['/x?page=2#top', { 'size' => 5 }, 'http://h/x?page=2&size=5#top'],
  ['/x?', { 'size' => 5 }, 'http://h/x?size=5'],
  ['/x/?next=https://a/b', {}, 'http://h/x/?next=https://a/b'],
  ['/x/{id}?user={id}', {}, 'http://h/x/u1?user=u1'],
  ['/x?user={name}', {}, 'url_param_missing'],
) {
  my ($path, $query, $url) = @$case;
  my $ctx = make_ctx();
  $ctx->{result} = ProjectNameResult->new({});
  $ctx->{spec} = spec_of('base' => 'http://h', 'path' => $path, 'params' => { 'id' => 'u1' },
    'query' => $query, 'authquery' => ['api_key']);
  my ($got, $err) = $utility->{make_url}->($ctx);
  is(defined $err ? $err->{code} : $got, $url, "make_url: the path $path makes $url");
  ok(!exists(($ctx->{result}{resmatch} || {})->{api_key}),
    "make_url: no credential in the match of $path");
}

# A JSON library's boolean and the SDK's own go out as the same word.
for my $case (
  [Voxgig::Struct::JTRUE(), 'true'], [Voxgig::Struct::JFALSE(), 'false'],
  [JSON::PP::true(), 'true'], [JSON::PP::false(), 'false'],
) {
  my ($on, $word) = @$case;
  my $ctx = make_ctx();
  $ctx->{point} = {
    'method' => 'GET', 'parts' => ['lamp', '{on}'],
    'args' => { 'params' => [{ 'name' => 'on', 'orig' => 'on', 'kind' => 'param' }] },
  };
  $ctx->{reqmatch} = { 'on' => $on, 'archived' => $on, 'flags' => [$on, 'x'] };
  $ctx->{result} = ProjectNameResult->new({});
  $ctx->{spec} = spec_of('base' => 'http://h', 'path' => '/lamp/{on}');
  $ctx->{spec}{params} = $utility->{prepare_params}->($ctx);
  $ctx->{spec}{query} = $utility->{prepare_query}->($ctx);
  my ($got, $err) = $utility->{make_url}->($ctx);
  is(defined $err ? $err->{code} : $got, "http://h/lamp/$word?archived=$word&flags=$word&flags=x",
    'make_url: a boolean of ' . ref($on) . " goes out as $word");
}


# === make_error + done ===

{
  my $ctx = make_ctx();
  $ctx->{result} = ProjectNameResult->new({ 'ok' => 1, 'resdata' => 42 });
  is($utility->{done}->($ctx), 42, 'done returns resdata on success');
}

{
  my $ctx = make_ctx();
  $ctx->{result} = ProjectNameResult->new({ 'ok' => 0 });
  my $out = eval { $utility->{done}->($ctx) };
  ok(is_sdk_error($@), 'done dies with the error when not ok');
}

{
  my $ctx = make_ctx();
  $ctx->{ctrl}{explain} = { 'result' => { 'err' => 'x' } };
  $ctx->{result} = ProjectNameResult->new({ 'ok' => 1, 'resdata' => 7 });
  is($utility->{done}->($ctx), 7, 'done cleans ctrl explain on success');
}

{
  my $ctx = make_ctx();
  $ctx->{ctrl}{throw_err} = 0;
  $ctx->{result} = ProjectNameResult->new({ 'ok' => 0, 'resdata' => 'fallback' });
  is($utility->{make_error}->($ctx, undef), 'fallback',
    'make_error returns resdata when throw is disabled');
}

{
  my $ctx = make_ctx();
  $ctx->{ctrl}{throw_err} = 0;
  $ctx->{ctrl}{explain} = {};
  $ctx->{result} = ProjectNameResult->new({ 'ok' => 0 });
  $utility->{make_error}->($ctx, undef);
  ok(defined $ctx->{ctrl}{explain}{err}, 'make_error records to ctrl explain');
}

{
  my $ctx = make_ctx();
  my $out = eval {
    $utility->{make_error}->($ctx, $ctx->make_error('rbac_denied', 'denied'));
  };
  ok(is_sdk_error($@), 'make_error dies');
  is($@->{code}, 'rbac_denied', 'make_error preserves the error code');
}


# === feature ordering ===

{
  my $oclient = ProjectNameSDK->test(undef, undef);
  my $outil = $oclient->get_utility;
  my $ctx = $outil->{make_context}->({
    'opname' => 'load', 'client' => $oclient, 'utility' => $outil,
  }, undef);

  $oclient->{features} = [];
  my $a = ProjectNameBaseFeature->new;
  my $b = ProjectNameBaseFeature->new;
  $outil->{feature_add}->($ctx, $a);
  $outil->{feature_add}->($ctx, $b);
  is_deeply($oclient->{features}, [$a, $b], 'feature_add appends in call order');
}

sub named_feature {
  my ($name) = @_;
  my $f = ProjectNameBaseFeature->new;
  $f->{name} = $name;
  return $f;
}

{
  # `_options` on an extend-feature instance positions it relative to an
  # already-added feature (mirrors the ts featureAdd).
  my $oclient = ProjectNameSDK->test(undef, undef);
  my $outil = $oclient->get_utility;
  my $ctx = $outil->{make_context}->({
    'opname' => 'load', 'client' => $oclient, 'utility' => $outil,
  }, undef);

  $oclient->{features} = [];
  my $names = sub { [map { $_->{name} } @{ $oclient->{features} }] };

  $outil->{feature_add}->($ctx, named_feature('a'));
  $outil->{feature_add}->($ctx, named_feature('b'));
  is_deeply($names->(), ['a', 'b'], 'feature_add base order');

  my $before = named_feature('z1');
  $before->{_options} = { '__before__' => 'b' };
  $outil->{feature_add}->($ctx, $before);
  is_deeply($names->(), ['a', 'z1', 'b'], 'feature_add __before__');

  my $after = named_feature('z2');
  $after->{_options} = { '__after__' => 'a' };
  $outil->{feature_add}->($ctx, $after);
  is_deeply($names->(), ['a', 'z2', 'z1', 'b'], 'feature_add __after__');

  my $replace = named_feature('z3');
  $replace->{_options} = { '__replace__' => 'z1' };
  $outil->{feature_add}->($ctx, $replace);
  is_deeply($names->(), ['a', 'z2', 'z3', 'b'], 'feature_add __replace__');

  # An ordering option naming no existing feature falls back to append.
  my $miss = named_feature('z4');
  $miss->{_options} = { '__before__' => 'missing' };
  $outil->{feature_add}->($ctx, $miss);
  is_deeply($names->(), ['a', 'z2', 'z3', 'b', 'z4'], 'feature_add missing target appends');
}


# === feature order ===

{
  # make_options resolves the feature add-order into the table's
  # featureorder: a map defaults test-first (so the test mock is
  # the base transport), an explicit array preserves the developer order, and
  # a map without test is deterministic (names sorted). The config declares
  # each feature named here, and the server the options name: make_options
  # refuses any other.
  my $resolve = sub {
    my ($feature) = @_;
    my $ctx = $utility->{make_context}->({
      'client' => $client, 'utility' => $utility,
    }, undef);
    $ctx->{options} = ProjectNameTestRunner::at_path({ 'feature' => $feature });
    my $named = ProjectNameTestRunner::walk($ctx->{options}, ProjectNameTestRunner::path_of('server.name'));
    $ctx->{config} = { 'options' => {},
      'servers' => [{ 'name' => $named, 'url' => 'https://order.example.test' }],
      'feature' => { 'cache' => {}, 'metrics' => {}, 'retry' => {}, 'test' => {} } };
    $utility->{make_options}->($ctx);
    return $ctx;
  };
  # Of the active ones, as the constructor reads it: an option filled in names
  # its feature too.
  my $order = sub {
    my ($ctx) = @_;
    join(',', grep { ProjectNameHelpers::is_true(ProjectNameOption::feature_option($ctx, $_, 'active')) }
      @{ ProjectNameOption::option($ctx, $ProjectNameOption::DERIVED{featureorder}) });
  };

  my $o1 = $resolve->({
    'metrics' => { 'active' => Voxgig::Struct::JTRUE() },
    'test' => { 'active' => Voxgig::Struct::JTRUE() },
  });
  is($order->($o1), 'test,metrics',
    'feature order: map form is ordered test-first');

  my $o2 = $resolve->([
    { 'name' => 'metrics', 'active' => Voxgig::Struct::JTRUE() },
    { 'name' => 'test', 'active' => Voxgig::Struct::JTRUE() },
  ]);
  is($order->($o2), 'metrics,test',
    'feature order: array form preserves the explicit developer order');
  ok(ProjectNameHelpers::is_true(ProjectNameOption::feature_option($o2, 'metrics', 'active')),
    'feature order: array normalized to a map (metrics opts preserved)');
  ok(ProjectNameHelpers::is_true(ProjectNameOption::feature_option($o2, 'test', 'active')),
    'feature order: array normalized to a map (test opts preserved)');

  my $o3 = $resolve->({
    'retry' => { 'active' => Voxgig::Struct::JTRUE() },
    'cache' => { 'active' => Voxgig::Struct::JTRUE() },
  });
  is($order->($o3), 'cache,retry',
    'feature order: map form with no test orders names deterministically');
}


# === prepare_auth ===

# The first scheme decides what goes out: a key or a token as it is, HTTP
# Basic the user and password joined and base64-encoded (RFC 7617).
my $AUTH_CONFIG = ProjectNameConfig::make_config();
my $BASIC = do {
  my $schemes = $AUTH_CONFIG->{schemes};
  my $first = Voxgig::Struct::islist($schemes) ? $schemes->[0] : undef;
  Voxgig::Struct::ismap($first) && 'basic' eq ($first->{kind} // '') ? 1 : 0;
};
# A first scheme that takes a credential option and does not sign places it.
my $STATIC = do {
  my $schemes = $AUTH_CONFIG->{schemes};
  my $first = Voxgig::Struct::islist($schemes) ? $schemes->[0] : undef;
  Voxgig::Struct::ismap($first) && 'hmac' ne ($first->{kind} // 'hmac')
    && Voxgig::Struct::islist($first->{needs}) && @{ $first->{needs} } ? 1 : 0;
};
sub b64 { return MIME::Base64::encode_base64($_[0], '') }
sub sent { my ($key, $pass) = @_; return $BASIC ? b64($key . ':' . ($pass // '')) : $key }

# The options that give the first scheme a credential, beside others.
sub with_credential {
  my ($value, $second, %rest) = @_;
  return { %{ ProjectNameTestRunner::credential($value, $second) }, %rest };
}

# A cookie credential as prepare_auth writes it: `<scheme>=K` for the probe
# key, with no scheme prefix and nothing else in the bag.
sub _is_cookie_pair {
  my ($value) = @_;
  return (defined $value && !ref $value && $value =~ m{^[^=;]+=K$}) ? 1 : 0;
}

sub auth_ctx {
  my ($options, $spec) = @_;
  my $ctx = ProjectNameContext->new({
    'client' => PipelineOptClient->new(ProjectNameTestRunner::at_path($options)),
    'utility' => $utility,
    'opname' => 'load',
    'config' => $AUTH_CONFIG,
  }, undef);
  $ctx->{spec} = $spec;
  return $ctx;
}

sub auth_bags {
  return ProjectNameSpec->new({ 'headers' => {}, 'query' => {}, 'step' => 's' });
}

# A cookie credential rides the header bag, because a cookie IS a header.
sub auth_bag {
  my ($spec, $where) = @_;
  return 'query' eq $where ? $spec->{query} : $spec->{headers};
}

# Run prepare_auth with both containers present and see which one the
# generated utility writes to, and under what name. undef means this SDK
# places no credential at all - a public API - which is a legitimate shape,
# and the tests below assert exactly that instead. `pair` is the `<scheme>=`
# lead-in of a COOKIE credential, which rides the header bag under the key
# `cookie` instead of taking a header of its own.
sub auth_probe {
  my ($options) = @_;
  my $ctx = auth_ctx($options, auth_bags());
  $utility->{prepare_auth}->($ctx);
  for my $where ('headers', 'query') {
    my $bag = auth_bag($ctx->{spec}, $where);
    for my $name (keys %{ $bag || {} }) {
      my $value = $bag->{$name};
      my $pair = '';
      if ('headers' eq $where && 'cookie' eq $name && _is_cookie_pair($value)) {
        $pair = substr($value, 0, -1);
      }
      return { 'where' => $where, 'name' => $name,
        'value' => $value, 'pair' => $pair };
    }
  }
  return undef;
}

sub auth_credential {
  return auth_probe(with_credential('K', undef, 'auth' => { 'prefix' => 'Bearer' }));
}

# Every credential this SDK could place: each slot its scheme binds set, so
# something lands unless the API is public.
sub auth_any_credential {
  return auth_probe(with_credential('K', 'S', 'auth' => { 'prefix' => 'Bearer' }));
}

# Returns the value left in the credential slot, and whether it is there.
sub auth_placed {
  my ($options, $seed) = @_;
  my $cred = auth_credential();
  my $spec = auth_bags();
  if (defined $cred && defined $seed) {
    # Seed what prepare_auth would have written: pair is the "<scheme>="
    # lead-in for a cookie and '' for a header or query credential.
    auth_bag($spec, $cred->{where})->{ $cred->{name} } = $cred->{pair} . $seed;
  }
  my $ctx = auth_ctx($options, $spec);
  $utility->{prepare_auth}->($ctx);
  return (undef, 0) if !defined $cred;
  my $bag = auth_bag($ctx->{spec}, $cred->{where});
  return ($bag->{ $cred->{name} }, exists $bag->{ $cred->{name} } ? 1 : 0);
}

# Where no credential is placed, what holds the scheme's name is the caller's and goes out.
sub none_placed {
  my ($options, $label) = @_;
  my $cred = auth_credential();
  my ($value, $has) = auth_placed($options, 'stale');
  return defined $cred ? is($value, "$cred->{pair}stale", $label) : ok(!$has, $label);
}

# A first set of several schemes places each where the API declares it, and
# takes no auth.prefix.
my $SEVERAL = do {
  my $sets = $AUTH_CONFIG->{sets};
  my $first = Voxgig::Struct::islist($sets) && Voxgig::Struct::ismap($sets->[0]) ? $sets->[0]{scheme} : undef;
  Voxgig::Struct::islist($first) && 1 < @$first
    ? 'the first set of this SDK sends several schemes, each placed where the API declares it' : '';
};

SKIP: {
  skip "prepare_auth: $SEVERAL", 1 if '' ne $SEVERAL;

  {
    my $ctx = auth_ctx(with_credential('K', undef, 'auth' => { 'prefix' => '' }), undef);
    my (undef, $err) = $utility->{prepare_auth}->($ctx);
    is($err->{code}, 'auth_no_spec', 'prepare_auth guards a missing spec');
  }

  # Without this the cases below cannot fail for an SDK whose credential the
  # probe misses: every one of them takes the public-API path instead.
  {
    is(defined auth_credential() ? 1 : 0, defined auth_any_credential() ? 1 : 0,
      'prepare_auth probe finds the credential this SDK places');
    ok(!$STATIC || defined auth_credential(),
      'prepare_auth probe finds a credential where the first scheme is static and does not sign');
  }

  {
    my $cred = auth_credential();
    if (!defined $cred) {
      # A public API places nothing, and that is the whole assertion.
      my (undef, $has) = auth_placed(with_credential('K', undef, 'auth' => { 'prefix' => 'Bearer' }));
      ok(!$has, 'prepare_auth places no credential for a public API');
    }
    elsif ('' ne $cred->{pair}) {
      # A cookie credential is a `<scheme>=<key>` pair, and the scheme name
      # leaves no room for the option's prefix.
      ok(_is_cookie_pair($cred->{value}),
        'prepare_auth places the credential as a cookie pair');
    }
    else {
      ok('headers' eq $cred->{where} || 'query' eq $cred->{where},
        'prepare_auth places the credential in headers or query');
      # A header credential is prefix-joined; a query credential is the raw
      # key, because a query parameter has nowhere to put a scheme name.
      is($cred->{value}, 'query' eq $cred->{where} ? 'K' : 'Bearer ' . sent('K'),
        'prepare_auth places the credential where this API puts it');
    }
  }

  {
    my ($value, $has) = auth_placed(with_credential('K', undef, 'auth' => { 'prefix' => '' }));
    my $cred = auth_credential();
    if (defined $cred) {
      is($value, $cred->{pair} . sent('K'), 'prepare_auth a raw credential goes in as-is');
    }
    else {
      ok(!$has, 'prepare_auth a raw credential places nothing for a public API');
    }
  }

  none_placed(with_credential('', undef, 'auth' => { 'prefix' => 'Bearer' }),
    'prepare_auth an empty credential places none');
  none_placed(with_credential('K', undef, 'auth' => { 'active' => 0 }),
    'prepare_auth with auth switched off places no credential');
  none_placed({ 'auth' => { 'prefix' => 'Bearer' } },
    'prepare_auth a missing credential option places no credential');

  # A header's name has no case, the header that holds the cookies included; a
  # cookie's and a query parameter's name has one. A query argument gives way.
  if (defined(my $cred = auth_credential())) {
    my $kind = '' ne $cred->{pair} ? 'cookie' : 'query' eq $cred->{where} ? 'query' : 'header';
    my $name = 'cookie' eq $kind ? substr($cred->{pair}, 0, -1) : $cred->{name};
    my $upper = uc($name) eq $name ? lc $name : uc $name;
    my $seeded = {
      'header' => { 'x-other' => '1', $upper => 'stale' },
      'cookie' => { 'Cookie' => "other=1; $upper=2; $name=stale" },
      'query' => { 'other' => '1', $upper => '2', $name => 'stale' },
    }->{$kind};
    my $wanted = {
      'header' => { 'x-other' => '1', $name => sent('K') },
      'cookie' => { 'cookie' => "other=1; $upper=2; $name=K" },
      'query' => { 'other' => '1', $upper => '2', $name => 'K' },
    }->{$kind};
    for my $case ([{}, $wanted, "a credential replaces the caller's under its name"],
      [{ 'own' => 'stale' }, 'query' eq $kind ? $wanted : $seeded, 'what a call passes stays']) {
      my ($given, $want, $label) = @$case;
      my $ctx = auth_ctx(with_credential('K', undef, 'auth' => { 'prefix' => '' }),
        ProjectNameSpec->new({ $cred->{where} => { %$seeded } }));
      $ctx->{point} = { 'args' => { $kind => [{ 'name' => 'own', 'orig' => $name }] } };
      $ctx->{reqmatch} = $given;
      $utility->{prepare_auth}->($ctx);
      is_deeply(auth_bag($ctx->{spec}, $cred->{where}), $want, "prepare_auth $label");
    }
  }

  # HTTP Basic joins the user with a password, which may be empty (RFC 7617):
  # Lob documents its key as the user with a blank password.
  SKIP: {
    skip 'prepare_auth: the first scheme is not HTTP Basic', 4 unless $BASIC;
    my $basic = { 'prefix' => 'Basic' };
    is((auth_placed(with_credential('K', 'S', 'auth' => $basic)))[0], 'Basic ' . b64('K:S'),
      'prepare_auth HTTP Basic joins the user and the password');
    is((auth_placed(with_credential('K', undef, 'auth' => $basic)))[0], 'Basic ' . b64('K:'),
      'prepare_auth HTTP Basic sends the user with no password');
    is((auth_placed(with_credential('K', '', 'auth' => $basic)))[0], 'Basic ' . b64('K:'),
      'prepare_auth HTTP Basic sends the user with an empty password');
    is((auth_placed(with_credential('', 'S', 'auth' => $basic), 'stale'))[0], 'stale',
      'prepare_auth HTTP Basic with no user places no credential');
  }
}


# === result helpers ===

{
  my $ctx = make_ctx();
  $ctx->{response} = ProjectNameResponse->new({ 'status' => 200 });
  $ctx->{result} = ProjectNameResult->new({});
  $utility->{result_headers}->($ctx);
  is_deeply($ctx->{result}{headers}, {},
    'result_headers with non-hash headers yields an empty map');
}

{
  my $ctx = make_ctx();
  $ctx->{response} = ProjectNameResponse->new({
    'status' => 200, 'json' => sub { { 'a' => 1 } }, 'body' => undef,
  });
  $ctx->{result} = ProjectNameResult->new({});
  $utility->{result_body}->($ctx);
  ok(!defined $ctx->{result}{body}, 'result_body skips parsing when the body is undef');
}

{
  my $ctx = make_ctx();
  my @chunks = ("\xEF\xBB\xBF" . '{"id":"e1"}');
  $ctx->{point} = { 'response' => { 'kind' => 'raw', 'binary' => Voxgig::Struct::JTRUE() } };
  $ctx->{response} = ProjectNameResponse->new({ 'status' => 422, 'stream' => sub { shift @chunks } });
  $ctx->{result} = ProjectNameResult->new({ 'status' => 422 });
  $utility->{result_body}->($ctx);
  is_deeply($ctx->{result}{body}, { 'id' => 'e1' },
    "result_body reads a file point's JSON error past a byte-order mark");
}


# === an answer and its body ===
# A transport may answer with its json alone, as the README's does.

{
  my $record = { 'id' => 'mock01' };
  my $item = sub { return { %$record } };
  my $nojson = sub { Voxgig::Struct::parse_json('no json') };
  my $cut = sub { die "cut off\n" };

  # An answer, its json, what an operation and a raw request make of it, and the
  # calls of json in two of each, without the cache and with it.
  my @answers = (
    ['one that names no body', {}, $item, [1, $record, undef], [1, $record, undef], 4, 2],
    ['an undef body', { 'body' => undef }, $item, [1, undef, undef], [1, undef, undef], 0, 0],
    ['a 204', { 'status' => 204 }, $item, [1, undef, undef], [1, undef, undef], 0, 0],
    ['no length', { 'headers' => { 'Content-Length' => '0' } }, $item,
      [1, undef, undef], [1, undef, undef], 0, 0],
    ['a json that fails', {}, $nojson,
      [0, undef, 'response_json_invalid'], [0, undef, 'response_json_invalid'], 4, 4],
    ['a body that is cut off', {}, $cut,
      [0, undef, 'response_body_read'], [0, undef, 'response_body_read'], 4, 4],
    ['an HTTP failure', { 'status' => 500 }, $nojson,
      [0, undef, 'request_status'], [0, undef, 'request_status'], 4, 4],
    ['an HTTP failure that is cut off', { 'status' => 500 }, $cut,
      [0, undef, 'request_status'], [0, undef, 'request_status'], 4, 4],
    ['an HTTP failure that names a body', { 'status' => 500, 'body' => 'x' }, $nojson,
      [0, undef, 'request_status'], [0, undef, 'request_status'], 4, 4],
  );

  my $operate = sub {
    my ($c) = @_;
    my $u = $c->get_utility;
    my $ctx = make_ctx('client' => $c, 'utility' => $u);
    $ctx->{spec} = spec_of('base' => 'http://h', 'prefix' => '', 'suffix' => '', 'path' => 'a');
    $u->{make_request}->($ctx);
    $u->{make_response}->($ctx);
    my $result = $ctx->{result};
    return [$result->{ok} ? 1 : 0, $result->{body}, $result->{err} && $result->{err}{code}];
  };

  my $has = ProjectNameConfig::shared_config()->{feature};
  for my $cached (0, 1) {
    SKIP: {
      skip('no cache in this SDK', scalar @answers) if $cached && !defined $has->{cache};
      for my $answer (@answers) {
        my ($name, $more, $json, $operation, $direct, @calls) = @$answer;
        my $calls = 0;
        my $own = ProjectNameSDK->new(ProjectNameTestRunner::at_path({
          'base' => 'http://h', 'auth' => { 'active' => 0 },
          # A project may start retry or the cache for every client.
          'feature' => { 'retry' => { 'active' => 0 }, 'cache' => $cached
            ? { 'active' => Voxgig::Struct::JTRUE(), 'ttl' => 10000 } : { 'active' => 0 } },
          'system' => { 'fetch' => sub {
            return ({ 'status' => 200, 'statusText' => 'OK', 'headers' => {},
              'json' => sub { $calls++; return $json->() }, %$more }, undef);
          } },
        }));
        my @operated = map { $operate->($own) } 1 .. 2;
        my %status;
        my @asked = map { my $res = $own->direct({ 'path' => 'b' }); $status{$res->{status}}++;
          [$res->{ok}, $res->{data}, $res->{err} && $res->{err}{code}] } 1 .. 2;
        is_deeply([\@operated, \@asked, $calls, \%status],
          [[$operation, $operation], [$direct, $direct], $calls[$cached], { $more->{status} // 200 => 2 }],
          "$name is read by its json unless it says it has none"
            . ($cached ? ', the same through the cache' : ''));
      }
    }
  }
}


# === a transform that is one path ===

# Spaced, so that no copy of the body is this text again.
my $RECORD_TEXT = '{ "items": { "id": "item0", "b": [1, { "x": null }], "a": 2.5 } }';
my $WANT = Voxgig::Struct::parse_json($RECORD_TEXT)->{items};
my %ONE_PATH = ('req' => '`reqdata`', 'res' => '`body.items`');
my %SINGLE = ('load' => 'GET', 'create' => 'POST', 'update' => 'PUT', 'patch' => 'PATCH', 'remove' => 'DELETE');

# A client whose every operation takes the test's transform and answer. Its
# hooks are the test's alone, so that no feature of the project takes a part.
sub driven {
  my ($transform, %options) = @_;
  my $sdk = { 'sent' => [], 'hooks' => {} };
  my $answer = sub {
    push @{ $sdk->{sent} }, $_[1]{body};
    $sdk->{asked} = [@_];
    return ({ 'status' => 200, 'statusText' => 'OK', 'headers' => {}, 'body' => $RECORD_TEXT,
      'json' => sub { Voxgig::Struct::parse_json($RECORD_TEXT) } }, undef);
  };
  my %feature = ('retry' => { 'active' => 0 }, 'cache' => { 'active' => 0 }, %{ delete $options{feature} || {} });
  my %given = ('base' => 'http://h', 'auth' => { 'active' => 0 }, 'system' => { 'fetch' => $answer },
    'feature' => \%feature, %options);
  delete @given{ grep { !defined $given{$_} } keys %given };
  $sdk->{client} = ProjectNameSDK->new(ProjectNameTestRunner::at_path(\%given));
  $sdk->{client}->get_root_ctx->{utility}{feature_hook} = sub {
    my ($ctx, $name) = @_;
    if ('PrePoint' eq $name) {
      $sdk->{ctx} = $ctx;
      $ctx->{out}{point} = { 'method' => $SINGLE{$ctx->{op}{name}}, 'parts' => ['a'], 'params' => [],
        'args' => {}, 'transform' => $transform };
    }
    $sdk->{hooks}{$name}->($ctx) if $sdk->{hooks}{$name};
    return;
  };
  return $sdk;
}

# What a function of the struct library was called with while the code ran.
sub struct_calls {
  my ($name, $run) = @_;
  no strict 'refs';
  no warnings 'redefine';
  my $real = \&{"Voxgig::Struct::$name"};
  my @calls;
  local *{"Voxgig::Struct::$name"} = sub { push @calls, $_[0]; return $real->(@_) };
  $run->();
  return \@calls;
}

sub changed {
  my ($record) = @_;
  $record->{id} = $record->{b}[1]{x} = 'changed';
  return;
}

for my $op (sort keys %SINGLE) {
  SKIP: {
    my $sdk = driven(\%ONE_PATH);
    my $ent = an_entity($sdk->{client}, $op);
    skip "this SDK has no entity with a $op", 4 unless defined $ent;
    my $shaped = struct_calls('transform', sub { $ent->$op({}) });
    is_deeply($sdk->{ctx}{result}{resdata}, $WANT, "one path, $op: the value at it is the record");
    is(Scalar::Util::refaddr($ent->{_data}), Scalar::Util::refaddr($sdk->{ctx}{result}{body}{items}),
      "one path, $op: the record is not copied");
    changed($ent->data_get);
    is_deeply($ent->data_get, $WANT, "one path, $op: a change to what data_get gave does not reach the entity");
    is(scalar @$shaped, 0, "one path, $op: no transform is called");
  }
}

for my $case (['`body.nope`', undef], ['`body.items.b.1.x`', undef], ['`body.items.id`', 'item0'],
  [{ 'id' => '`body.items.id`', 'none' => '`body.nope`' }, { 'id' => 'item0' }]) {
  SKIP: {
    my ($res, $want) = @$case;
    my $sdk = driven({ 'req' => '`reqdata`', 'res' => $res });
    my $ent = an_entity($sdk->{client}, 'load');
    skip 'this SDK has no entity with a load', 2 unless defined $ent;
    my $shaped = struct_calls('transform', sub { $ent->load });
    my $name = ref $res ? 'a map' : $res;
    is_deeply($sdk->{ctx}{result}{resdata}, $want, "one path: $name gives what it did");
    is(scalar @$shaped ? 1 : 0, ref $res ? 1 : 0, "one path: transform shapes $name: " . (ref $res ? 'yes' : 'no'));
  }
}

for my $op (qw(create update patch)) {
  SKIP: {
    my $made = sub { return { 'name' => 'n', 'list' => [{ 'n' => 1.5 }], 'none' => undef } };
    my $sdk = driven(\%ONE_PATH);
    my $ent = an_entity($sdk->{client}, $op);
    skip "this SDK has no entity with a $op", 3 unless defined $ent;
    my $data = $made->();
    my $shaped = struct_calls('transform', sub {
      $ent->$op($data);
      $sdk->{hooks}{PreRequest} = sub { $_[0]{spec}{body}{name} = $_[0]{spec}{body}{list}[0]{n} = 'hook' };
      $ent->$op($data);
    });
    is_deeply($sdk->{sent}, ['{"list":[{"n":1.5}],"name":"n","none":null}',
      '{"list":[{"n":"hook"}],"name":"hook","none":null}'], "one path, $op: the body, and what a hook writes into it");
    is_deeply($data, $made->(), "one path, $op: a hook leaves the data of the caller as it was");
    is(scalar @$shaped, 0, "one path, $op: the body calls no transform");
  }
}

for my $op (sort keys %SINGLE) {
  for my $hooked (0, 1) {
    SKIP: {
      my $sdk = driven(\%ONE_PATH);
      my $ent = an_entity($sdk->{client}, $op);
      skip "this SDK has no entity with a $op", 2 unless defined $ent;
      $sdk->{hooks}{PreRequest} = sub { $_[0]{spec}{body} = linked() } if $hooked;
      my $label = "a $op of values that hold each other" . ($hooked ? ', which a hook gives it' : '');
      my $start = time;
      my $said = eval { $ent->$op($hooked ? {} : linked()); 1 } ? 'sent' : coded($@);
      like(@{ $sdk->{sent} } . " $said", !$hooked && $op =~ /load|remove/
          ? qr/\A0 request_param_encode: .*the value of "near\.0" has no text \(a circular reference\)/
          : qr/\A0 request_body_encode: .*the value of "near\.0" has no JSON form \(a circular reference\)/,
        "a call passes: $label");
      cmp_ok(time - $start, '<', 5, "a call passes: $label, comes back at once");
    }
  }
}

for my $case (
  ['create', 'PreSpec', sub { $_[0]{reqdata} = $_[1] }, '{"v":"2026-01-02T03:04:05Z","w":[1,true]}'],
  ['load', 'PreSpec', sub { $_[0]{reqmatch} = $_[1] }, '?v=2026-01-02T03%3A04%3A05Z&w=1&w=true'],
  ['load', 'PreRequest', sub { $_[0]{spec}{query} = $_[1] }, '?v=2026-01-02T03%3A04%3A05Z&w=1&w=true'],
  ['load', 'PreRequest', sub { $_[0]{spec}{params} = $_[1]; $_[0]{spec}{path} .= '/{v}/{w}' },
    '/2026-01-02T03%3A04%3A05Z/1,true'],
  ['load', 'PreSpec', sub { $_[0]{ctrl}{headers} = $_[1] }, 'headers: 2026-01-02T03:04:05Z 1,true'],
  # The SDK's own transport writes the text of these.
  ['load', 'PreRequest', sub { $_[0]{spec}{headers} = $_[1] }, 'headers: '],
) {
  SKIP: {
    my ($op, $stage, $put, $sent) = @$case;
    my $sdk = driven(\%ONE_PATH);
    my $ent = an_entity($sdk->{client}, $op);
    skip "this SDK has no entity with a $op", 3 unless defined $ent;
    my $held = { 'v' => scalar Time::Piece::gmtime(1767323045), 'w' => [1, JSON::PP::true()] };
    $sdk->{hooks}{$stage} = sub { $put->($_[0], $held) };
    $ent->$op({});
    my ($url, $def) = @{ $sdk->{asked} };
    my $went = join ' ', $url, $def->{body} // '', 'headers:', map { $_ // '' } @{ $def->{headers} }{qw(v w)};
    ok(0 <= index($went, $sent), "a call passes: what a hook sets for a $op at $stage is read as what a call passes")
      or diag($went);

    $held = { 'v' => linked(), 'w' => 1 };
    my $start = time;
    my $said = eval { $ent->$op({}, { 'explain' => { 'on' => 1 } }); 1 } ? 'sent' : coded($@);
    is($said =~ s/: \K.*?(?=the value)//r, 'create' ne $op ? no_text('v.near.0', 'a circular reference')
        : 'request_body_encode: the value of "v.near.0" has no JSON form (a circular reference)',
      "a call passes: values that hold each other, which a hook sets for a $op at $stage");
    cmp_ok(time - $start, '<', 5, "a call passes: they come back at once");
  }
}

for my $op (sort keys %SINGLE) {
  subtest "a call passes: a $op refuses a value that has no text, under the name the call gives the argument" => sub {
    my $sdk = driven(\%ONE_PATH);
    my $ent = an_entity($sdk->{client}, $op);
    plan skip_all => "this SDK has no entity with a $op" unless defined $ent;
    my $declared = sub { return [{ 'name' => $_[0], 'orig' => "X-$_[0]" }] };
    $sdk->{hooks}{PrePoint} = sub {
      my $point = $_[0]{out}{point};
      @$point{qw(parts args)} = (['a', '{id}'], { 'params' => [{ 'name' => 'id', 'orig' => 'id' }],
        'query' => $declared->('filter'), 'header' => $declared->('trace'), 'cookie' => $declared->('sid') });
    };
    my $raised = sub { my ($by, @args) = @_; return eval { $by->$op(@args); 1 } ? 'sent' : $@ };
    for my $case (without_text()) {
      my ($val, $at, $kind) = @$case;
      for my $name (qw(id filter trace sid)) {
        my $err = $raised->($ent, { 'id' => 'i1', $name => $val });
        # A source given as an argument is refused earlier, as one in any field that is not binary.
        is(refusal($err), no_text("$name$at", $kind), "$name$at, a $kind")
          unless 'BinarySource' eq $kind && ref $err && 'binary_source_refused' eq $err->{code};
      }
      is(refusal($raised->($ent, { 'id' => 'i1' }, { 'headers' => { 'x-a' => $val } })), no_text("x-a$at", $kind),
        "a header of the call, a $kind");
      for my $place (qw(params query headers)) {
        $sdk->{hooks}{PreRequest} = sub { $_[0]{spec}{$place} = { %{ $_[0]{spec}{$place} }, 'v' => $val } };
        is(refusal($raised->($ent, { 'id' => 'i1' })), no_text("v$at", $kind), "what a hook puts in the $place, a $kind");
      }
      delete $sdk->{hooks}{PreRequest};
      my $held = an_entity($sdk->{client}, $op);
      $held->match_set({ 'id' => $val });
      ok(ref $held->match_get, "the entity's own match holds a $kind");
      is(refusal($raised->($held, {})), no_text("id$at", $kind), 'and a call that takes it is refused');
    }
    is_deeply($sdk->{sent}, [], 'nothing is sent');
  };
}

for my $op (qw(load remove)) {
  subtest "a call passes: test mode refuses it too, and retry does not repeat a $op" => sub {
    my @waits;
    my $has = ProjectNameConfig::shared_config()->{feature};
    my $sdk = driven(\%ONE_PATH, 'feature' => { 'test' => { 'active' => 1 },
      'cache' => { 'active' => defined $has->{cache} ? 1 : 0 },
      'retry' => { 'active' => defined $has->{retry} ? 1 : 0, 'sleep' => sub { push @waits, $_[0] } } });
    my $ent = an_entity($sdk->{client}, $op);
    plan skip_all => "this SDK has no entity with a $op" unless defined $ent;
    my $said = eval { $ent->$op({ 'q' => sub { 1 } }); 1 } ? 'answered' : refusal($@);
    is($said, no_text('q', 'CODE'), 'it is refused');
    is_deeply(\@waits, [], 'and not again');
  };
}

for my $active (1, 0) {
  SKIP: {
    my $explain = { 'on' => 1 };
    my $ent = an_entity(driven(\%ONE_PATH, 'clean' => { 'active' => $active })->{client}, 'load');
    skip 'this SDK has no entity with a load', 3 unless defined $ent;
    $ent->load(undef, { 'explain' => $explain });
    my $result = $explain->{result};
    is_deeply([$result->{resdata}, $result->{body}{items}], [$WANT, $WANT], "one path: explain holds the record, clean: $active");
    changed($_) for $result->{resdata}, $result->{body}{items};
    is_deeply($ent->data_get, $WANT, "one path: a change to an explain record does not reach the entity, clean: $active");
  }
}

{
  my $has = ProjectNameConfig::shared_config()->{feature};
  for my $wrapped (grep { '' eq $_ || defined $has->{$_} } '', 'cache', 'timeout') {
    my $cached = '' ne $wrapped && defined $has->{cache};
    my %feature = ('cache' => { 'active' => $cached ? Voxgig::Struct::JTRUE() : 0, 'ttl' => 10000 },
      'timeout' => { 'active' => 'timeout' eq $wrapped ? Voxgig::Struct::JTRUE() : 0 });
    my %reads = (
      'direct' => sub { $_[0]->direct({ 'path' => 'b' })->{data}{items} },
      'load' => sub { my $ent = an_entity($_[0], 'load'); $ent ? $ent->load->{_data} : undef },
    );
    for my $name (sort keys %reads) {
      SKIP: {
        skip 'this SDK has no entity with a load', 1
          if 'load' eq $name && !defined an_entity(driven(\%ONE_PATH)->{client}, 'load');
        # The server answers one request, so the cache gives every later answer.
        my @seen = @{ serving(200, 'application/json', $RECORD_TEXT, sub {
          my $sdk = driven(\%ONE_PATH, 'base' => $_[0], 'system' => undef, 'feature' => \%feature);
          return [map {
            my $record;
            my $texts = struct_calls('parse_json', sub { $record = $reads{$name}->($sdk->{client}) });
            my $same = Voxgig::Struct::jsonify($record) eq Voxgig::Struct::jsonify($WANT) ? 1 : 0;
            changed($record);
            [$same, scalar grep { $_ eq $RECORD_TEXT } @$texts];
          } 1 .. ($cached ? 3 : 1)];
        }) };
        is_deeply(\@seen, [map { [1, 1] } @seen],
          "a $name parses an answer once and shares it with no other" . ('' eq $wrapped ? '' : ", under $wrapped"));
      }
    }
  }
}


# === a value that holds itself ===

sub ring {
  my $one = { 'list' => [1] };
  $one->{self} = $one;
  return $one;
}

# A value a number of levels deep, and how deep one is.
sub nested {
  my ($levels) = @_;
  my $held = 'end';
  $held = { 'in' => $held } for 1 .. $levels;
  return $held;
}

sub levels {
  my ($val) = @_;
  my $levels = 0;
  for (; ref $val; $val = $val->{in}) {
    $levels++;
  }
  return $levels;
}

sub ring_text { my ($at) = @_; return no_text("$at.self", 'a circular reference') }
sub ring_form { my ($at) = @_; return qq(request_body_encode: the value of "$at" has no JSON form (a circular reference)) }

# What a client says of an option it refuses.
sub refused_option { my ($make) = @_; return eval { $make->(); 1 } ? undef : coded($@) }

sub circular {
  my ($path) = @_;
  my $name = ProjectNameConfig::shared_config()->{main}{name};
  return "options_invalid: $name: the $path.self option is a circular reference";
}

sub seeded {
  my ($record) = @_;
  return refused_option(sub { ProjectNameSDK->test({ 'entity' => { 'thing' => { 'a' => $record } } }) });
}

# Every entity the client makes of one argument.
sub entities {
  my ($sdk, $arg) = @_;
  my $found = ProjectNameTestRunner::accessors($sdk);
  return map { my $accessor = $found->{$_}; $sdk->$accessor($arg) } sort keys %$found;
}

# A client whose calls each take an id in their path, and an entity for them.
sub by_id {
  my ($op) = @_;
  my $sdk = driven(\%ONE_PATH);
  $sdk->{hooks}{PrePoint} = sub {
    @{ $_[0]{out}{point} }{qw(parts args)} = (['a', '{id}'], { 'params' => [{ 'name' => 'id', 'orig' => 'id' }] });
  };
  return ($sdk, an_entity($sdk->{client}, $op));
}

subtest 'a value that holds itself: an entity keeps it, up to there' => sub {
  my $client = ProjectNameSDK->test;
  my $ent = an_entity($client);
  plan skip_all => 'this SDK has no entity' unless defined $ent;
  my $given = ring();
  for my $name (qw(data match)) {
    my ($set, $get) = ("${name}_set", "${name}_get");
    $ent->$set($given);
    $given->{late} = $ent->$get->{mine} = 1;
    my $held = $ent->$get;
    is_deeply([sort keys %$held], ['list', 'self'], "its $name is a copy of its own");
    ok(ProjectNameUtilities::is_loop($held->{self}), "its $name ends where the value holds itself");
    delete $given->{late};
    is($given->{self}, $given, 'and the value itself stays as it was');
  }
  my @held = ($ent->{_data}, $ent->{_match}, $ent->data_get, $ent->match_get);
  Scalar::Util::weaken($_) for @held;
  undef $ent;
  is(scalar(grep { defined } @held), 0, 'nothing of it stays once the entity is let go');
  ok(ProjectNameUtilities::is_loop($_->match_get->{self}), $_->get_name . ': the match of its accessor')
    for entities($client, $given);
};

for my $op (sort keys %SINGLE) {
  subtest "a value that holds itself: a $op that would send it is refused by name" => sub {
    my ($sdk, $any) = by_id($op);
    plan skip_all => "this SDK has no entity with a $op" unless defined $any;
    for my $case (
      ['the call', $op =~ /load|remove/ ? ring_text('more') : ring_form('more.self'), { 'id' => 'i1', 'more' => ring() }],
      ['the path', ring_text('id'), { 'id' => ring() }],
      ['ctrl', ring_text('x-a'), { 'id' => 'i1' }, { 'headers' => { 'x-a' => ring() } }],
      ["the entity's data", ring_text('id'), {}, {}, 'data_set'],
      ["the entity's match", ring_text('id'), {}, {}, 'match_set'],
    ) {
      my ($name, $want, $args, $ctrl, $set) = @$case;
      my $ent = an_entity($sdk->{client}, $op);
      $ent->$set({ 'id' => ring() }) if defined $set;
      is(eval { $ent->$op($args, $ctrl // {}); 1 } ? 'sent' : refusal($@), $want, $name);
    }
    is_deeply($sdk->{sent}, [], 'nothing is sent');
  };

  subtest "a value that holds itself: a $op that does not send it succeeds" => sub {
    my ($sdk, $ent) = by_id($op);
    plan skip_all => "this SDK has no entity with a $op" unless defined $ent;
    $ent->data_set(ring());
    $ent->match_set(ring());
    $ent->$op({ 'id' => 'i1' });
    is(scalar @{ $sdk->{sent} }, 1, 'it is sent');
  };

  subtest "a value that holds itself: what is written of a $op ends" => sub {
    my ($sdk, $ent) = by_id($op);
    plan skip_all => "this SDK has no entity with a $op" unless defined $ent;
    my $explain = { 'mine' => ring(), 'all' => linked() };
    my $failed = eval { $ent->$op({ 'id' => 'i1', 'more' => linked() }, { 'explain' => $explain }); 1 } ? undef : $@;
    $ent->data_set(ring());
    my $json = JSON::PP->new->allow_blessed->convert_blessed;
    for my $case (['the error', $failed], ['the explain record', $explain], ['the context', $sdk->{ctx}],
      ['the entity', $ent]) {
      my ($name, $written) = @$case;
      like($json->encode($written), qr/circular/, $name);
    }
    like($ent->to_string, qr/\[circular\]/, "the entity's text");
  };
}

subtest 'a value that holds itself: a raw request that would send it is refused by name' => sub {
  my $sdk = driven(\%ONE_PATH);
  for my $case (
    [ring_form('self'), { 'method' => 'POST', 'body' => ring() }],
    [ring_text('q'), { 'query' => { 'q' => ring() } }],
    [ring_text('v'), { 'path' => 'x/{v}', 'params' => { 'v' => ring() } }],
    [ring_text('h'), { 'headers' => { 'h' => ring() } }],
    [ring_text('h'), { 'ctrl' => { 'headers' => { 'h' => ring() } } }],
  ) {
    my ($want, $args) = @$case;
    my %args = ('path' => 'x', %$args);
    my $where = join ' and ', sort keys %$args;
    is(refusal($sdk->{client}->direct(\%args)->{err}), $want, "direct: $where");
    is(eval { $sdk->{client}->prepare(\%args); 1 } ? 'prepared' : refusal($@), $want, "prepare: $where");
  }
  is(refusal($sdk->{client}->graphql('query($v: V) { a(v: $v) }', { 'v' => ring() })->{err}),
    ring_form('variables.v.self'), 'graphql: variables');
  is_deeply($sdk->{sent}, [], 'nothing is sent');
};

subtest 'a value that holds itself: an option is refused by name' => sub {
  my $feature = $ProjectNameOption::OPTION{feature}{path};
  for my $case (
    ["$feature.mine.held", $feature, { 'mine' => { 'held' => ring() } }],
    ["$feature.0.held", $feature, [{ 'name' => 'mine', 'held' => ring() }]],
    map { [$ProjectNameOption::OPTION{$_}{path}, $ProjectNameOption::OPTION{$_}{path}, ring()] } sort keys %ProjectNameOption::OPTION
  ) {
    my ($at, $path, $val) = @$case;
    my $opts = {};
    ProjectNameTestRunner::place($opts, $path, $val);
    is(refused_option(sub { ProjectNameSDK->new($opts) }), circular($at), $at);
  }
};

subtest 'a value that holds itself: a seed is refused by name' => sub {
  is(seeded(ring()), circular(ProjectNameOption::feature_path('test', 'entity') . '.thing.a'), 'the client is not made');
};

subtest '200 levels work everywhere' => sub {
  my $given = { 'id' => 'i1', 'deep' => nested(200) };
  is(seeded($given), undef, 'a seed');
  my $sdk = driven(\%ONE_PATH);
  for my $ent (entities($sdk->{client}, $given)) {
    my $made = $ent->match_get;
    $ent->match_set($given);
    $ent->data_set($given);
    is_deeply([map { levels($_->{deep}) } $made, $ent->match_get, $ent->data_get], [200, 200, 200], $ent->get_name);
  }
  SKIP: {
    my $ent = an_entity($sdk->{client}, 'create');
    skip 'this SDK has no entity with a create', 1 unless defined $ent;
    $ent->create($given);
    is(scalar(() = $sdk->{sent}[0] =~ /\{"in":/g), 200, 'a body');
  }
};


# === event stream ===

# A server that answers with an event stream where the model gives JSON: its
# text is the record.
my $EVENTS = 'text/event-stream';
my $TEXT = "event: ping\ndata: {\"id\": \"\x{e9}1\"}\n\ndata: [DONE]\n\n";

# What $run answers for the base URL of a server that answers one request so,
# from a child: perl serves nothing while it waits. With $more headers the
# text is no end: the server waits for the client to go, unless it is to close.
sub serving {
  my ($status, $type, $text, $run, $more) = @_;
  my $listen = IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => 0,
    Listen => 1, Proto => 'tcp', ReuseAddr => 1, Timeout => 30) or die "listen: $!";
  my $base = 'http://127.0.0.1:' . $listen->sockport;
  my $pid = fork();
  die "fork: $!" unless defined $pid;
  if (0 == $pid) {
    my $conn = $listen->accept or POSIX::_exit(1);
    my ($asked, $length) = ('', 0);
    while (defined(my $line = <$conn>)) {
      last if $line eq "\r\n";
      ($asked) = split / /, $line if '' eq $asked;
      $length = $1 if $line =~ /\Acontent-length:\s*(\d+)/i;
    }
    read($conn, my $body, $length) if $length;
    utf8::encode($text) unless defined $more;
    my $frame = $more // "Connection: close\r\n";
    print {$conn} "HTTP/1.1 $status X\r\nX-Asked: $asked\r\nContent-Type: $type\r\n$frame\r\n$text";
    $conn->flush;
    IO::Select->new($conn)->can_read(5) if defined $more && $more !~ /\AConnection: close/;
    close $conn;
    # Windows forks a thread, where _exit ends the whole test process.
    $^O eq 'MSWin32' ? exit(0) : POSIX::_exit(0);
  }
  close $listen;
  my $out = $run->($base);
  waitpid($pid, 0);
  return $out;
}

sub events_client {
  my (%options) = @_;
  return ProjectNameSDK->new(ProjectNameTestRunner::at_path({ 'base' => 'http://h',
    'auth' => { 'active' => 0 }, %options }));
}

sub events_ran {
  my ($opname, $status, $type, $text, %options) = @_;
  my $more = delete $options{more};
  my $sdk = events_client(%options);
  my $u = $sdk->get_utility;
  my $ctx = $u->{make_context}->({ 'opname' => $opname, 'client' => $sdk, 'utility' => $u }, $sdk->get_root_ctx);
  $ctx->{point} = { 'response' => { 'kind' => 'json', 'media' => 'application/json' },
    'transform' => { 'res' => '`body.item`' } };
  return serving($status, $type, $text, sub {
    $ctx->{spec} = spec_of('base' => $_[0], 'path' => 'thing', 'method' => 'POST');
    for my $step (qw(make_request make_response make_result)) {
      my (undef, $err) = $u->{$step}->($ctx);
      die $err if $err;
    }
    return $ctx;
  }, $more);
}

for my $opname (qw(load create update patch remove)) {
  my $result = events_ran($opname, 200, $EVENTS, $TEXT)->{result};
  is_deeply([$result->{ok}, $result->{err}, $result->{text}, $result->{resdata}], [1, undef, $TEXT, { '$body' => $TEXT }],
    "event stream: its text is the record of a $opname, which no response transform reads");
}

for my $case (
  [sub { die "malformed JSON string, neither tag, array\n" }, undef],
  [sub { die "cut off\n" }, 'response_body_read'],
  [sub { die ProjectNameError->new('boom', 'boom') }, 'boom'],
) {
  my ($json, $code) = @$case;
  my $sdk = events_client('system' => { 'fetch' => sub {
    return ({ 'status' => 200, 'headers' => { 'content-type' => $EVENTS }, 'json' => $json, 'body' => $TEXT }, undef);
  } });
  my $u = $sdk->get_utility;
  my $ctx = $u->{make_context}->({ 'opname' => 'load', 'client' => $sdk, 'utility' => $u }, $sdk->get_root_ctx);
  $ctx->{spec} = spec_of('base' => 'http://h', 'path' => 'thing');
  $u->{$_}->($ctx) for qw(make_request make_response make_result);
  my $result = $ctx->{result};
  is_deeply([$result->{err} && $result->{err}{code}, $result->{resdata}], [$code, $code ? undef : { '$body' => $TEXT }],
    'event stream: a json that fails leaves the text only where it failed at the text (' . ($code // 'JSON') . ')');
}

for my $type ("$EVENTS; charset=utf-8", 'TEXT/Event-Stream', "$EVENTS;x=y") {
  is_deeply(events_ran('create', 200, $type, $TEXT)->{result}{resdata}, { '$body' => $TEXT },
    "event stream: $type is one");
}

{
  my $result = events_ran('load', 200, $EVENTS, '')->{result};
  is_deeply([$result->{ok}, $result->{resdata}], [1, { '$body' => '' }], 'event stream: an empty one is an empty text');
  $result = events_ran('load', 204, $EVENTS, '')->{result};
  is_deeply([$result->{ok}, $result->{resdata}], [1, undef], 'event stream: a 204 has none');
}

# A server may send plain JSON under this type, which has always given its record.
is_deeply(events_ran('load', 200, $EVENTS, '{"item": {"id": "e1"}}')->{result}{resdata}, { 'id' => 'e1' },
  'event stream: a body that is one JSON value is its record, not a text');

for my $case (['list', 200, $EVENTS, 'response_content_type'], ['load', 200, 'text/html', 'response_content_type'],
  ['load', 200, 'text/plain', 'response_content_type'], ['load', 401, $EVENTS, 'request_status']) {
  my ($opname, $status, $type, $code) = @$case;
  my $result = events_ran($opname, $status, $type, $TEXT)->{result};
  is_deeply([$result->{ok}, $result->{err}{code}], [0, $code], "event stream: a $opname of $status $type keeps its error");
  like($result->{err}{msg}, qr/body: event: ping/, 'event stream: the error quotes the body');
}

{
  my %options = ('limit' => { 'buffer' => 64 });
  is_deeply(events_ran('load', 200, $EVENTS, 'x' x 64, %options)->{result}{resdata}, { '$body' => 'x' x 64 },
    'event stream: one within limit.buffer is kept');
  my $err = events_ran('load', 200, $EVENTS, 'x' x 65, %options)->{result}{err};
  is(is_sdk_error($err) ? $err->{code} : $err, 'response_too_large', 'event stream: a longer one is refused');
}

# The server sends one byte past the bound, or a longer length alone.
{
  my $long = 'x' x 65;
  my $packed = Compress::Zlib::memGzip($long);
  for my $case ([$long, ''], ["41\r\n$long\r\n", "Transfer-Encoding: chunked\r\n"],
    ['', "Content-Length: 65\r\n"],
    [$packed, "Content-Encoding: gzip\r\nContent-Length: " . (1 + length $packed) . "\r\n"]) {
    my ($sent, $more) = @$case;
    my $began = Time::HiRes::time();
    my $ran = events_ran('load', 200, $EVENTS, $sent, 'limit' => { 'buffer' => 64 }, 'more' => $more);
    my $err = $ran->{result}{err};
    my $kind = $more =~ /\A([^:]*)/ && length $1 ? lc $1 : 'no length';
    is(is_sdk_error($err) ? $err->{code} : $err, 'response_too_large', "event stream: a long one with $kind is refused");
    ok(Time::HiRes::time() - $began < 3, "event stream: a long one with $kind is refused before it ends");
  }
}

{
  my $secret = 'PIPELINE-STREAM-a1b2c3d4e5f6';
  my $ctx = events_ran('load', 200, $EVENTS, "data: $secret\n\n",
    'clean' => { 'values' => [$secret], 'mask' => '[redacted]' });
  is_deeply($ctx->{utility}{clean}->($ctx, $ctx->{result}{body}), { '$body' => "data: [redacted]\n\n" },
    'event stream: a cleaned copy masks a secret in it, and calls it no file');
}

{
  my $direct = sub {
    return serving(@_, sub {
      return events_client('base' => $_[0])->direct(
        { 'method' => 'POST', 'path' => 'thing', 'body' => { 'stream' => 1 } });
    });
  };
  for my $text ($TEXT, '') {
    my $res = $direct->(200, "$EVENTS; charset=utf-8", $text);
    utf8::decode(my $read = $res->{text});
    is_deeply([$res->{ok}, $res->{data}, $read, $res->{err}], [1, $text, $text, undef],
      'event stream: direct answers its text as the data');
  }
  is_deeply($direct->(200, $EVENTS, '{"id": "e1"}')->{data}, { 'id' => 'e1' },
    'event stream: direct answers one JSON value as before');
  for my $case ([200, 'text/html', 'response_content_type'], [401, $EVENTS, 'request_status']) {
    my ($status, $type, $code) = @$case;
    my $res = $direct->($status, $type, $TEXT);
    is_deeply([$res->{ok}, $res->{err}{code}, $res->{err}{status}], [0, $code, $status],
      "event stream: direct keeps the error of $status $type");
  }
}

for my $case ([{ 'type' => 'NOT_FOUND', 'message' => 'No such thing' }, 'request_notfound', 1],
  [{ 'extensions' => { 'code' => 'THROTTLED' }, 'message' => 'Too fast' }, 'request_ratelimit', 0],
  [{ 'message' => 'No kind' }, 'request_graphql', 0]) {
  my ($first, $code, $missing) = @$case;
  my $answer = JSON::PP->new->encode({ 'data' => undef, 'errors' => [$first] });
  my $res = serving(200, 'application/json', $answer, sub {
    return events_client('base' => $_[0])->graphql('query { a }');
  });
  my $err = $res->{err};
  is_deeply([$res->{ok}, $err->code, $err->status, $err->not_found, "$err"],
    [0, $code, 200, $missing, "ProjectNameSDK: graphql: $first->{message}"],
    "a failed GraphQL request gives the code of the kind its server names: $code");
}


# === an answer that breaks off ===

# A connection that ends in the middle of an answer. Each form of its end: the
# headers, what is sent of the body, and whether that is all of it.
{
  my $lines = "data: one\n\n" x 40;
  my $title = join ' ', 1 .. 200;
  my @kinds = (
    ['a JSON answer', 'application/json', qq({"id": "mock01", "title": "$title"}), { 'kind' => 'json' },
      { 'id' => 'mock01', 'title' => $title }],
    ['an event stream', $EVENTS, $lines, { 'kind' => 'json' }, { '$body' => $lines }],
    ['a declared text', 'text/csv', $lines, { 'kind' => 'raw', 'media' => 'text/csv' }, { '$body' => $lines }],
  );
  my $half = sub { substr $_[0], 0, int(length($_[0]) / 2) };
  my $chunk = sub { sprintf "%x\r\n%s\r\n", length $_[0], $_[0] };
  my @ends = (
    ['at its length', sub { ('Content-Length: ' . length $_[0], $_[0], 1) }],
    ['at its last chunk', sub { ('Transfer-Encoding: chunked', $chunk->($_[0]) . "0\r\n\r\n", 1) }],
    ['with its gzip data', sub { ('Content-Encoding: gzip', Compress::Zlib::memGzip($_[0]), 1) }],
    ['with its deflate data', sub { ('Content-Encoding: deflate', Compress::Zlib::compress($_[0]), 1) }],
    ['short of its length', sub { ('Content-Length: ' . length $_[0], $half->($_[0]), 0) }],
    ['between two chunks', sub { ('Transfer-Encoding: chunked', $chunk->($_[0]), 0) }],
    ['inside a chunk', sub { ('Transfer-Encoding: chunked', $half->($chunk->($_[0])), 0) }],
    ['inside its gzip data', sub { ('Content-Encoding: gzip', $half->(Compress::Zlib::memGzip($_[0])), 0) }],
    ['inside its deflate data', sub { ('Content-Encoding: deflate', $half->(Compress::Zlib::compress($_[0])), 0) }],
  );
  my $sdk = sub {
    return events_client('base' => $_[0],
      'feature' => { 'retry' => { 'active' => 0 }, 'cache' => { 'active' => 0 } });
  };
  for my $kind (@kinds) {
    my ($name, $type, $text, $response, $body) = @$kind;
    # Only an SDK with an operation that answers a text carries its reader.
    next if 'raw' eq $response->{kind} && !$sdk->('')->get_utility->{codec}{raw};
    for my $end (@ends) {
      my ($form, $ending) = @$end;
      my ($more, $sent, $whole) = $ending->($text);
      $more = "Connection: close\r\n$more\r\n";
      my $result = serving(200, $type, $sent, sub {
        my $client = $sdk->($_[0]);
        my $u = $client->get_utility;
        my $ctx = $u->{make_context}->({ 'opname' => 'load', 'client' => $client, 'utility' => $u },
          $client->get_root_ctx);
        $ctx->{point} = { 'response' => $response };
        $ctx->{spec} = spec_of('base' => $_[0], 'path' => 'a', 'method' => 'GET');
        $u->{$_}->($ctx) for qw(make_request make_response);
        return $ctx->{result};
      }, $more);
      is_deeply([$result->{ok}, defined $result->{err} ? 0 : 1, $whole ? $result->{body} : undef],
        [$whole, $whole, $whole ? $body : undef], "$name that ends $form " . ($whole ? 'is read' : 'is an error'));
      next if $whole;
      my $res = serving(200, $type, $sent, sub { $sdk->($_[0])->direct({ 'path' => 'a' }) }, $more);
      is_deeply([$res->{ok}, defined $res->{err} ? 0 : 1], [0, 0], "$name that ends $form: direct says so too");
    }
  }
}

# A server hears the method a call asks for, and a HEAD's answer states a length but has no body.
{
  my @methods = qw(HEAD OPTIONS PURGE);
  my $ask = sub {
    my ($method, $base) = @_;
    return events_client('base' => $base, 'allow' => { 'method' => \@methods },
      'feature' => { 'retry' => { 'active' => 0 }, 'cache' => { 'active' => 0 } })
      ->direct({ 'path' => 'a', 'method' => $method });
  };
  for my $method (@methods) {
    my $data = 'HEAD' eq $method ? undef : { 'id' => 'e1' };
    my $res = serving(200, 'application/json', $data ? '{"id":"e1"}' : '', sub { $ask->($method, $_[0]) },
      "Connection: close\r\nContent-Length: 11\r\n");
    is_deeply([$res->{ok}, $res->{status}, $res->{headers}{'x-asked'}, $res->{data}], [1, 200, $method, $data],
      "a direct request goes out as $method");
  }
  my $res = $ask->('TRACE', 'http://127.0.0.1');
  is_deeply([$res->{ok}, $res->{err}{code}], [0, 'spec_method_allow'], 'a method the client does not allow is refused');
  like($res->{err}{msg}, qr/"HEAD,OPTIONS,PURGE"/, 'by the names it does');
}

# A text whose body dies in the middle, as a supplied transport's may.
for my $case (['response_body_read', 0], ['request_aborted', 1]) {
  my ($code, $cancel) = @$case;
  my ($cancelled, @chunks) = (0, 'data: ');
  my $sdk = events_client();
  my $ctx = $sdk->get_utility->{make_context}->({ 'opname' => 'load', 'client' => $sdk,
    'utility' => $sdk->get_utility, 'ctrl' => { 'signal' => sub { $cancelled } } }, $sdk->get_root_ctx);
  my (undef, $err) = ProjectNameUtilities::read_text($ctx, ProjectNameResponse->new({ 'status' => 200,
    'headers' => {}, 'body' => sub { return shift @chunks if @chunks; $cancelled = $cancel; die "gone\n" } }));
  is_deeply([$err->{code}, $err->cause], [$code, $cancel ? undef : "gone\n"], "a text whose read fails is $code");
}

done_testing();
