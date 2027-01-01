# ProjectName SDK binary feature: what the suites of its links and uploads share
#
# Far ends on real sockets, and files to read and send, for what the shared cases cannot
# say: streams, disks, lost connections, signals and hooks. This SDK waits for each
# answer, so another process gives it.

use strict;
use warnings;

use Cwd ();
use Digest::SHA ();
use File::Basename ();
use File::Temp ();
use IO::Select ();
use IO::Socket::INET ();
use List::Util ();
use POSIX ();
use Scalar::Util ();
use Socket ();
use Storable ();
use Symbol ();
use Time::HiRes ();

my $__dir;
BEGIN {
  $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__));
  require "$__dir/corpus_support.pm";
}

package ProjectNameBinaryFar;

our ($SIZE, $ETAG, $BLOCK) = (70000, '"v1"', $ProjectNameBinaryCorpus::BLOCK);
our $FILE = substr $BLOCK x 2, 0, $SIZE;
our $HUGE = 64 << 20;
# How much of a file of 64 MB may be held at once.
our $MOST = 4 << 20;


# A request at a far end, and its answer.
package ProjectNameBinaryFarExchange;

# What a far end stops with where its client has gone.
our $GONE = "the client has gone\n";

sub new {
  my ($class, $sock) = @_;
  my $self = bless { sock => $sock, lost => '', headers => {} }, $class;
  @$self{qw(method path)} = split ' ', $self->_line;
  while ('' ne (my $line = $self->_line)) {
    my ($name, $value) = split /:\s*/, $line, 2;
    my $held = $self->{headers}{ lc $name };
    $self->{headers}{ lc $name } = defined $held ? "$held, $value" : $value;
  }
  # None where the body comes in chunks.
  $self->{length} = $self->{headers}{'content-length'};
  # Node's server and nginx refuse a request that states both.
  if (defined $self->{length} && defined $self->{headers}{'transfer-encoding'}) {
    $self->say(400);
    die $GONE;
  }
  return $self;
}

sub _line {
  my ($self) = @_;
  local $/ = "\r\n";
  my $line = readline $self->{sock};
  die $GONE unless defined $line;
  chomp $line;
  return $line;
}

sub _bytes {
  my ($self, $size) = @_;
  die $GONE unless $size == (CORE::read($self->{sock}, my $bytes, $size) // 0);
  return $bytes;
}

# What the client sends, a piece at a time, or the first `$most` bytes of it.
sub each_piece {
  my ($self, $take, $most) = @_;
  return $take->($self->{body}) if defined $self->{body};
  if ('chunked' eq ($self->{headers}{'transfer-encoding'} // '')) {
    while (my $size = hex $self->_line) {
      $take->($self->_bytes($size));
      $self->_bytes(2);
    }
    return $self->_line;
  }
  $self->{left} //= $self->{length} // 0;
  my $rest = defined $most && $most < $self->{left} ? $self->{left} - $most : 0;
  while ($rest < $self->{left}) {
    my $room = $self->{left} - $rest;
    my $piece = $self->_bytes($room < 65536 ? $room : 65536);
    $self->{left} -= length $piece;
    $take->($piece);
  }
  return;
}

sub read {
  my ($self) = @_;
  my $all = '';
  $self->each_piece(sub { $all .= $_[0] });
  return $self->{body} = $all;
}

sub head {
  my ($self, $status, $headers, $body) = @_;
  my %all = (connection => 'close', %{ $headers || {} });
  return if 'answer' eq $self->{lost};
  return $self->_send("HTTP/1.1 $status X\r\n" . join('', map { "$_: $all{$_}\r\n" } sort keys %all) . "\r\n"
    . $self->_kept($body // ''));
}

# In one write, as a second can be lost where the connection closes on a body unread.
sub say {
  my ($self, $status, $headers, $body) = @_;
  $body //= '';
  $self->head($status // 200, { 'content-length' => length $body, %{ $headers || {} } }, $body);
  return 1;
}

sub write {
  my ($self, $bytes) = @_;
  return if 'answer' eq $self->{lost};
  return $self->_send($self->_kept($bytes));
}

sub _kept {
  my ($self, $bytes) = @_;
  return '' eq $self->{lost} ? $bytes : substr $bytes, 0, 1;
}

sub _send {
  my ($self, $bytes) = @_;
  print { $self->{sock} } $bytes or die $GONE;
  return;
}

# Loses the `answer` to this request, or the `rest` of it after its body's first byte.
sub lose { $_[0]->{lost} = $_[1]; return }

# Waits for the client to close its connection, and says whether it did.
sub gone {
  my ($self) = @_;
  return IO::Select->new($self->{sock})->can_read(20) && !sysread($self->{sock}, my $more, 1) ? 1 : 0;
}


# Far ends that one process answers for, a request at a time. It begins with all that this
# object holds, and gives back what it has of its `state` when that is asked for.
package ProjectNameBinaryFarEnds;

# Begins with a way to answer at each of its doors, where `$at` names them by their ports.
sub begin {
  my ($class, $self, $answers, $at) = @_;
  bless $self, $class;
  @$self{qw(answers dir state)} = ($answers, File::Temp->newdir, { asked => [], took => [], wrong => [],
    %{ $self->{state} || {} } });
  $self->{doors} = [map {
    IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => 0, Listen => 16, Proto => 'tcp') or die "listen: $!";
  } @$answers];
  # Room for a whole answer, as a client can ask again before it has read it.
  $_->sockopt(Socket::SO_SNDBUF(), 1 << 18) for @{ $self->{doors} };
  $at->($self, map { $_->sockport } @{ $self->{doors} });
  $self->_begin;
  return $self;
}

# Runs what a case does with them, in which they must find nothing wrong themselves.
sub serve {
  my ($self, $run) = @_;
  my $done = eval { $run->($self); 1 };
  my $err = $@;
  my $wrong = eval { $self->state->{wrong} } || ["$@"];
  $self->finish;
  Test::More::is_deeply($wrong, [], 'nothing fails at a far end');
  die $err unless $done;
  return;
}

sub _begin {
  my ($self) = @_;
  socketpair my $mine, my $its, Socket::AF_UNIX(), Socket::SOCK_STREAM(), Socket::PF_UNSPEC() or die "socketpair: $!";
  my $pid = fork;
  die "fork: $!" unless defined $pid;
  if ($pid) {
    @$self{qw(pid line)} = ($pid, $mine);
    return;
  }
  close $mine;
  $SIG{PIPE} = 'IGNORE';
  my $open = IO::Select->new($its, @{ $self->{doors} });
  # Whoever asks what came has sent all of it before.
  while (my @doors = grep { $_ != $its } $open->can_read) {
    $self->_serve($_) for @doors;
  }
  print {$its} Storable::freeze($self->{state});
  close $its;
  POSIX::_exit(0);
}

sub _serve {
  my ($self, $door) = @_;
  my $sock = $door->accept or return;
  my $got;
  my $doors = $self->{doors};
  my ($answer) = @{ $self->{answers} }[grep { $door == $doors->[$_] } 0 .. $#$doors];
  my $served = eval { $self->$answer($got = ProjectNameBinaryFarExchange->new($sock)); 1 };
  push @{ $self->{state}{wrong} }, "$@" unless $served || $ProjectNameBinaryFarExchange::GONE eq $@;
  delete $got->{sock} if $got;
  close $sock;
  return;
}

# Ends the process that answers, and takes what it has.
sub _end {
  my ($self) = @_;
  my $line = delete $self->{line} or die "what answers was ended before\n";
  shutdown $line, 1;
  my $told = do { local $/; <$line> };
  $self->_reap;
  $self->{state} = Storable::thaw($told) or die "what answers was lost\n";
  return;
}

sub _reap {
  my ($self) = @_;
  local $?;
  waitpid delete $self->{pid}, 0;
  return;
}

sub finish {
  my ($self) = @_;
  # What a case gave can hold the far ends.
  delete @$self{ 'line', grep { 'CODE' eq ref $self->{$_} } keys %$self };
  return unless $self->{pid};
  kill 'KILL', $self->{pid};
  return $self->_reap;
}

# Changes something of what answers, which begins anew with it.
sub _change {
  my ($self, $change) = @_;
  $self->_end;
  $change->() if $change;
  $self->_begin;
  return $self->{state};
}

# All that came so far, with what a far end put there itself.
sub state { return $_[0]->_change }

# A signal, and what gives it, in either process.
sub signal {
  my ($self) = @_;
  my $file = "$self->{dir}/stop";
  unlink $file;
  return sub { -e $file };
}

sub stop {
  my ($self) = @_;
  open my $fh, '>', "$self->{dir}/stop" or die "stop: $!";
  return 1;
}


# A slot whose links one far end, the API, hands out, and the storage that they lead to
# on another host.
package ProjectNameBinaryFarWorld;

our @ISA = ('ProjectNameBinaryFarEnds');

my ($TRUE, $JSON) = ($ProjectNameBinarySupport::TRUE, $ProjectNameBinarySupport::JSON);
my $OCTET = 'application/octet-stream';

# What stands for the slot of a link that no operation hands out.
our $NONE = { entity => '', slot => '', op => '', point => { links => [] }, way => 'read', kind => '' };

# Runs with the slot's links stated as `$more` says, or as the model does.
sub with {
  my ($class, $ref, $more, $run) = @_;
  my $fact = { url => 'link.href', expires => 'link.until', method => 'link.method', headers => 'link.headers',
    slot => $ref->{slot}, dir => $ref->{way}, %{ $more || {} } };
  my $facts = [$more ? { map { ($_ => $fact->{$_}) } grep { defined $fact->{$_} } keys %$fact }
    : grep { $ref->{slot} eq $_->{slot} && $ref->{way} eq $_->{dir} } @{ $ref->{point}{links} }];
  my $serve = sub { $class->new($ref, $facts)->serve($run) };
  return $serve->() if $ref == $NONE;
  ProjectNameBinarySupport::stating($ref, $facts, $serve);
  return;
}

sub new {
  my ($class, $ref, $facts) = @_;
  return $class->begin({ ref => $ref, facts => $facts, state => { links => 0 } },
    [\&answer_api, \&answer_far, \&_pass], sub {
      my ($self, $api, $far, $hop) = @_;
      @$self{qw(api far hop)} = ("http://127.0.0.1:$api", "http://localhost:$far", "127.0.0.1:$hop");
    });
}

# What the nth link states beside its URL, and what answers a far end's nth request in
# place of its usual answer, where it says that it does.
sub states { my ($self, $what) = @_; return $self->_change(sub { $self->{states} = $what }) }
sub hands { my ($self, $what) = @_; return $self->_change(sub { $self->{hands} = $what }) }
sub holds { my ($self, $what) = @_; return $self->_change(sub { $self->{holds} = $what }) }

sub asked { return $_[0]->state->{asked} }
sub took { return $_[0]->state->{took} }

# Forgets what has come so far, the links handed out, and what else is named.
sub clear {
  my ($self, @more) = @_;
  $self->_change(sub { delete @{ $self->{state} }{@more}; @{ $self->{state} }{qw(asked took links)} = ([], [], 0) });
  return;
}

# How many requests the API had, and the storage.
sub counts {
  my ($self) = @_;
  my $state = $self->state;
  return [map { scalar @{ $state->{$_} } } qw(asked took)];
}

# The links that the storage was asked at, by their number.
sub sigs {
  my ($self) = @_;
  my $stem = ProjectNameBinarySupport::signature('');
  return join ',', map { $_->{path} =~ /\Q$stem\E([0-9]+)/ ? $1 : '' } @{ $self->took };
}

# How many requests to the API bring a link: none for a record that stated it.
sub asks { return 'record' eq $_[0]->{ref}{kind} ? 0 : 1 }

sub client {
  my ($self, $binary, $features, $opts) = @_;
  return ProjectNameBinaryFar::client($self->{api}, $binary, $features, ProjectNameBinarySupport::credentialed($opts));
}

# A client in test mode, whose slot holds the file.
sub offline {
  my ($self, $net) = @_;
  my $ref = $self->{ref};
  my ($match) = ProjectNameBinarySupport::needs($ref->{point});
  return ProjectNameSDK->test({ net => $net || {}, entity => { $ref->{entity} => { p1 => { %$match, id => 'p1' } } },
    binary => { $ref->{entity} => { p1 => { $self->_name => { data => $FILE, type => $self->media } } } } },
    ProjectNameTestRunner::at_path({ feature => { binary => { active => $TRUE } } }));
}

# What the slot holds in test mode.
sub stored {
  my ($self, $client) = @_;
  my ($mock) = grep { 'test' eq $_->{name} } @{ $client->{features} };
  return $mock->slots->{ $self->{ref}{entity} }{p1}{ $self->_name };
}

# An entity that has what the slot's link comes from, and the slot's handle. The call
# that answers a record is no part of a case.
sub on {
  my ($self, $client, $slot) = @_;
  my $ref = $self->{ref};
  my ($accessor, $op) = @$ref{qw(accessor op)};
  my $ent = $client->$accessor();
  if ('record' eq $ref->{kind}) {
    my (undef, $data) = ProjectNameBinarySupport::needs($ref->{point});
    my $got = $ent->$op({ %$data, id => 'p1' });
    $ent = 'ARRAY' eq ref $got ? $got->[0] : $got;
    $self->_change(sub { $self->{state}{asked} = [] });
  }
  else {
    $ent->data_set(ProjectNameBinarySupport::held($ref));
    $ent->match_set(ProjectNameBinarySupport::held($ref));
  }
  my $name = $ref->{slot};
  return ($ent, $slot ? ProjectNameBinaryHandle->new($ent, { $name => $slot }, $name)
    : ProjectNameBinarySupport::bound($ent, $ref));
}

# The type that the model states for the file, a pattern filled in.
sub media {
  my ($self) = @_;
  my $stated = $self->{facts}[0]{media};
  return defined $stated && !ref $stated ? $stated =~ s{\*/\*}{$OCTET}r =~ s{/\*}{/x-take}r : $OCTET;
}

sub _name { return '' eq $_[0]->{ref}{slot} ? '$body' : $_[0]->{ref}{slot} }

sub answer_api {
  my ($self, $got) = @_;
  return $self->answer_far($got) if 0 == index $got->{path}, '/files/';
  my $n = push @{ $self->{state}{asked} }, $got;
  return if $self->{hands} && $self->{hands}->($n, $got);
  $got->read;
  my $ref = $self->{ref};
  my $ends = ProjectNameBinarySupport::completing($ref);
  my $point = $ends && _at($ends, $got->{path}) ? $ends : $ref->{point};
  my ($match) = ProjectNameBinarySupport::needs($point);
  my $record = { %$match, id => 'p1' };
  my $headers = {};
  if ($point == $ref->{point}) {
    my $link = ++$self->{state}{links};
    my $beside = $self->_beside($record);
    $headers = { %$beside, %{ ProjectNameBinarySupport::linked($record, $self->{facts}[0], {
      url => "$self->{far}/files/take?sig=" . ProjectNameBinarySupport::signature($link), part => "part-$link",
      %{ $self->{states} ? $self->{states}->($link) || {} : {} } }) } };
    $record = [$record] if 'list' eq $ref->{op};
  }
  my $said = ProjectNameBinaryCorpus::recorded($point, $record, $headers);
  return $got->say(200, $said->{headers}, Voxgig::Struct::jsonify($said->{body}{json}, { indent => 0 }));
}

# The links to the files of other slots, which one record can hold as well. They lead
# nowhere.
sub _beside {
  my ($self, $record) = @_;
  my $ref = $self->{ref};
  my @others = grep { $_->{slot} ne $ref->{slot} } @{ $ref->{point}{links} };
  return { map { %{ ProjectNameBinarySupport::linked($record, $_, { url => "$self->{far}/none" }) } } @others };
}

sub _at {
  my ($point, $path) = @_;
  my (undef, @sent) = split m{/}, $path =~ s/\?.*//sr, -1;
  my @parts = @{ $point->{parts} };
  return @sent == @parts && !grep { $parts[$_] !~ /\A\{/ && $parts[$_] ne $sent[$_] } 0 .. $#parts;
}

sub answer_far {
  my ($self, $got) = @_;
  my $n = push @{ $self->{state}{took} }, $got;
  return $got->say(404) if '/none' eq $got->{path};
  return if $self->{holds} && $self->{holds}->($n, $got);
  $got->read;
  my %head = (etag => $ETAG);
  return $got->say(200, \%head) if 'GET' ne $got->{method};
  %head = (%head, 'content-type' => $self->media, 'content-disposition' => 'attachment; filename="take.bin"');
  my ($from) = ($got->{headers}{range} // '') =~ /\Abytes=([0-9]+)-/;
  return $got->say(200, \%head, $FILE) if !defined $from || $ETAG ne ($got->{headers}{'if-range'} // $ETAG);
  return $got->say(206, { %head, 'content-range' => "bytes $from-" . ($SIZE - 1) . "/$SIZE" }, substr $FILE, $from);
}

# Answers a request that a proxy was sent, as the host in its URL does.
sub _pass {
  my ($self, $got) = @_;
  my $answer = 0 == index($got->{path}, $self->{far}) ? 'answer_far' : 'answer_api';
  $got->{path} =~ s{\Ahttp://[^/]+}{};
  return $self->$answer($got);
}


# A stream of a program's own, as the handle that `handle` answers: the bytes of `bytes`,
# `size` of them in all, over and over, `piece` at a time at most. `before` is called with
# the place of each read.
package ProjectNameBinaryFarStream;

sub new {
  my ($class, $bytes, %is) = @_;
  return bless { bytes => $bytes, size => length $bytes, piece => 65536, at => 0, closed => 0,
    before => sub { }, %is }, $class;
}

sub handle {
  my ($self) = @_;
  my $fh = Symbol::gensym();
  tie *$fh, 'ProjectNameBinaryFarStream', $self;
  return $fh;
}

sub TIEHANDLE { return $_[1] }
sub BINMODE { return 1 }
sub CLOSE { return $_[0]->{closed} = 1 }

sub READ {
  my ($self, undef, $length) = @_;
  $self->{before}->($self->{at});
  my $size = List::Util::min($length, $self->{piece}, $self->{size} - $self->{at});
  $_[1] = 0 < $size ? substr $self->{bytes}, $self->{at} % length $self->{bytes}, $size : '';
  $self->{at} += length $_[1];
  return length $_[1];
}

# Whether it was let go: one that is read whole stays its owner's to close.
sub ended { return $_[0]->{closed} || $_[0]->{size} <= $_[0]->{at} ? 1 : 0 }


# Calls what it is given with the name of each step of a call's pipeline, and its context.
package ProjectNameBinaryFarStages;

our @ISA = ('ProjectNameBaseFeature');

sub new {
  my ($class, $saw) = @_;
  my $self = $class->SUPER::new;
  @$self{qw(name active saw)} = ('stages', 1, $saw);
  return $self;
}

for my $stage (qw(PrePoint PreSpec PreRequest PreResponse PreResult PreDone PreUnexpected)) {
  no strict 'refs';
  *$stage = sub { my ($self, $ctx) = @_; $self->{saw}->($stage, $ctx); return };
}


package ProjectNameBinaryFar;

use Test::More;

sub has { return ProjectNameBinarySupport::has(@_) }
sub featured { return ProjectNameBinarySupport::featured(@_) }
sub signature { return ProjectNameBinarySupport::signature(@_) }

# A client of a case's own. A project can start `retry`, so it is off where a case does
# not ask for it.
sub client {
  my ($base, $binary, $features, $opts) = @_;
  return ProjectNameBinarySupport::sdk({ base => $base, path => { prefix => '', suffix => '' },
    feature => { (featured('retry') ? (retry => { active => $ProjectNameBinarySupport::FALSE }) : ()),
      %{ $features || {} }, binary => { active => $TRUE, %{ $binary || {} } } }, %{ $opts || {} } });
}

# Starts the file, and breaks the connection off.
sub broken {
  my ($got) = @_;
  $got->read;
  $got->head(200, { 'content-length' => $SIZE, etag => $ETAG });
  $got->write(substr $FILE, 0, 1000);
  return 1;
}

# Starts the file, waits for the client to go, and says whether it did.
sub stalled {
  my ($got) = @_;
  broken($got);
  return $got->gone;
}

sub huge { return ProjectNameBinaryFarStream->new($BLOCK, size => $HUGE) }

my $HUGE_SUM;

sub huge_sum {
  return $HUGE_SUM //= do {
    my $hash = Digest::SHA->new(256);
    $hash->add($BLOCK) for 1 .. $HUGE / length $BLOCK;
    $hash->hexdigest;
  };
}

# Each thing that a file can be sent from: its name, what makes it, whether it goes
# again, and the length that its request states.
sub sources {
  my ($client, $dir, $file) = @_;
  $file //= $FILE;
  my ($binary, $size) = ($client->binary, length $file);
  my @out = (['bytes', sub { $file }, 1, $size],
    ['typed bytes', sub { $binary->bytes($file, { type => 'audio/x-take' }) }, 1, $size]);
  if (has('fs')) {
    spew("$dir/take.wav", $file);
    push @out, ['a path', sub { $binary->path("$dir/take.wav") }, 1, $size];
  }
  return @out unless has('stream');
  my $stream = sub { $binary->stream(ProjectNameBinaryFarStream->new($file)->handle, @_) };
  return (@out, ['a stream of its size', sub { $stream->({ size => $size }) }, 0, $size], ['a stream', $stream, 0, undef]);
}

# 64 MB in each thing that is read as it is sent.
sub huge_sources {
  my ($client, $dir) = @_;
  my $binary = $client->binary;
  my @out;
  if (has('fs')) {
    open my $fh, '>:raw', "$dir/huge.bin" or die "huge.bin: $!";
    print {$fh} $BLOCK for 1 .. $HUGE / length $BLOCK;
    close $fh;
    push @out, ['a path', sub { $binary->path("$dir/huge.bin") }];
  }
  return @out unless has('stream');
  return (@out, ['a stream of its size', sub { $binary->stream(huge()->handle, { size => $HUGE }) }], ['a stream', sub {
    my $left = $HUGE / length $BLOCK;
    return $binary->stream(sub { 0 <= --$left ? $BLOCK : undef });
  }]);
}

sub spew {
  my ($path, $bytes) = @_;
  open my $fh, '>:raw', $path or die "$path: $!";
  print {$fh} $bytes;
  close $fh or die "$path: $!";
  return;
}

sub slurp {
  my ($path) = @_;
  open my $fh, '<:raw', $path or die "$path: $!";
  return do { local $/; <$fh> };
}

# How many bytes this process grew by at most while a call ran, which calls what it is
# given as its bytes move. None where the system does not say.
sub grown {
  my ($run) = @_;
  my $held = sub {
    open my $fh, '<', '/proc/self/status' or return 0;
    my ($kb) = map { /\AVmRSS:\s+([0-9]+)/ ? $1 : () } <$fh>;
    return 1024 * ($kb // 0);
  };
  my ($before, $most) = ($held->(), 0);
  $run->(sub { my $now = $held->() - $before; $most = $now if $most < $now });
  return $most;
}

sub hooked {
  my ($client, $saw) = @_;
  $client->get_utility->{feature_add}->($client->get_root_ctx, ProjectNameBinaryFarStages->new($saw));
  return $client;
}

# Gathers the stages of the client's calls at which the context, cleaned as a hook would
# print it, holds a text.
sub showing {
  my ($client, $text) = @_;
  my ($clean, @shown) = ($client->get_utility->{clean});
  hooked($client, sub {
    my ($stage, $ctx) = @_;
    push @shown, $stage if 0 <= index Voxgig::Struct::jsonify($clean->($ctx, $ctx)), $text;
  });
  return \@shown;
}

# How much outlives a call: each context that its stages have seen, and the file it is given.
sub outliving {
  my ($client, $make, $run) = @_;
  my @held;
  my $holds = sub { push @held, $_[0]; Scalar::Util::weaken($held[-1]) };
  hooked($client, sub { $holds->($_[1]) });
  my $file = $make->();
  $holds->($file) if ref $file;
  my $seen = @held;
  $run->($file);
  ok($seen < @held, 'the call is seen');
  undef $file;
  return scalar grep { defined } @held;
}

# What a client's transport does with a request first.
sub wrapped {
  my ($client, $does) = @_;
  my $utility = $client->get_root_ctx->{utility};
  my $inner = $utility->{fetcher};
  $utility->{fetcher} = sub { return $does->($inner, @_) };
  return $client;
}

# What an answer's stream gives, whole.
sub drained {
  my ($res) = @_;
  return $res->{body} // '' unless ref $res->{stream};
  my $all = '';
  while (defined(my $chunk = $res->{stream}->())) { $all .= $chunk }
  return $all;
}

# Gives each answer of a far end a body that the transport leaves open, as one of a
# program's own can, and lists those bodies. `more` follows an answer's own text, and
# `came` runs with each answer.
sub left {
  my ($client, $far, $more, $came) = @_;
  my @bodies;
  wrapped($client, sub {
    my ($inner, @call) = @_;
    my ($res, $err) = $inner->(@call);
    return ($res, $err) if !$res || 0 != index $call[1], $far;
    push @bodies, ProjectNameBinaryFarStream->new(drained($res) . ($more // ' ' x 200000));
    my $fh = $bodies[-1]->handle;
    $came->() if $came;
    return ({ %$res, body => undef, stream => sub { my $chunk; read($fh, $chunk, 65536) ? $chunk : undef },
      cancel => sub { close $fh } }, undef);
  });
  return \@bodies;
}

# A transport of a program's own, which gives a failure words of its own.
sub wordless {
  my ($res, $err) = $ProjectNameUtilities::DefaultHttpFetch->(@_);
  return ($res, defined $err ? 'the pipe broke' : undef);
}

# The time so many seconds from now, as a header has it.
sub header_time {
  my ($seconds) = @_;
  my ($sec, $min, $hour, $day, $month, $year, $week) = gmtime(int(Time::HiRes::time() + $seconds));
  return sprintf '%s, %02d %s %d %02d:%02d:%02d GMT', (qw(Sun Mon Tue Wed Thu Fri Sat))[$week], $day,
    (qw(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec))[$month], $year + 1900, $hour, $min, $sec;
}

# How much each map and list holds that is reached from a value, but for a client's own.
sub sizes_of {
  my ($value, $name, $seen) = @_;
  my $kind = Scalar::Util::reftype($value) // '';
  return if 'HASH' ne $kind && 'ARRAY' ne $kind || $seen->{ Scalar::Util::refaddr($value) }++
    || (Scalar::Util::blessed($value) && grep { $value->isa($_) } qw(ProjectNameSDK ProjectNameContext));
  my @parts = 'ARRAY' eq $kind ? map { [$name, $_] } @$value : map { ["$name.$_", $value->{$_}] } sort keys %$value;
  return ("$name " . @parts, map { sizes_of($_->[1], $_->[0], $seen) } @parts);
}

# Runs the cases of a block one by one, each with a folder of its own, and says how many
# that were. A block that this SDK cannot run says why, with its line at zero.
sub counted {
  my ($block, $lacking, @cases) = @_;
  my ($ran, $failed) = (0, 0);
  for my $case (defined $lacking ? () : @cases) {
    my ($name, $run) = @$case;
    $ran++;
    $failed++ unless subtest "$block: $name" => sub {
      my $dir = File::Temp->newdir;
      local $SIG{ALRM} = sub { die "it did not end in 60 seconds\n" };
      alarm 60;
      my $done = eval { $run->("$dir"); 1 };
      my $err = $@;
      alarm 0;
      ok($done, 'it runs to its end') or diag("$err");
    };
  }
  # A test file in which no test ran fails.
  SKIP: { skip $lacking, 1 if defined $lacking; }
  note("binary: $block skipped, $lacking") if defined $lacking;
  note("binary: $block ran $ran case(s), $failed failed");
  return;
}

# A request at a link holds these headers and no others, and nothing of the client's.
sub bare {
  my ($got, @names) = @_;
  my %named = map { ($_ => 1) } qw(host connection), @names;
  is_deeply([grep { !$named{$_} } sort keys %{ $got->{headers} }], [], 'a request at a link has no more headers');
  my $all = $got->{path} . $JSON->encode($got->{headers});
  is_deeply([grep { 0 <= index $all, $_ } @ProjectNameBinarySupport::SECRETS], [], 'and nothing of the client');
  return;
}

sub refused {
  my ($code, $run, $says) = @_;
  my $err = ProjectNameBinarySupport::refused($run);
  is(ProjectNameBinarySupport::code_of($err), $code, "it is refused, $code") or diag("$err");
  ok(0 <= index("$err", $says), "its error says $says") or diag("$err") if defined $says;
  return $err;
}

# Runs a call that is to end at once. A busy machine takes its time, so what the call
# would wait for lasts twice as long as it may.
sub soon {
  my ($run) = @_;
  my $began = Time::HiRes::time();
  my $got = $run->();
  cmp_ok(Time::HiRes::time() - $began, '<', 10, 'it ends at once');
  return $got;
}

1;
