#!perl
# ProjectName SDK binary feature test
#
# Every binary slot this SDK has, moved through the binary feature against a
# local listener that honours ranges and validators, serves digests and a
# file name, and misbehaves when a case asks it to. The slots come from the
# client's own config, so no case names an entity. The listener is a forked
# process: the transport blocks this one.

use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../../lib";
use IO::File ();
use IO::Socket::INET ();
use JSON::PP ();
use Scalar::Util ();
use POSIX ();
use File::Temp ();
use File::Spec ();
use Digest::SHA ();
use MIME::Base64 ();
use IO::Compress::Gzip ();
use HTTP::Tiny ();
use Symbol ();
use Tie::StdHandle ();
use Time::HiRes ();
use Cwd ();

# The binary plugins' file calls, faulted where a case arms them and the
# platform's own until then. A call is bound as its plugin is compiled, so
# they are in place before the SDK is loaded.
our %FAULT;
BEGIN {
  my %real = (
    syswrite => sub { CORE::syswrite($_[0], $_[1], $_[2] // length($_[1]), $_[3] // 0) },
    sysread => sub { CORE::sysread($_[0], $_[1], $_[2], $_[3] // 0) },
    truncate => sub { CORE::truncate($_[0], $_[1]) },
    close => sub { CORE::close($_[0]) },
  );
  no strict 'refs';
  for my $call (keys %real) {
    my $real = $real{$call};
    *{"ProjectNameFeaturePlugins::$call"} = sub { ($FAULT{$call} // $real)->(@_) };
  }
}

use ProjectNameSDK;
require(Cwd::abs_path("$FindBin::Bin/../../runner.pm"));

my $JTRUE = Voxgig::Struct::JTRUE();
my $JFALSE = Voxgig::Struct::JFALSE();

my $PROBE = ProjectNameSDK->new(
  ProjectNameTestRunner::at_path({ 'base' => 'http://127.0.0.1:1', 'auth' => { 'active' => 0 } }));
my $CONFIG = $PROBE->get_root_ctx->{config};
# The plugins this SDK was generated with, as the active feature holds them.
my %PLUGINS = map { ($_ => 1) } @{ ProjectNameSDK->new(ProjectNameTestRunner::at_path({
  'base' => 'http://127.0.0.1:1', 'auth' => { 'active' => 0 },
  feature => { binary => { active => $JTRUE } } }))->{_binary}->plugins };
sub has { $PLUGINS{ $_[0] } ? 1 : 0 }
# Headers that state a transfer's length, range or condition.
my %TRANSFER_HEADERS = map { ($_ => 1) } qw(accept-encoding content-length if-match if-none-match if-range range);
# Headers that the client, a transfer, or a feature that is on, sends by itself.
my %SET_HEADERS = (%TRANSFER_HEADERS, map { (lc($_) => 1) } qw(accept content-digest content-type cookie
  idempotency-key repr-digest traceparent user-agent x-client-id x-request-id x-span-id x-trace-id),
  keys %{ ($CONFIG->{options} || {})->{headers} || {} });

my $ETAG = '"v1"';
my $SIZE = 70000;
my $CTL = File::Temp::tempdir(CLEANUP => 1);
my $JSONX = JSON::PP->new->canonical->allow_blessed->convert_blessed->allow_unknown;


sub accessors {
  my ($client) = @_;
  my %out;
  no strict 'refs';
  for my $sym (sort keys %{ ref($client) . '::' }) {
    next unless $sym =~ /^[A-Z]/ && defined &{ ref($client) . "::$sym" };
    my $ent = eval { $client->$sym() };
    next unless Scalar::Util::blessed($ent) && $ent->can('get_name');
    my $name = $ent->get_name;
    $out{$name} = $sym if defined $name && $CONFIG->{entity}{$name};
  }
  return \%out;
}

# What a call on a point must give: each path parameter, and each field its
# selector requires.
sub params {
  my ($point) = @_;
  my %out;
  for my $part (@{ $point->{parts} || [] }) {
    $out{$1} = 'p1' if defined $part && !ref $part && $part =~ /\A\{(.+)\}\z/;
  }
  my $exist = ref $point->{select} eq 'HASH' ? $point->{select}{exist} : undef;
  $out{$_} //= 'p1' for ref $exist eq 'ARRAY' ? @$exist : ();
  return \%out;
}

sub action_of {
  my ($point) = @_;
  return ref $point->{select} eq 'HASH' ? $point->{select}{'$action'} : undef;
}

sub url_of {
  my ($point) = @_;
  return '/' . join('/', map { /\A\{/ ? 'p1' : $_ } @{ $point->{parts} || [] });
}

# An entity's slots, as the generator defines them: a raw binary load is a
# read; a raw binary update, patch or create a write, an unnamed one only
# beside an unnamed read (else it is a session's append or a plain body).
# Answers each slot name's reading and writing operation.
sub entity_slots {
  my ($ops) = @_;
  my $raw = sub {
    my ($side) = @_;
    return ref $side eq 'HASH' && 'raw' eq ($side->{kind} // '') && $side->{binary} ? 1 : 0;
  };
  my %slots;
  for my $point (@{ ($ops->{load} || {})->{points} || [] }) {
    $slots{ action_of($point) // '' }{read} = 'load' if $raw->($point->{response});
  }
  for my $opname (qw(update patch create)) {
    for my $point (@{ ($ops->{$opname} || {})->{points} || [] }) {
      my $name = action_of($point) // '';
      next unless $raw->($point->{body}) && ('' ne $name || $slots{''});
      $slots{$name}{write} //= $opname;
    }
  }
  return \%slots;
}

# Each slot's points, and every multipart point with a binary field.
sub slots {
  my $acc = accessors($PROBE);
  my $out = { read => [], write => [], multipart => [] };
  for my $ename (sort keys %{ $CONFIG->{entity} }) {
    my $accessor = $acc->{$ename};
    next unless defined $accessor;
    my $ops = $CONFIG->{entity}{$ename}{op} || {};
    my $table = entity_slots($ops);
    for my $opname (sort keys %$ops) {
      for my $point (@{ $ops->{$opname}{points} || [] }) {
        my $slot = action_of($point) // '';
        my $one = { entity => $ename, accessor => $accessor, slot => $slot, op => $opname,
          point => $point };
        my $rs = $point->{response};
        my $rb = $point->{body};
        push @{ $out->{read} }, $one
          if 'load' eq $opname && ref $rs eq 'HASH' && 'raw' eq ($rs->{kind} // '') && $rs->{binary};
        push @{ $out->{write} }, $one
          if $opname eq ($table->{$slot}{write} // '') && ref $rb eq 'HASH'
            && 'raw' eq ($rb->{kind} // '') && $rb->{binary};
        push @{ $out->{multipart} }, $one
          if (grep { $_ eq $opname } qw(create update patch)) && ref $rb eq 'HASH'
            && 'multipart' eq ($rb->{kind} // '') && grep { $_->{binary} } @{ $rb->{fields} || [] };
      }
    }
  }
  @$_ = grep { reached($_) } @$_ for @$out{qw(read write multipart)};
  return $out;
}

# Whether a call reaches a slot's endpoint without a transfer header, for which the suite
# has no value: else it is left out, by name. A call reaches its operation's only
# endpoint, and the only one without an action, whatever it lacks.
sub reached {
  my ($slot) = @_;
  my $point = $slot->{point};
  my ($wire) = grep { $TRANSFER_HEADERS{ lc $_ } } map { $_->{orig} // $_->{name} }
    grep { required($point, $_->{name}) } declared($point, 'header');
  return 1 if !defined $wire || 2 > grep { '' ne $slot->{slot} || !defined action_of($_) }
    @{ $CONFIG->{entity}{ $slot->{entity} }{op}{ $slot->{op} }{points} };
  note("binary: $slot->{entity}.$slot->{op}" . ('' eq $slot->{slot} ? '' : ":$slot->{slot}")
    . " left out, its endpoint requires $wire");
  return 0;
}

my $FOUND = slots();

# An SDK built with every feature need not declare a binary slot; the binary
# lane requires the counted lines, so a skip there still fails it. Without a
# slot, an upload session is still driven.
my $NOSLOT = !grep { @{ $FOUND->{$_} } } qw(read write multipart);
if ($NOSLOT && !sessions()) {
  note('binary: skipped, this SDK declares no binary slot');
  note("binary: ${_}ran 0 case(s), 0 failed")
    for ('', 'store ', 'arguments ', 'resume ', 'session ', 'hardening ', 'transport ');
  plan skip_all => 'this SDK declares no binary slot';
}
# A block left out says why, with its counted line at zero.
my $ANY = $NOSLOT ? 'this SDK declares no binary slot, only upload sessions' : undef;
my $READ = @{ $FOUND->{read} } ? undef : 'this SDK declares no binary slot to read';

# The listener finds a file by its route, to which a project may add a prefix.
sub client {
  my ($base, $opts, $sdkopts, $feature) = @_;
  return ProjectNameSDK->new(ProjectNameTestRunner::at_path({ base => $base, auth => { active => 0 },
    path => { prefix => '', suffix => '' }, %{ $sdkopts || {} }, feature => { binary => { active => $JTRUE, %{ $opts || {} } }, %{ $feature || {} } } }));
}

# What a slot's entity holds: what the endpoint requires, less each transfer header, and
# less any other header sent by itself where the endpoint is its operation's only one.
sub held {
  my ($slot) = @_;
  my $out = params($slot->{point});
  my $lone = 1 == @{ $CONFIG->{entity}{ $slot->{entity} }{op}{ $slot->{op} }{points} };
  for my $arg (declared($slot->{point}, 'header')) {
    delete $out->{ $arg->{name} }
      if ($lone ? \%SET_HEADERS : \%TRANSFER_HEADERS)->{ lc($arg->{orig} // $arg->{name}) };
  }
  return $out;
}

sub handle {
  my ($sdk, $slot) = @_;
  my $accessor = $slot->{accessor};
  my $ent = $sdk->$accessor();
  $ent->data_set(held($slot));
  $ent->match_set(held($slot));
  return ($ent, '' eq $slot->{slot} ? $ent->binary : $ent->binary($slot->{slot}));
}

# The first slot that takes a file of any size at its own endpoint, by no link.
sub takes_any {
  my ($one) = grep { !(handle(client('http://127.0.0.1:9'), $_))[1]->_link_of('write') } @{ $FOUND->{write} };
  return $one // {};
}

sub refused {
  my ($what) = @_;
  my $ok = eval { $what->(); 1 };
  die "expected a refusal\n" if $ok;
  return $@;
}

sub code_of { Scalar::Util::blessed($_[0]) && $_[0]->can('code') ? $_[0]->code : "$_[0]" }

# How much outlives a call of a client: each context that reached its transport, and the
# source that `make` gives it.
sub outliving {
  my ($sdk, $make, $run) = @_;
  my $utility = $sdk->get_root_ctx->{utility};
  my ($inner, @held) = ($utility->{fetcher});
  my $holds = sub { push @held, $_[0]; Scalar::Util::weaken($held[-1]) };
  $utility->{fetcher} = sub { $holds->($_[0]); return $inner->(@_) };
  my $source = $make->($sdk->binary);
  $holds->($source) if ref $source;
  my $seen = @held;
  {
    local $@;
    $run->($source);
  }
  ok($seen < @held, 'the call is seen');
  undef $source;
  return scalar grep { defined } @held;
}

sub sha {
  my ($alg, $body) = @_;
  my $d = Digest::SHA->new('sha-512' eq $alg ? 512 : 256);
  $d->add($body);
  return "$alg=:" . MIME::Base64::encode_base64($d->digest, '') . ':';
}

sub tmpdir { File::Temp::tempdir(CLEANUP => 1) }

sub listing {
  my ($dir) = @_;
  opendir(my $dh, $dir) or die "opendir: $!";
  my @names = sort grep { '.' ne $_ && '..' ne $_ } readdir($dh);
  closedir $dh;
  return \@names;
}

sub slurp {
  my ($file) = @_;
  open(my $fh, '<:raw', $file) or die "open $file: $!";
  local $/;
  my $out = <$fh>;
  close $fh;
  return $out;
}

# A log another process appends to is read under the writer's lock: an
# unlocked read can end in half a line.
sub slurp_shared {
  my ($file) = @_;
  open(my $fh, '<:raw', $file) or die "open $file: $!";
  flock($fh, 1);
  local $/;
  my $out = <$fh>;
  close $fh;
  return $out;
}

sub spew {
  my ($file, $content) = @_;
  open(my $fh, '>:raw', $file) or die "open $file: $!";
  print {$fh} $content;
  close $fh;
  return;
}

sub file_for {
  my ($url) = @_;
  return join('', map { chr(($_ * 7 + length $url) & 255) } 0 .. $SIZE - 1);
}


# The listener: a forked process that forks again per connection. A case
# sets the fault and the file name through a file, and every request is
# recorded, one JSON line each.
sub set_fault {
  my ($fault, $name) = @_;
  spew("$CTL/fault", JSON::PP->new->encode([$fault // '', $name // 'take.bin']));
  spew("$CTL/arrivals", '');
  return;
}

sub arrivals {
  my $text = -e "$CTL/arrivals" ? slurp_shared("$CTL/arrivals") : '';
  return [ map { JSON::PP->new->latin1->decode($_) } grep { length } split /\n/, $text ];
}

sub point_for {
  my ($url) = @_;
  for my $s (@{ $FOUND->{read} }, @{ $FOUND->{write} }) {
    return $s->{point} if url_of($s->{point}) eq $url;
  }
  return undef;
}

sub uri_escape {
  my ($text) = @_;
  my $bytes = $text;
  utf8::encode($bytes) if utf8::is_utf8($bytes);
  $bytes =~ s/([^A-Za-z0-9\-_.!~*'()])/sprintf('%%%02X', ord $1)/ge;
  return $bytes;
}

sub answer {
  my ($conn) = @_;
  my $head = '';
  while ($head !~ /\r\n\r\n/) {
    my $n = sysread($conn, my $buf, 1);
    return unless $n;
    $head .= $buf;
  }
  my ($line, @lines) = split /\r\n/, $head;
  my ($method, $target) = split / /, $line;
  my %headers = map { my ($k, $v) = split /:\s*/, $_, 2; (lc $k => $v) } grep { length } @lines;
  # Node's server and nginx refuse a request that states both.
  return print {$conn} "HTTP/1.1 400 X\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
    if defined $headers{'content-length'} && defined $headers{'transfer-encoding'};
  my ($fault, $name) = @{ JSON::PP->new->decode(slurp("$CTL/fault")) };
  # Answers, or not, and closes the connection with the request's body unread: at once,
  # which resets it, or once it has ended its own side.
  my %early = (refuses => '413 Too Large', takes => '200 OK', cuts => '200 OK', drops => '');
  if (defined(my $status = $early{$fault})) {
    my $length = 'cuts' eq $fault ? 99 : 21;
    syswrite($conn, "HTTP/1.1 $status\r\nContent-Type: application/json\r\nContent-Length: $length\r\n\r\n"
      . '{"error":"too large"}') if $status;
    if ('cuts' eq $fault) {
      open(my $log, '>>:raw', "$CTL/arrivals") or die "arrivals: $!";
      print {$log} "{}\n";
      close $log;
    }
    if ('at once' ne $name) {
      shutdown($conn, 1);
      Time::HiRes::sleep(0.4);
    }
    return;
  }
  # Answers by the first part of the path, a file of the type that the case names. What
  # states no length has no end either: its connection stays open as long as the caller's.
  if ('odd' eq $fault) {
    my $say = sub {
      my ($status, $kind, $text) = @_;
      return "HTTP/1.1 $status\r\nConnection: close\r\nContent-Type: $kind\r\n\r\n$text";
    };
    my $coded = sub { $say->('403 Forbidden',
      "application/json\r\nContent-Encoding: gzip\r\nContent-Length: " . length($_[0]), $_[0]) };
    my $why = '{"why":"held"}';
    IO::Compress::Gzip::gzip(\$why => \my $zipped);
    my %says = (
      open => $say->('403 Forbidden', 'application/json', $why), coded => $coded->($zipped),
      cut => $say->('403 Forbidden', "application/json\r\nContent-Length: 99", $why),
      false => $coded->($why), moved => $say->('302 Found', "application/json\r\nLocation: /file", $why),
      file => $say->('200 OK', "$name\r\nContent-Length: 4", 'FILE'),
    );
    my $kind = (split m{/}, $target)[1];
    syswrite($conn, $says{$kind});
    1 while 'cut' ne $kind && sysread($conn, my $buf, 65536);
    return;
  }
  # Reads bit by bit, and says so at the first of them.
  if ('slowly' eq $fault) {
    my $size = 0;
    my $say = sub {
      open(my $log, '>>:raw', "$CTL/arrivals") or die "arrivals: $!";
      print {$log} qq({"size":$size}\n);
      close $log;
      return;
    };
    while (my $n = sysread($conn, my $buf, 65536)) {
      $say->() unless $size;
      $size += $n;
      Time::HiRes::sleep(0.01);
    }
    return $say->();
  }
  my $body = '';
  if (defined $headers{'content-length'}) {
    while (length $body < $headers{'content-length'}) {
      my $n = sysread($conn, my $buf, $headers{'content-length'} - length $body);
      last unless $n;
      $body .= $buf;
    }
  }
  elsif (($headers{'transfer-encoding'} // '') =~ /chunked/i) {
    my $raw = '';
    while ($raw !~ /(?:\A|\r\n)0\r\n\r\n\z/) {
      my $n = sysread($conn, my $buf, 65536);
      last unless $n;
      $raw .= $buf;
    }
    while ($raw =~ s/\A([0-9A-Fa-f]+)\r\n//) {
      my $len = hex $1;
      last unless $len;
      $body .= substr($raw, 0, $len, '');
      $raw =~ s/\A\r\n//;
    }
  }
  my ($url) = split /\?/, $target;

  open(my $log, '>>:raw', "$CTL/arrivals") or die "arrivals: $!";
  flock($log, 2);
  print {$log} JSON::PP->new->latin1->canonical->encode({ method => $method, url => $url,
    headers => \%headers, body => $body }) . "\n";
  close $log;
  return if 'unanswered' eq $fault;
  Time::HiRes::sleep(1.5) if 'late' eq $fault;

  my $send = sub {
    my ($status, $hdrs, $content) = @_;
    my $out = "HTTP/1.1 $status X\r\n" . join('', map { "$_: $hdrs->{$_}\r\n" } sort keys %$hdrs)
      . "Connection: close\r\n\r\n";
    print {$conn} $out . (defined $content ? $content : '');
  };

  if ('GET' ne $method) {
    if ((defined $headers{'if-match'} && $ETAG ne $headers{'if-match'})
      || '*' eq ($headers{'if-none-match'} // '')) {
      my $e = '{"error":"precondition"}';
      return $send->(412, { 'content-type' => 'application/json', 'content-length' => length $e }, $e);
    }
    my $ok = '{"id":"p1"}';
    return $send->(200, { 'content-type' => 'application/json', etag => '"v2"',
      'content-length' => length $ok }, $ok);
  }

  my $file = file_for($url);
  my $point = point_for($url);
  my $media = ($point && ref $point->{response} eq 'HASH' ? $point->{response}{media} : undef)
    // 'application/octet-stream';
  my $plainname = $name =~ /\A[\x20-\x7e]*\z/;
  (my $quoted = $name) =~ s/(["\\])/\\$1/g;
  my %h = (
    'content-type' => ('wrongtype' eq $fault ? 'text/html' : $media),
    etag => $ETAG,
    'accept-ranges' => 'bytes',
    'content-disposition' => $plainname ? "attachment; filename=\"$quoted\""
      : "attachment; filename*=UTF-8''" . uri_escape($name),
  );
  $h{'repr-digest'} = sha('sha-256', 'corrupt' eq $fault ? 'x' : $file)
    if 'nodigest' ne $fault && 'sha512' ne $fault;
  $h{'content-digest'} = sha('sha-512', $file) if 'sha512' eq $fault;

  # A body declared whole, cut after a part of it, the connection closed; the
  # rest asked again is answered whole.
  if ('early' eq $fault) {
    my $big = $file x 16;
    $h{'repr-digest'} = sha('sha-256', $big);
    if (($headers{range} // '') =~ /\Abytes=(\d+)-\d*\z/) {
      my $part = substr($big, $1);
      return $send->(206, { %h, 'content-range' => "bytes $1-" . (length($big) - 1) . '/'
        . length($big), 'content-length' => length $part }, $part);
    }
    $send->(200, { %h, 'content-length' => length $big }, substr($big, 0, 200000));
    return;
  }

  if (($headers{range} // '') =~ /\Abytes=(\d*)-(\d*)\z/ && 'norange' ne $fault) {
    my ($start, $end) = '' eq $1 ? ($SIZE - $2, $SIZE - 1) : ($1, ($2 < $SIZE - 1 ? $2 : $SIZE - 1));
    if ('badrange' eq $fault) { $start += 1; $end += 1 }
    my $part = substr($file, $start, $end - $start + 1);
    return $send->(206, { %h, 'content-range' => "bytes $start-$end/$SIZE",
      'content-length' => length $part }, $part);
  }

  if ('gzip' eq $fault) {
    my $zipped;
    IO::Compress::Gzip::gzip(\$file => \$zipped);
    return $send->(200, { %h, 'content-encoding' => 'gzip', 'content-length' => length $zipped },
      $zipped);
  }

  if ('chunked' eq $fault) {
    $send->(200, { %h, 'transfer-encoding' => 'chunked' });
    for my $piece (substr($file, 0, 1000), substr($file, 1000)) {
      print {$conn} sprintf('%X', length $piece) . "\r\n" . $piece . "\r\n";
    }
    print {$conn} "0\r\n\r\n";
    return;
  }

  if ('stall' eq $fault) {
    $send->(200, { %h, 'content-length' => length $file }, substr($file, 0, 1000));
    sleep 10;
    return;
  }

  return $send->(200, { %h, 'content-length' => length $file }, $file);
}

sub listen_once {
  my $listen = IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => 0,
    Listen => 16, Proto => 'tcp', ReuseAddr => 1) or die "listen: $!";
  my $port = $listen->sockport;
  my $pid = fork();
  die "fork: $!" unless defined $pid;
  if (0 == $pid) {
    local $SIG{CHLD} = 'IGNORE';
    while (my $conn = $listen->accept) {
      my $child = fork();
      if (defined $child && 0 == $child) {
        local $SIG{PIPE} = 'IGNORE';
        alarm 20;
        eval { answer($conn) };
        close $conn;
        # Windows forks a thread, where _exit ends the whole test process.
        $^O eq 'MSWin32' ? exit(0) : POSIX::_exit(0);
      }
      close $conn;
    }
    # Windows forks a thread, where _exit ends the whole test process.
    $^O eq 'MSWin32' ? exit(0) : POSIX::_exit(0);
  }
  close $listen;
  return ($pid, "http://127.0.0.1:$port");
}

# A transport that answers with the listener's headers and fewer bytes than
# they declare, as a reader: the response `stream` of the transport contract.
sub short_fetch {
  return sub {
    my ($url, $def) = @_;
    my %hdrs = map { ($_ => "$def->{headers}{$_}") } grep { defined $def->{headers}{$_} && !ref $def->{headers}{$_} }
      keys %{ $def->{headers} || {} };
    my $res = HTTP::Tiny->new->request($def->{method} // 'GET', $url, { headers => \%hdrs });
    my %h = map { (lc $_ => (ref $res->{headers}{$_} ? join(', ', @{ $res->{headers}{$_} }) :
      $res->{headers}{$_})) } keys %{ $res->{headers} || {} };
    my $all = $res->{content};
    my $once = substr($all, 0, length($all) - 1);
    return ({ status => $res->{status}, statusText => $res->{reason}, headers => \%h,
      json => sub { undef }, stream => sub { my $c = $once; $once = undef; $c } }, undef);
  };
}


sub read_cases {
  my ($slot) = @_;
  my $label = $slot->{entity} . '.' . $slot->{op} . ('' eq $slot->{slot} ? '' : ':' . $slot->{slot});
  my $url = url_of($slot->{point});
  my @out;
  my $add = sub { push @out, { name => "$label: $_[0]", run => $_[1] } };

  $add->('bytes() reads the whole file, verified', sub {
    my ($base) = @_;
    my (undef, $h) = handle(client($base), $slot);
    my $got = $h->bytes;
    is($got, file_for($url), 'the file');
    my $info = $h->info;
    is($info->{size}, $SIZE, 'size');
    is($info->{etag}, $ETAG, 'etag');
    is($info->{name}, 'take.bin', 'name');
    is($info->{digest}{verified} ? 1 : 0, has('digest'), 'verified');
    is(arrivals()->[0]{headers}{'accept-encoding'}, 'identity', 'identity asked');
  });

  $add->('the feature keeps no transfer record, and info only while the entity lives', sub {
    my ($base) = @_;
    my $record;
    my $sdk = client($base, {}, { system => { fetch => sub {
      my ($url, $def) = @_;
      $record = $def->{transfer};
      Scalar::Util::weaken($record);
      return $ProjectNameUtilities::DefaultHttpFetch->($url, $def, undef);
    } } });
    my ($ent, $h) = handle($sdk, $slot);
    is(length($h->bytes), $SIZE, 'read');
    ok(!defined $record, 'the transfer record is freed with its call');
    my $info = $h->info;
    ok(ref $info eq 'HASH', 'info answers while the entity lives');
    Scalar::Util::weaken($info);
    undef $h;
    undef $ent;
    ok(!defined $info, 'info is freed with the entity');
  });

  $add->('a read that is over, or has failed, leaves no context', sub {
    my ($base) = @_;
    my $dir = tmpdir();
    my %reads = (bytes => sub { $_[0]->bytes });
    $reads{save} = sub { $_[0]->save("$dir/take.bin", { overwrite => $JTRUE }) } if has('fs');
    $reads{pipe} = sub { $_[0]->pipe(sub { }) } if has('stream');
    $reads{'stream to its end'} = sub { my $from = $_[0]->stream; 1 while defined $from->read } if has('stream');
    $reads{'stream let go'} = sub { my $from = $_[0]->stream; $from->read; $from->cancel } if has('stream');
    for my $name (sort keys %reads) {
      for my $fails (0, 1) {
        my $sdk = client($fails ? 'http://127.0.0.1:1' : $base, { attempts => 1 }, {}, { retry => { active => 0 } });
        my $left = outliving($sdk, sub { undef }, sub {
          my (undef, $h) = handle($sdk, $slot);
          is(eval { $reads{$name}->($h); 1 } // 0, 1 - $fails, $fails ? "$name fails" : $name) or diag("$@");
        });
        is($left, 0, 'nothing is left');
      }
    }
  });

  $add->('bytes() reads a range { start, length }', sub {
    my ($base) = @_;
    my (undef, $h) = handle(client($base), $slot);
    is($h->bytes({ range => { start => 10, length => 5 } }), substr(file_for($url), 10, 5), 'bytes');
    is(arrivals()->[0]{headers}{range}, 'bytes=10-14', 'range header');
    is_deeply($h->info->{range}, { start => 10, end => 14, total => $SIZE }, 'info range');
  });

  $add->('bytes() reads a range { last }', sub {
    my ($base) = @_;
    my (undef, $h) = handle(client($base), $slot);
    is($h->bytes({ range => { last => 4 } }), substr(file_for($url), $SIZE - 4), 'last 4');
  });

  $add->('a range the server ignores is refused, unless taken whole', sub {
    my ($base) = @_;
    set_fault('norange');
    my (undef, $h) = handle(client($base), $slot);
    is(code_of(refused(sub { $h->bytes({ range => { start => 0, length => 4 } }) })),
      'binary_range_ignored', 'refused');
    is(length($h->bytes({ range => { start => 0, length => 4 }, acceptWhole => $JTRUE })), $SIZE,
      'taken whole');
  });

  $add->('a 206 for another range is refused', sub {
    my ($base) = @_;
    set_fault('badrange');
    my (undef, $h) = handle(client($base), $slot);
    is(code_of(refused(sub { $h->bytes({ range => { start => 0, length => 4 } }) })),
      'binary_truncated', 'refused');
  });

  $add->('an invalid range is refused before any request', sub {
    my ($base) = @_;
    my (undef, $h) = handle(client($base), $slot);
    is(code_of(refused(sub { $h->bytes({ range => { start => -1, length => 4 } }) })),
      'binary_range_invalid', 'refused');
    is(scalar @{ arrivals() }, 0, 'nothing arrived');
  });

  $add->('an undeclared media type is refused', sub {
    my ($base) = @_;
    set_fault('wrongtype');
    my (undef, $h) = handle(client($base), $slot);
    is(code_of(refused(sub { $h->bytes })), 'binary_type_unexpected', 'refused');
  });

  $add->('a compressed answer is refused', sub {
    my ($base) = @_;
    set_fault('gzip');
    my (undef, $h) = handle(client($base), $slot);
    is(code_of(refused(sub { $h->bytes })), 'binary_type_unexpected', 'refused');
  });

  $add->('fewer bytes than declared is a failed transfer', sub {
    my ($base) = @_;
    my (undef, $h) = handle(client($base, {}, { system => { fetch => short_fetch() } }), $slot);
    is(code_of(refused(sub { $h->bytes })), 'binary_truncated', 'refused');
  });

  $add->('past limit.buffer is refused in memory', sub {
    my ($base) = @_;
    my (undef, $h) = handle(client($base, {}, { limit => { buffer => 100 } }), $slot);
    is(code_of(refused(sub { $h->bytes })), 'binary_too_large', 'refused');
  });

  $add->('past limit.buffer with no declared length is refused as it arrives', sub {
    my ($base) = @_;
    set_fault('chunked');
    my (undef, $h) = handle(client($base, {}, { limit => { buffer => 100 } }), $slot);
    is(code_of(refused(sub { $h->bytes })), 'binary_too_large', 'refused');
  });

  $add->('a digest that does not match fails closed', sub {
    my ($base) = @_;
    set_fault('corrupt');
    my (undef, $h) = handle(client($base), $slot);
    if (has('digest')) {
      is(code_of(refused(sub { $h->bytes })), 'binary_digest_mismatch', 'refused');
    }
    else {
      $h->bytes;
      ok(!$h->info->{digest}{verified}, 'not verified');
    }
  });

  $add->('a SHA-512 Content-Digest is verified', sub {
    my ($base) = @_;
    set_fault('sha512');
    my (undef, $h) = handle(client($base), $slot);
    $h->bytes;
    my $d = $h->info->{digest};
    is($d->{algorithm}, 'sha-512', 'algorithm');
    is($d->{verified} ? 1 : 0, has('digest'), 'verified');
  });

  $add->('digest.required refuses a file with no digest', sub {
    my ($base) = @_;
    set_fault('nodigest');
    my (undef, $h) = handle(client($base, { digest => { required => $JTRUE } }), $slot);
    is(code_of(refused(sub { $h->bytes })), 'binary_digest_required', 'refused');
  });

  $add->('read: false refuses before any request', sub {
    my ($base) = @_;
    my (undef, $h) = handle(client($base, { read => $JFALSE }), $slot);
    is(code_of(refused(sub { $h->bytes })), 'binary_denied', 'bytes refused');
    if (has('fs')) {
      my $dir = tmpdir();
      spew("$dir/kept.bin", 'mine');
      is(code_of(refused(sub { $h->save("$dir/kept.bin") })), 'binary_denied', 'save refused');
    }
    is(scalar @{ arrivals() }, 0, 'nothing arrived');
  });

  $add->('progress reports the count, and once at the end', sub {
    my ($base) = @_;
    my @seen;
    my (undef, $h) = handle(client($base), $slot);
    $h->bytes(undef, { progress => sub { push @seen, $_[0] } });
    ok(0 < @seen, 'progress called');
    is_deeply($seen[-1], { slot => $slot->{slot}, direction => 'read', count => $SIZE,
      total => $SIZE, attempt => 1, restarted => 0 }, 'the last call');
  });

  $add->('a progress callback that dies changes nothing in a read', sub {
    my ($base) = @_;
    my (undef, $h) = handle(client($base), $slot);
    my $calls = 0;
    is($h->bytes(undef, { progress => sub { $calls++; die "caller bug\n" } }), file_for($url),
      'the file');
    ok(0 < $calls, 'progress called');
    is(scalar @{ arrivals() }, 1, 'asked once');
  });

  if (has('stream')) {
    $add->('stream() yields the file a chunk at a time', sub {
      my ($base) = @_;
      my (undef, $h) = handle(client($base), $slot);
      my $reader = $h->stream;
      my $all = '';
      my $n = 0;
      while (defined(my $chunk = $reader->read)) { $all .= $chunk; $n++ }
      is($all, file_for($url), 'the file');
      is($reader->info->{size}, $SIZE, 'size');
    });

    $add->('stream() fails on its last read when bytes are missing', sub {
      my ($base) = @_;
      my (undef, $h) = handle(client($base, {}, { system => { fetch => short_fetch() } }), $slot);
      my $reader = $h->stream;
      my $err = refused(sub { 1 while defined $reader->read });
      is(code_of($err), 'binary_truncated', 'refused');
    });

    $add->('pipe() writes into a callback and a filehandle', sub {
      my ($base) = @_;
      my ($ent, $h) = handle(client($base), $slot);
      my $got = '';
      is($h->pipe(sub { $got .= $_[0] }), $ent, 'answers the entity');
      is($got, file_for($url), 'the callback');
      my $written = '';
      open(my $fh, '>', \$written) or die;
      $h->pipe($fh);
      close $fh;
      is($written, file_for($url), 'the filehandle');
    });
  }
  else {
    $add->('stream() and pipe() name the stream plugin', sub {
      my ($base) = @_;
      my (undef, $h) = handle(client($base), $slot);
      for my $err (refused(sub { $h->stream }), refused(sub { $h->pipe(sub { }) })) {
        is(code_of($err), 'binary_feature_inactive', 'inactive');
        like("$err", qr/stream plugin/, 'names the plugin');
      }
    });
  }

  if (has('fs')) {
    $add->('save() writes the file whole, owner-only, and never over one', sub {
      my ($base) = @_;
      my $dir = tmpdir();
      my $file = "$dir/out.bin";
      my ($ent, $h) = handle(client($base), $slot);
      is($h->save($file), $ent, 'answers the entity');
      is(slurp($file), file_for($url), 'the file');
      is((stat $file)[2] & 0777, 0600, 'owner-only') unless 'MSWin32' eq $^O;
      spew($file, 'mine');
      set_fault();
      is(code_of(refused(sub { $h->save($file) })), 'binary_exists', 'exists');
      is(slurp($file), 'mine', 'kept');
      is(scalar @{ arrivals() }, 0, 'an existing file is refused before any request');
      $h->save($file, { overwrite => $JTRUE });
      is(slurp($file), file_for($url), 'overwritten');
      is_deeply([ grep { /\.part\z/ } @{ listing($dir) } ], [], 'no partial');
    });

    $add->('save() never writes through a link', sub {
      my ($base) = @_;
      my $dir = tmpdir();
      spew("$dir/aim.txt", 'kept');
      return pass('no links here') unless eval { symlink("$dir/aim.txt", "$dir/link.bin") };
      my (undef, $h) = handle(client($base), $slot);
      is(code_of(refused(sub { $h->save("$dir/link.bin", { overwrite => $JTRUE }) })),
        'binary_path_refused', 'refused');
      is(slurp("$dir/aim.txt"), 'kept', 'target kept');
      is(scalar @{ arrivals() }, 0, 'a link is refused before any request');
    });

    $add->('a failed save leaves no partial file', sub {
      my ($base) = @_;
      my $dir = tmpdir();
      my (undef, $h) = handle(client($base, {}, { system => { fetch => short_fetch() } }), $slot);
      is(code_of(refused(sub { $h->save("$dir/x.bin") })), 'binary_truncated', 'refused');
      is_deeply(listing($dir), [], 'empty');
    });

    $add->('an undeclared length past size.max fails, and leaves no partial file', sub {
      my ($base) = @_;
      set_fault('chunked');
      my $dir = tmpdir();
      my (undef, $h) = handle(client($base, { size => { max => 100 } }), $slot);
      is(code_of(refused(sub { $h->save("$dir/x.bin") })), 'binary_too_large', 'refused');
      is_deeply(listing($dir), [], 'empty');
    });

    $add->('a cancelled save leaves no partial file', sub {
      my ($base) = @_;
      set_fault('stall');
      my $dir = tmpdir();
      my $cancelled = 0;
      my (undef, $h) = handle(client($base), $slot);
      my $err = refused(sub { $h->save("$dir/x.bin", undef, {
        signal => sub { $cancelled }, progress => sub { $cancelled = 1 } }) });
      is(code_of($err), 'request_aborted', 'aborted');
      is_deeply(listing($dir), [], 'empty');
    });

    for my $pair (['../../etc/passwd', 'passwd'], ['/abs/x.wav', 'x.wav'],
      ['C:\\dir\\y.wav', 'y.wav'], ['CON.wav', '_CON.wav'], ["a\x01b\r\n.wav", 'ab.wav'],
      ['..', undef]) {
      my ($given, $expected) = @$pair;
      $add->('saveInto() makes the name ' . JSON::PP->new->encode([$given]) . ' safe', sub {
        my ($base) = @_;
        set_fault(undef, $given);
        my $dir = tmpdir();
        my (undef, $h) = handle(client($base), $slot);
        if (!defined $expected) {
          is(code_of(refused(sub { $h->saveInto($dir) })), 'binary_path_refused', 'refused');
          $h->saveInto($dir, { name => 'mine.bin' });
          is_deeply(listing($dir), ['mine.bin'], 'named');
        }
        else {
          $h->saveInto($dir);
          is_deeply(listing($dir), [$expected], 'safe name');
          is(slurp("$dir/$expected"), file_for($url), 'the file');
        }
      });
    }
  }
  else {
    $add->('save() and saveInto() name the fs plugin', sub {
      my ($base) = @_;
      my (undef, $h) = handle(client($base), $slot);
      for my $err (refused(sub { $h->save('x') }), refused(sub { $h->saveInto('.') })) {
        is(code_of($err), 'binary_feature_inactive', 'inactive');
        like("$err", qr/fs plugin/, 'names the plugin');
      }
    });
  }

  return @out;
}


sub write_cases {
  my ($slot) = @_;
  my $label = $slot->{entity} . '.' . $slot->{op} . ('' eq $slot->{slot} ? '' : ':' . $slot->{slot});
  my $content = "RIFF\x00\xff$label\r\n--";
  my @out;
  my $add = sub { push @out, { name => "$label: $_[0]", run => $_[1] } };

  $add->('put() sends bytes and resolves to the entity', sub {
    my ($base) = @_;
    my $sdk = client($base);
    my ($ent, $h) = handle($sdk, $slot);
    is($h->put($sdk->binary->bytes($content)), $ent, 'answers the entity');
    is(arrivals()->[0]{body}, $content, 'the bytes');
    is($h->info->{etag}, '"v2"', 'etag');
  });

  $add->('a string is content, never a path', sub {
    my ($base) = @_;
    my (undef, $h) = handle(client($base), $slot);
    $h->put('/etc/passwd');
    is(arrivals()->[0]{body}, '/etc/passwd', 'the string');
  });

  $add->('an upload that is over, or has failed, leaves neither its context nor its source', sub {
    my ($base) = @_;
    my $dir = tmpdir();
    spew("$dir/up.bin", $content);
    my %makes = (bytes => sub { $_[0]->bytes($content) });
    $makes{path} = sub { $_[0]->path("$dir/up.bin") } if has('fs');
    $makes{stream} = sub { my @once = ($content); $_[0]->stream(sub { shift @once }) } if has('stream');
    for my $name (sort keys %makes) {
      # Where nothing is cleaned, what is explained is the call's own.
      for my $of ([$ETAG, {}], ['"other"', {}], [$ETAG, { clean => { active => $JFALSE } }]) {
        my ($match, $opts) = @$of;
        my $sdk = client($base, {}, $opts, { retry => { active => 0 } });
        my $left = outliving($sdk, $makes{$name}, sub {
          my ($source) = @_;
          my (undef, $h) = handle($sdk, $slot);
          is(eval { $h->put($source, { ifMatch => $match }, { explain => {} }); 1 } // 0, $ETAG eq $match ? 1 : 0,
            "$name, if it is $match") or diag("$@");
        });
        is($left, 0, 'nothing is left');
      }
    }
  });

  $add->('put() is conditional', sub {
    my ($base) = @_;
    my $sdk = client($base);
    my (undef, $h) = handle($sdk, $slot);
    is(refused(sub { $h->put($sdk->binary->bytes($content), { ifMatch => '"other"' }) })->{status},
      412, 'if-match other');
    $h->put($sdk->binary->bytes($content), { ifMatch => $ETAG });
    is(arrivals()->[1]{headers}{'if-match'}, $ETAG, 'if-match sent');
    is(refused(sub { $h->put($sdk->binary->bytes($content), { ifNoneMatch => '*' }) })->{status},
      412, 'if-none-match');
  });

  $add->('write: false refuses before any request, by handle and by operation', sub {
    my ($base) = @_;
    my $sdk = client($base, { write => $JFALSE });
    my ($ent, $h) = handle($sdk, $slot);
    is(code_of(refused(sub { $h->put($sdk->binary->bytes($content)) })), 'binary_denied', 'handle');
    my $op = $slot->{op};
    my $select = '' eq $slot->{slot} ? {} : { '$action' => $slot->{slot} };
    is(code_of(refused(sub { $ent->$op({ %{ params($slot->{point}) }, %$select,
      '$body' => $sdk->binary->bytes($content) }) })), 'binary_denied', 'operation');
    is(scalar @{ arrivals() }, 0, 'nothing arrived');
  });

  # The server waits before it closes, so this runs on one slot. Elsewhere than on Linux the
  # reset that follows can take its answer with it before it is read (RFC 9112, 9.6).
  $add->('an upload answered before it was read whole ends with that answer', sub {
    my ($base) = @_;
    my $sdk = client($base, { idle => 20_000, connect => 20_000 });
    my $large = 'x' x (16 << 20);
    my $pieces = sub {
      my $left = 16;
      return sub { $left-- > 0 ? substr($large, 0, 1 << 20) : undef };
    };
    my @sources = (['bytes', sub { $sdk->binary->bytes($large) }]);
    push @sources, ['a sized stream', sub { $sdk->binary->stream($pieces->(), { size => length $large }) }],
      ['a stream', sub { $sdk->binary->stream($pieces->()) }] if has('stream');
    my $put = sub {
      my ($fault, $how, $name, $source) = @_;
      set_fault($fault, $how);
      my (undef, $h) = handle($sdk, $slot);
      my $began = Time::HiRes::time();
      my $out = eval { $h->put($source->()) };
      my $err = $@;
      ok(Time::HiRes::time() - $began < 10, "$name: at once");
      return ($out, $err);
    };
    my $linux = 'linux' eq $^O;
    for my $of (map { my $of = $_; map { [$_, @$of] } 'ended', 'at once' } @sources) {
      my $is = "$of->[1], $of->[0]";
      my ($out, $err) = $put->('refuses', @$of);
      is_deeply([$out, code_of($err), $err->{status}], [undef, 'request_status', 413], "$is: the refusal")
        if $linux || -1 != $err->{status};
      ($out, $err) = $put->('takes', @$of);
      ok($out || !$linux && -1 == $err->{status}, "$is: the success") or diag("$err");
      ($out, $err) = $put->('drops', @$of);
      is_deeply([$out, $err->{status}], [undef, -1], "$is: no answer");
      like("$err", qr/Socket closed|Could not write/, 'what ended the sending');
    }
  }) if $slot == takes_any();

  # HTTP::Tiny asks a second time by itself where the connection of a PUT breaks.
  $add->('a request answered before it was read whole goes once, where that answer breaks off', sub {
    my ($base) = @_;
    my $sdk = client($base, {}, {}, { retry => { active => 0 } });
    set_fault('cuts');
    my $got = $sdk->direct({ path => '/x', method => 'PUT', body => { text => 'x' x (16 << 20) } });
    like("$got->{err}", qr/Unexpected end/, 'the answer is not whole') if 'linux' eq $^O;
    is(scalar @{ arrivals() }, 1, 'one request');
  }) if $slot == $FOUND->{write}[0];

  if (has('digest')) {
    $add->('put() sends a digest of the content', sub {
      my ($base) = @_;
      my $sdk = client($base);
      my (undef, $h) = handle($sdk, $slot);
      $h->put($sdk->binary->bytes($content), { digest => 'sha-256' });
      is(arrivals()->[0]{headers}{'repr-digest'}, sha('sha-256', $content), 'repr-digest');
    });
  }

  if (has('fs')) {
    $add->('put() streams a file named in code', sub {
      my ($base) = @_;
      my $dir = tmpdir();
      spew("$dir/up.bin", $content);
      my $sdk = client($base);
      my (undef, $h) = handle($sdk, $slot);
      my @seen;
      $h->put($sdk->binary->path("$dir/up.bin"), undef, { progress => sub { push @seen, $_[0] } });
      is(arrivals()->[0]{body}, $content, 'the file');
      is(arrivals()->[0]{headers}{'content-length'}, length $content, 'content-length');
      is($seen[-1]{count}, length $content, 'progress count');
    });

    $add->('a progress callback that dies changes nothing in a put()', sub {
      my ($base) = @_;
      my $dir = tmpdir();
      spew("$dir/up.bin", $content);
      my $sdk = client($base);
      my ($ent, $h) = handle($sdk, $slot);
      my $calls = 0;
      is($h->put($sdk->binary->path("$dir/up.bin"), undef,
        { progress => sub { $calls++; die "caller bug\n" } }), $ent, 'answers the entity');
      ok(0 < $calls, 'progress called');
      is(scalar @{ arrivals() }, 1, 'sent once');
      is(arrivals()->[0]{body}, $content, 'the whole file');
    });

    $add->('a file that holds no bytes arrives with a length of zero', sub {
      my ($base) = @_;
      my $dir = tmpdir();
      spew("$dir/empty.bin", '');
      my $sdk = client($base);
      my (undef, $h) = handle($sdk, $slot);
      $h->put($sdk->binary->path("$dir/empty.bin"));
      my $sent = arrivals()->[0];
      is_deeply([$sent->{body}, $sent->{headers}{'content-length'}], ['', 0], 'the request');
    });

    $add->('a failed upload of a file carries neither its bytes nor its path', sub {
      my ($base) = @_;
      my $dir = tmpdir();
      spew("$dir/secret-name.bin", $content);
      my $sdk = client($base);
      my (undef, $h) = handle($sdk, $slot);
      my $err = refused(sub { $h->put($sdk->binary->path("$dir/secret-name.bin"),
        { ifMatch => '"other"' }) });
      my $text = Voxgig::Struct::jsonify($err->can('to_h') ? $err->to_h : {}) . "$err"
        . Voxgig::Struct::jsonify({ spec => $err->{spec}, result => $err->{result} });
      unlike($text, qr/\Q$label\E/, 'no content');
      unlike($text, qr/secret-name/, 'no path');
    });
  }
  else {
    $add->('binary->path() names the fs plugin', sub {
      my ($base) = @_;
      my $err = refused(sub { client($base)->binary->path('x') });
      is(code_of($err), 'binary_feature_inactive', 'inactive');
      like("$err", qr/fs plugin/, 'names the plugin');
    });
  }

  # The transport sees the transfer it carries, and a reopen only where the
  # source can be read again.
  my $recording = sub {
    my ($seen) = @_;
    return { system => { fetch => sub {
      my ($url, $def) = @_;
      push @$seen, $def;
      my $body = '';
      if (ref $def->{body} eq 'CODE') { while (defined(my $c = $def->{body}->())) { $body .= $c } }
      $def->{sent} = $body;
      return ({ status => 200, statusText => 'OK', headers => { 'content-type' => 'application/json' },
        json => sub { {} }, body => '{}' }, undef);
    } } };
  };

  if (has('stream')) {
    $add->('a stream is sent as a write transfer, with no reopen', sub {
      my ($base) = @_;
      my @seen;
      my $sdk = client($base, {}, $recording->(\@seen));
      my (undef, $h) = handle($sdk, $slot);
      my @pieces = ($content);
      $h->put($sdk->binary->stream(sub { shift @pieces }));
      is($seen[0]{transfer}{direction}, 'write', 'direction');
      is($seen[0]{transfer}{slot}, $slot->{slot}, 'slot');
      ok(!exists $seen[0]{reopen}, 'no reopen');
    });

    $add->('a stream that holds no bytes arrives with a length of zero', sub {
      my ($base) = @_;
      my $sdk = client($base);
      my (undef, $h) = handle($sdk, $slot);
      $h->put($sdk->binary->stream(sub { undef }, { size => 0 }));
      my $sent = arrivals()->[0];
      is_deeply([$sent->{body}, $sent->{headers}{'content-length'}], ['', 0], 'the request');
    });

    for my $why ('the source broke mid-send', 'Socket closed by remote server: Broken pipe') {
      $add->("a source that fails mid-send under its transfer limits reports its own error at once: $why", sub {
        my ($base) = @_;
        my $sdk = client($base, { idle => 5000, connect => 5000 });
        my (undef, $h) = handle($sdk, $slot);
        my ($sent, $began) = (0, Time::HiRes::time());
        my $src = $sdk->binary->stream(sub {
          die "$why\n" if $sent++;
          return 'x' x 65536;
        });
        my $err = refused(sub { $h->put($src) });
        ok(Time::HiRes::time() - $began < 4, 'at once');
        is(code_of($err), 'binary_source_refused', 'refused');
        unlike(text_of($err), qr/$why/, 'without its own message');
        # The listener records the broken request once it sees the connection
        # end, which must not land in the next case.
        for (1 .. 100) { last if @{ arrivals() }; select(undef, undef, undef, 0.02) }
      });
    }

    $add->('a stream source moves past limit.buffer', sub {
      my ($base) = @_;
      my $sdk = client($base, {}, { limit => { buffer => 1024 } });
      my (undef, $h) = handle($sdk, $slot);
      my $n = 0;
      $h->put($sdk->binary->stream(sub { $n++ < 64 ? 'y' x 512 : undef }));
      is(length(arrivals()->[0]{body}), 32768, 'every byte');
    });
  }

  if (has('fs')) {
    $add->('a file is sent with a reopen that reads it again', sub {
      my ($base) = @_;
      my $dir = tmpdir();
      spew("$dir/again.bin", $content);
      my @seen;
      my $sdk = client($base, {}, $recording->(\@seen));
      my (undef, $h) = handle($sdk, $slot);
      $h->put($sdk->binary->path("$dir/again.bin"));
      is(ref $seen[0]{reopen}, 'CODE', 'reopen');
      my $again = $seen[0]{reopen}->();
      my $read = '';
      while (defined(my $c = $again->())) { $read .= $c }
      is($read, $content, 'the file again');
    });
  }

  if (has('stream')) {
    $add->('put() streams a source once, and refuses it spent', sub {
      my ($base) = @_;
      my $sdk = client($base);
      my (undef, $h) = handle($sdk, $slot);
      my @pieces = (substr($content, 0, 3), substr($content, 3));
      my $src = $sdk->binary->stream(sub { shift @pieces });
      $h->put($src);
      is(arrivals()->[0]{body}, $content, 'the stream');
      is(code_of(refused(sub { $h->put($src) })), 'binary_source_spent', 'spent');
    });
  }
  else {
    $add->('binary->stream() names the stream plugin', sub {
      my ($base) = @_;
      my $err = refused(sub { client($base)->binary->stream(sub { undef }) });
      is(code_of($err), 'binary_feature_inactive', 'inactive');
      like("$err", qr/stream plugin/, 'names the plugin');
    });
  }

  return @out;
}


sub multipart_cases {
  my ($slot) = @_;
  my $action = action_of($slot->{point});
  my $label = $slot->{entity} . '.' . $slot->{op} . (defined $action ? ":$action" : '');
  my ($field) = grep { $_->{binary} } @{ $slot->{point}{body}{fields} };
  my $content = "part\x00\xff$label";
  return ({ name => "$label: a multipart body carries its file part", run => sub {
    my ($base) = @_;
    my $sdk = client($base);
    my $src;
    if (has('fs')) {
      my $dir = tmpdir();
      spew("$dir/part.bin", $content);
      $src = $sdk->binary->path("$dir/part.bin", { type => 'application/octet-stream' });
    }
    elsif (has('stream')) {
      my @once = ($content);
      $src = $sdk->binary->stream(sub { shift @once }, { name => 'part.bin' });
    }
    else {
      $src = $sdk->binary->bytes($content, { name => 'part.bin' });
    }
    my $accessor = $slot->{accessor};
    my $op = $slot->{op};
    $sdk->$accessor()->$op({ %{ params($slot->{point}) },
      (defined $action ? ('$action' => $action) : ()), $field->{name} => $src });
    my $body = arrivals()->[0]{body};
    like($body, qr/filename="part\.bin"/, 'the file name');
    ok(index($body, $content) >= 0, 'the content');
  } });
}


# The test feature's byte store under the binary feature, offline: no
# listener, the mock answers every slot.
sub store_cases {
  my @out;
  my %reads = map { ($_->{entity} . "\x00" . $_->{slot} => $_) } @{ $FOUND->{read} };
  for my $slot (@{ $FOUND->{read} }) {
    my $label = $slot->{entity} . '.' . $slot->{op} . ('' eq $slot->{slot} ? '' : ':' . $slot->{slot});
    my $seed = pack('C*', map { ($_ * 13 + length $slot->{slot}) & 255 } 0 .. 999);
    my $add = sub { push @out, { name => "$label (store): $_[0]", run => $_[1] } };
    my $offline = sub {
      my ($extra) = @_;
      my $id = params($slot->{point});
      my $sdk = ProjectNameSDK->test({
        entity => { $slot->{entity} => { p1 => { id => 'p1', %$id } } },
        binary => { $slot->{entity} => { p1 => { ('' eq $slot->{slot} ? '$body' : $slot->{slot}) => {
          data => $seed, type => $slot->{point}{response}{media}, %{ $extra || {} } } } } },
      }, ProjectNameTestRunner::at_path({ feature => { binary => { active => $JTRUE } } }));
      return ($sdk, handle($sdk, $slot));
    };

    $add->('bytes() answers the seed', sub {
      my (undef, undef, $h) = $offline->();
      is($h->bytes, $seed, 'the seed');
      is($h->info->{size}, 1000, 'size');
      is(length $h->info->{etag}, 34, 'a strong etag');
      is($h->info->{digest}{verified} ? 1 : 0, has('digest'), 'verified');
    });

    $add->('a seed with no type is answered as the declared type', sub {
      my $sdk = ProjectNameSDK->test({
        entity => { $slot->{entity} => { p1 => { id => 'p1', %{ params($slot->{point}) } } } },
        binary => { $slot->{entity} => { p1 => { ('' eq $slot->{slot} ? '$body' : $slot->{slot}) => $seed } } },
      }, ProjectNameTestRunner::at_path({ feature => { binary => { active => $JTRUE } } }));
      my (undef, $h) = handle($sdk, $slot);
      is($h->bytes, $seed, 'the seed');
      is($h->info->{type}, $slot->{point}{response}{media}, 'the declared type');
    });

    $add->('bytes() reads ranges', sub {
      my (undef, undef, $h) = $offline->();
      is($h->bytes({ range => { start => 10, length => 5 } }), substr($seed, 10, 5), 'start, length');
      is_deeply($h->info->{range}, { start => 10, end => 14, total => 1000 }, 'info range');
      is($h->bytes({ range => { last => 4 } }), substr($seed, -4), 'last');
    });

    $add->('bytes() is conditional', sub {
      my (undef, undef, $h) = $offline->();
      $h->bytes;
      my $etag = $h->info->{etag};
      is($h->bytes({ ifMatch => $etag }), $seed, 'if-match');
      is(refused(sub { $h->bytes({ ifMatch => '"other"' }) })->{status}, 412, 'if-match other');
    });

    $add->('a seeded digest that does not hold', sub {
      my (undef, undef, $h) = $offline->({ digest => 'sha-256=:'
        . MIME::Base64::encode_base64(Digest::SHA::sha256('not the content'), '') . ':' });
      if (has('digest')) {
        is(code_of(refused(sub { $h->bytes })), 'binary_digest_mismatch', 'refused');
      }
      else {
        is($h->bytes, $seed, 'read');
        ok(!$h->info->{digest}{verified}, 'not verified');
      }
    });

    if (has('stream')) {
      $add->('stream() and pipe() answer the seed', sub {
        my (undef, undef, $h) = $offline->();
        my $reader = $h->stream;
        my $got = '';
        while (defined(my $c = $reader->read)) { $got .= $c }
        is($got, $seed, 'stream');
        my $piped = '';
        $h->pipe(sub { $piped .= $_[0] });
        is($piped, $seed, 'pipe');
      });
    }

    if (has('fs')) {
      for my $long (['ASCII', ('a' x 251) . '.bin'], ['multi-byte', "\x{20ac}" x 85]) {
        $add->("save() to a 255-byte $long->[0] name leaves no partial", sub {
          my (undef, $ent, $h) = $offline->();
          my $dir = tmpdir();
          my $name = $long->[1];
          my $probe = "$dir/$name";
          my $fh;
          unless (CORE::open($fh, '>', $probe)) {
            SKIP: { skip 'this file system holds no 255-byte name', 1 }
            return;
          }
          close $fh;
          unlink $probe;
          is($h->save("$dir/$name"), $ent, 'answers the entity');
          is(slurp("$dir/$name"), $seed, 'the file');
          opendir(my $dh, $dir) or die;
          is_deeply([grep { /\.part\z/ } readdir $dh], [], 'no partial left');
          closedir $dh;
        });
      }

      $add->('save() writes the seed', sub {
        my (undef, $ent, $h) = $offline->();
        my $dir = tmpdir();
        is($h->save("$dir/seed.bin"), $ent, 'answers the entity');
        is(slurp("$dir/seed.bin"), $seed, 'the file');
      });
    }
  }

  for my $slot (@{ $FOUND->{write} }) {
    next unless $reads{ $slot->{entity} . "\x00" . $slot->{slot} };
    my $read = $reads{ $slot->{entity} . "\x00" . $slot->{slot} };
    my $label = $slot->{entity} . '.' . $slot->{op} . ('' eq $slot->{slot} ? '' : ':' . $slot->{slot});
    my $add = sub { push @out, { name => "$label (store): $_[0]", run => $_[1] } };
    my $offline = sub {
      my ($net, $features) = @_;
      my $sdk = ProjectNameSDK->test({
        entity => { $slot->{entity} => { p1 => { id => 'p1', %{ params($slot->{point}) } } } },
        binary => { $slot->{entity} => { p1 => { ('' eq $slot->{slot} ? '$body' : $slot->{slot}) =>
          { data => 'before', type => $read->{point}{response}{media} } } } },
        net => $net // {},
      }, ProjectNameTestRunner::at_path({ feature => $features // { binary => { active => $JTRUE } } }));
      my ($ent, $h) = handle($sdk, $slot);
      $ent->match_set({ %{ held($read) }, %{ held($slot) } });
      return ($sdk, $ent, $h);
    };

    $add->('put() is conditional, then read back', sub {
      my ($sdk, undef, $h) = $offline->();
      is(refused(sub { $h->put($sdk->binary->bytes('after'), { ifMatch => '"other"' }) })->{status},
        412, 'if-match other');
      is(refused(sub { $h->put($sdk->binary->bytes('after'), { ifNoneMatch => '*' }) })->{status},
        412, 'if-none-match');
      $h->bytes;
      my $before = $h->info->{etag};
      $h->put($sdk->binary->bytes('after'), { ifMatch => $before });
      is($h->bytes, 'after', 'read back');
      isnt($h->info->{etag}, $before, 'a new etag');
    });

    $add->('a fault inside a body strikes the next read, not the answer to a put()', sub {
      my ($sdk, undef, $h) = $offline->({ body => { cut => { after => 3, times => 1 } } },
        { binary => { active => $JTRUE, attempts => 1 }, retry => { active => 0 } });
      $h->put($sdk->binary->bytes('after'));
      is(code_of(refused(sub { $h->bytes })), 'binary_truncated', 'the next read');
      is($h->bytes, 'after', 'the one after that');
    });

    if (has('digest')) {
      $add->('put() with a digest is accepted', sub {
        my ($sdk, undef, $h) = $offline->();
        $h->put($sdk->binary->bytes('digested'), { digest => 'sha-256' });
        is($h->bytes, 'digested', 'read back');
      });
    }

    if (has('stream')) {
      $add->('put() of a stream is read back whole', sub {
        my ($sdk, undef, $h) = $offline->();
        my @pieces = ('two ', 'chunks');
        $h->put($sdk->binary->stream(sub { shift @pieces }));
        is($h->bytes, 'two chunks', 'read back');
      });
    }
  }
  return @out;
}

note("binary: store skipped, $READ") if $READ;
my @STORE = store_cases();
my ($sran, $sfailed) = (0, 0);
for my $kase (@STORE) {
  $sran++;
  my $ok = subtest $kase->{name} => sub {
    my $done = eval { $kase->{run}->(); 1 };
    fail($kase->{name} . ': ' . (ref $@ ? code_of($@) . ' ' . "$@" : $@)) unless $done;
  };
  $sfailed++ unless $ok;
}
note("binary: store ran $sran case(s), $sfailed failed");


# Each call through a slot's handle takes the query, header and cookie
# arguments of its endpoint from the entity's match. The transport is scripted:
# it keeps what each request carried of them.
my $ARGFILE = 'FILE-' . 'z' x 995;

sub declared {
  my ($point, @kinds) = @_;
  my $args = ref $point eq 'HASH' && ref $point->{args} eq 'HASH' ? $point->{args} : {};
  return map { ref $args->{$_} eq 'ARRAY' ? @{ $args->{$_} } : () } @kinds;
}

sub required {
  my ($point, $name) = @_;
  my $exist = ref $point eq 'HASH' && ref $point->{select} eq 'HASH' ? $point->{select}{exist} : undef;
  return ref $exist eq 'ARRAY' && (grep { $name eq $_ } @$exist) ? 1 : 0;
}

# A value of its own for the nth argument, where its type is a plain one.
sub plain_value {
  my ($arg, $n) = @_;
  my $type = ($arg->{type} // '') =~ s/[^A-Z]//gr;
  return $type =~ /\A(?:STRING|ANY)\z/ ? "a$n" : $type =~ /\A(?:INTEGER|NUMBER)\z/ ? 10 + $n : undef;
}

# The arguments an endpoint takes outside its path that hold one plain value,
# each by a name no other one has.
sub slot_args {
  my ($point) = @_;
  my (@out, %named);
  $named{ $_->{name} }++ for declared($point, qw(params query header cookie));
  for my $kind (qw(query header cookie)) {
    for my $arg (declared($point, $kind)) {
      my $wire = $arg->{orig} // $arg->{name};
      my $value = plain_value($arg, scalar @out);
      next if !defined $value || 1 < $named{ $arg->{name} } || ('header' eq $kind && $SET_HEADERS{ lc $wire });
      push @out, { kind => $kind, name => $arg->{name}, wire => $wire, value => $value,
        needed => required($point, $arg->{name}) };
    }
  }
  return @out;
}

sub changed {
  my ($arg) = @_;
  return { %$arg, value => $arg->{value} =~ /\A\d+\z/ ? $arg->{value} + 100 : "$arg->{value}x" };
}

sub named { return map { ($_->{name} => $_->{value}) } @_ }

# What a request carries under any name of these arguments, and what it is to.
sub carried {
  my ($url, $headers, @args) = @_;
  my @out;
  my $note = sub {
    my ($kind, $name, $value) = @_;
    my $key = sub { 'header' eq $kind ? lc $_[0] : $_[0] };
    return if 'header' eq $kind && $SET_HEADERS{ lc $name };
    push @out, $kind . ' ' . $key->($name) . "=$value"
      if grep { $key->($name) eq $key->($_) } map { @$_{qw(name wire)} } @args;
  };
  my ($query) = $url =~ /\?([^#]*)/;
  for my $pair (split /&/, $query // '') {
    $note->('query', map { s/%([0-9A-Fa-f]{2})/chr hex $1/ger } split /=/, $pair, 2);
  }
  for my $name (keys %{ $headers || {} }) {
    $note->('header', $name, $headers->{$name});
    next unless 'cookie' eq lc $name;
    $note->('cookie', split /=/, $_, 2) for split /;\s*/, $headers->{$name};
  }
  return [sort @out];
}

sub expected {
  return [sort map { "$_->{kind} " . ('header' eq $_->{kind} ? lc $_->{wire} : $_->{wire}) . "=$_->{value}" } @_];
}

# The slot's handle on an entity that holds `match` alone, and what each
# request carried. A read is cut short at each of `cuts` in turn, or answered
# by a record.
sub argued {
  my ($slot, $args, $match, %with) = @_;
  my @sent;
  my @cuts = @{ $with{cuts} || [] };
  my $fetch = sub {
    my ($url, $def) = @_;
    push @sent, carried($url, $def->{headers}, @$args);
    return ({ status => 200, statusText => 'OK', headers => { 'content-type' => 'application/json' },
      json => sub { { id => 'p1' } }, body => '{"id":"p1"}' }, undef) if $with{record} || 'load' ne $slot->{op};
    my ($first, $last) = header_of($def->{headers}, 'range') =~ /\Abytes=(\d+)-(\d+)\z/;
    my $start = $first // 0;
    my $part = substr($ARGFILE, $start, ($last // length($ARGFILE) - 1) - $start + 1);
    my $size = length $part;
    my $headers = { 'content-type' => $slot->{point}{response}{media} // 'application/octet-stream',
      'content-length' => $size, 'etag' => $ETAG };
    $headers->{'content-range'} = "bytes $start-" . ($start + $size - 1) . '/' . length $ARGFILE if defined $first;
    return (reply(defined $first ? 206 : 200, $headers, substr($part, 0, shift(@cuts) // $size)), undef);
  };
  my $sdk = client('http://api.test', $with{opts}, { system => { fetch => $fetch },
    ($with{params} ? (params => $with{params}) : ()) }, $with{feature});
  my $accessor = $slot->{accessor};
  my $ent = $sdk->$accessor();
  $ent->match_set($match);
  my $h = '' eq $slot->{slot} ? $ent->binary : $ent->binary($slot->{slot});
  my $call = sub {
    my ($ctrl) = @_;
    return 'load' eq $slot->{op} ? $h->bytes(undef, $ctrl) : $h->put($sdk->binary->bytes($ARGFILE), undef, $ctrl);
  };
  return (\@sent, $ent, $h, $call);
}

# The slots that take one, where no other endpoint of the operation serves the slot.
sub argument_cases {
  my @out;
  for my $slot (@{ $FOUND->{read} }, @{ $FOUND->{write} }) {
    my @args = slot_args($slot->{point});
    my $ops = $CONFIG->{entity}{ $slot->{entity} }{op};
    my @points = @{ $ops->{ $slot->{op} }{points} };
    next unless @args && 1 == grep { $slot->{slot} eq (action_of($_) // '') } @points;
    my @needed = grep { $_->{needed} } @args;
    my @others = map { changed($_) } @args;
    my $matching = sub { return { %{ held($slot) }, named(@_) } };
    my $add = sub {
      push @out, { name => "$slot->{entity}.$slot->{op}:" . ('' eq $slot->{slot} ? '(unnamed)' : $slot->{slot}) .
        ": $_[0]", run => $_[1] };
    };

    $add->('each argument the match holds is sent once, by its own name', sub {
      my ($sent, undef, $h, $call) = argued($slot, \@args, $matching->(@args));
      $call->();
      my $times = 1;
      if ('load' eq $slot->{op}) {
        $h->bytes({ range => { start => 0, length => 5 } });
        my $reader = has('stream') ? $h->stream : undef;
        1 while $reader && defined $reader->read;
        $times = $reader ? 3 : 2;
      }
      is_deeply($sent, [(expected(@args)) x $times], 'each request');
    });

    $add->('an argument the match leaves out is not sent', sub {
      my ($sent, undef, undef, $call) = argued($slot, \@args, $matching->(@needed));
      $call->();
      is_deeply($sent, [expected(@needed)], 'the ones it holds');
    });

    my %names = map { ($_->{name} => 1) } declared($slot->{point}, qw(params query header cookie));
    if (my @renamed = grep { !$names{ $_->{wire} } } @args) {
      $add->('the match may hold an argument by the name it is sent under', sub {
        my $match = $matching->(@args);
        for my $arg (@renamed) {
          delete $match->{ $arg->{name} };
          $match->{ $arg->{wire} } = $arg->{value};
        }
        my ($sent, undef, undef, $call) = argued($slot, \@args, $match);
        $call->();
        is_deeply($sent, [expected(@args)], 'sent');
      });
    }

    $add->('a call leaves the match as it was, and the next one sends what it then holds', sub {
      my ($sent, $ent, undef, $call) = argued($slot, \@args, $matching->(@args));
      $call->() for 1 .. 2;
      is_deeply($ent->match_get, $matching->(@args), 'the match');
      $ent->match_set($matching->(@others));
      $call->();
      is_deeply($sent, [(expected(@args)) x 2, expected(@others)], 'each request');
    });

    if (my ($header) = grep { 'header' eq $_->{kind} } @args) {
      $add->('a header the call passes itself is sent instead', sub {
        my ($sent, undef, undef, $call) = argued($slot, \@args, $matching->(@args));
        $call->({ headers => { $header->{wire} => 'own' } });
        is_deeply($sent, [expected(map { $_ == $header ? { %$_, value => 'own' } : $_ } @args)], 'sent');
      });
    }

    if (my @query = grep { 'query' eq $_->{kind} } @args) {
      $add->("the match comes before the client's params, which give what it lacks", sub {
        my %params = named(map { changed($_) } @query);
        my ($sent, $ent, undef, $call) = argued($slot, \@args, $matching->(@args), params => \%params);
        $call->();
        my $less = $matching->(@args);
        delete $less->{$_} for keys %params;
        $ent->match_set($less);
        $call->();
        is_deeply($sent, [expected(@args),
          expected(map { 'query' eq $_->{kind} ? changed($_) : $_ } @args)], 'each request');
      });
    }

    # An operation's only endpoint is taken whatever the match lacks.
    if (@needed && '' ne $slot->{slot} && 1 < @points) {
      $add->('a required argument the match lacks stops the call before a request', sub {
        my $match = $matching->(@args);
        delete $match->{ $needed[-1]{name} };
        my ($sent, undef, undef, $call) = argued($slot, \@args, $match);
        is(code_of(refused($call)), 'point_no_match', 'refused');
        is_deeply($sent, [], 'nothing sent');
      });
    }

    my ($plain) = grep { !defined action_of($_) && !($_->{response} || {})->{binary} }
      @{ ($ops->{load} || {})->{points} || [] };
    my @shared = grep {
      my $arg = $_;
      !required($plain, $arg->{name}) && grep { $arg->{name} eq $_->{name} } declared($plain, $arg->{kind});
    } @args;
    if (@shared) {
      $add->("the entity's own load takes them from its call alone", sub {
        my ($sent, $ent) = argued($slot, \@shared, $matching->(@args), record => 1);
        $ent->load(params($plain));
        $ent->load({ %{ params($plain) }, named(@shared) });
        is_deeply($sent, [[], expected(@shared)], 'each request');
      });
    }

    # What every call gives, each a value of its type where that is a plain one.
    my @every = map { +{ name => $_->{name}, value => plain_value($_, 0) } }
      grep { defined held($slot)->{ $_->{name} } } declared($slot->{point}, qw(params query header cookie));
    if (($CONFIG->{feature} || {})->{validate} && !grep { !defined $_->{value} } @every) {
      $add->('validate passes what the match holds, strict or not', sub {
        for my $strict ($JFALSE, $JTRUE) {
          my ($sent, undef, undef, $call) = argued($slot, \@args, $matching->(@every, @args),
            feature => { validate => { active => $JTRUE, strict => $strict } });
          $call->();
          is_deeply($sent, [expected(@args)], 'sent');
        }
      });
    }

    if ('load' eq $slot->{op} && has('fs') && has('resume')) {
      $add->('a save that is resumed sends them on each request, from a kept token too', sub {
        my $file = File::Spec->catfile(tmpdir(), 'args.bin');
        my ($sent, undef, $h) = argued($slot, \@args, $matching->(@args), cuts => [400]);
        $h->save($file);
        ok(slurp($file) eq $ARGFILE, 'the whole file');
        is_deeply($sent, [(expected(@args)) x 2], 'each request');

        unlink $file;
        (undef, undef, $h) = argued($slot, \@args, $matching->(@args), cuts => [400], opts => { attempts => 1 });
        my $token = refused(sub { $h->save($file, { keepPartial => $JTRUE }) })->{resume};
        ($sent, undef, $h) = argued($slot, \@args, $matching->(@args));
        $h->save($file, { resume => $token });
        ok(slurp($file) eq $ARGFILE, 'the whole file from a token');
        is_deeply($sent, [expected(@args)], 'the rest of it');
      });
    }
  }
  return @out;
}

{
  my @cases = argument_cases();
  my ($aran, $afailed) = (0, 0);
  note('binary: arguments skipped, this SDK declares no binary slot that takes an argument outside its path')
    unless @cases;
  for my $kase (@cases) {
    $aran++;
    my $ok = subtest "arguments: $kase->{name}" => sub {
      my $done = eval { $kase->{run}->(); 1 };
      fail($kase->{name} . ': ' . (ref $@ ? code_of($@) . ' ' . "$@" : $@)) unless $done;
    };
    $afailed++ unless $ok;
  }
  note("binary: arguments ran $aran case(s), $afailed failed");
}


my @CASES = (
  (map { read_cases($_) } @{ $FOUND->{read} }),
  (map { write_cases($_) } @{ $FOUND->{write} }),
  (map { multipart_cases($_) } @{ $FOUND->{multipart} }),
);

# The listener forks per connection, stalls in sleep and is stopped by a
# signal, none of which a perl that forks threads delivers (Windows).
if ($^O eq 'MSWin32') {
  note('binary: skipped, this perl forks threads (Windows)');
  done_testing();
  exit 0;
}

my ($PID, $BASE) = listen_once();
my ($ran, $failed) = (0, 0);

ok(0 < @CASES, 'this SDK has a binary slot to drive') unless $NOSLOT;

for my $kase (@CASES) {
  $ran++;
  set_fault();
  my $ok = subtest $kase->{name} => sub {
    my $done = eval { $kase->{run}->($BASE); 1 };
    fail($kase->{name} . ': ' . (ref $@ ? code_of($@) . ' ' . "$@" : $@)) unless $done;
  };
  $failed++ unless $ok;
}


# What a server, a supplied transport or the local file system may do to a
# transfer, each answered by a rule: mostly on a scripted system.fetch, so no
# case depends on a clock.

sub text_of {
  my ($err, @more) = @_;
  my $h = Scalar::Util::blessed($err) && $err->can('to_h') ? $err->to_h : $err;
  return join "\n", "$err", $JSONX->encode([$h]), map { $JSONX->encode([$_]) } @more;
}

sub partials { [ grep { /\.part\z/ } @{ listing($_[0]) } ] }

# A system.fetch answering each request from a script, counting them; the
# request body is read whole only where `drain` says so.
sub scripted {
  my ($reply, $drain) = @_;
  my @calls;
  my $fetch = sub {
    my ($url, $def) = @_;
    my $size = 0;
    if ($drain && ref $def->{body} eq 'CODE') {
      while (defined(my $c = $def->{body}->())) { $size += length $c }
    }
    elsif (defined $def->{body} && !ref $def->{body}) {
      $size = length $def->{body};
    }
    push @calls, { url => $url, def => { map { ($_ => $def->{$_}) } grep { 'transfer' ne $_ }
      keys %$def }, size => $size };
    return ($reply->($url, $def, scalar @calls), undef);
  };
  return (\@calls, $fetch);
}

# An answer of the transport contract: its body a string, or a reader; its
# cancel recorded in `$seen`.
sub reply {
  my ($status, $headers, $body, $seen) = @_;
  $seen //= {};
  my $whole = $body;
  my $stream = ref $body eq 'CODE' ? $body : sub { my $c = $whole; $whole = undef; $c };
  return { status => $status, statusText => 'X', headers => { %{ $headers || {} } },
    json => sub { undef }, stream => $stream, cancel => sub { $seen->{cancelled}++ } };
}

# A body of `$chunks` chunks of `$size` bytes that counts what was pulled.
sub counted {
  my ($chunks, $size) = @_;
  my $seen = { pulls => 0, cancelled => 0 };
  my $reader = sub {
    $seen->{pulls}++;
    return undef if $chunks < $seen->{pulls};
    return chr($seen->{pulls} & 255) x $size;
  };
  return ($seen, $reader);
}

sub via {
  my ($fetch, $opts, $sdkopts, $features) = @_;
  return client('http://api.test', $opts, { %{ $sdkopts || {} }, system => { fetch => $fetch } }, $features);
}

# A project may start retry for every client, which asks again after an error.
my $ONCE = { retry => { active => 0 } };

sub json_reply { reply(200, { 'content-type' => 'application/json' }, $_[0] // '{}') }

# An SDK without a feature makes the base feature for its name.
my $featured = sub {
  my $f = eval { ProjectNameConfig::make_feature($_[0]) };
  return ref $f && ref($f) !~ /BaseFeature\z/ ? 1 : 0;
};

sub hardening_cases {
  my @out;
  my $add = sub { push @out, { name => $_[0], run => $_[1] } };
  my $read = $FOUND->{read}[0];
  my ($write) = grep { my $w = $_; grep { $_->{entity} eq $w->{entity} && $_->{slot} eq $w->{slot} }
    @{ $FOUND->{read} } } @{ $FOUND->{write} };
  $write //= $FOUND->{write}[0];
  my $multi = $FOUND->{multipart}[0];
  my $media = ($read ? $read->{point}{response}{media} : undef) // 'application/octet-stream';
  my $FILE = 'FILE-' . ('x' x 995);
  my $typed = sub { +{ 'content-type' => $media, @_ } };

  if ($read) {
    $add->('H1: a 204, a 300 and a redirect past the hop limit are their status errors', sub {
      for my $pair ([204, undef], [300, 'CHOICES']) {
        my ($calls, $fetch) = scripted(sub { reply($pair->[0], $typed->(), $pair->[1]) });
        my $err = refused(sub { (handle(via($fetch), $read))[1]->bytes });
        is(code_of($err), 'request_status', $pair->[0]);
        is($err->{status}, $pair->[0], 'status');
      }
      my ($calls, $fetch) = scripted(sub { reply(302, $typed->(location => $_[0]), 'NOT-THE-FILE') });
      my $err = refused(sub { (handle(via($fetch), $read))[1]->bytes });
      is(code_of($err), 'request_status', 'past the limit');
      is($err->{status}, 302, 'status');
      is(scalar @$calls, 6, 'hops');
    });

    $add->('H2: a Content-Range other than the range asked, or unparsable, is refused', sub {
      for my $row ([{ last => 10 }, 'bytes 0-9/*'], [{ start => 0, length => 10 }, 'bytes 0-9/5'],
        [{ start => 5, length => 3 }, 'bytes 7-5/*'],
        [{ start => 0, length => 10 }, 'bytes 0-9/99999999999999999999'],
        [{ start => 0, length => 10 }, 'bytes +0-9/10'], [{ start => 0, length => 10 }, 'bytes 0x0-9/10'],
        [{ last => 4 }, 'bytes 6-9/abc'], [{ last => 4 }, 'bytes 6-9/0x0a']) {
        my ($range, $header) = @$row;
        my (undef, $fetch) = scripted(sub { reply(206, $typed->('content-range' => $header,
          'content-length' => 10), substr($FILE, 0, 10)) });
        is(code_of(refused(sub { (handle(via($fetch), $read))[1]->bytes({ range => $range }) })),
          'binary_truncated', $header);
      }
      my (undef, $fetch) = scripted(sub { reply(206, $typed->('content-range' => 'bytes 0-9/1000',
        'content-length' => 10), substr($FILE, 0, 10)) });
      is((handle(via($fetch), $read))[1]->bytes({ range => { start => 0, length => 10 } }),
        substr($FILE, 0, 10), 'the range');
    });

    $add->('H3: a Content-Length not all digits is undeclared; one that does not fit is too large', sub {
      my (undef, $hex) = scripted(sub { reply(200, $typed->('content-length' => '0x10'), $FILE) });
      is(length((handle(via($hex), $read))[1]->bytes), length $FILE, 'undeclared');
      my (undef, $big) = scripted(sub { reply(200, $typed->('content-length' => '99999999999999999999'),
        $FILE) });
      is(code_of(refused(sub { (handle(via($big), $read))[1]->bytes })), 'binary_too_large', 'too large');
    });

    $add->('H4: a body that ends before its declared length is binary_truncated, its cause unseen', sub {
      my $n = 0;
      my (undef, $fetch) = scripted(sub { reply(200, $typed->('content-length' => 10), sub {
        die "terminated at /local/x\n" if $n++;
        return "\x00" x 5;
      }) });
      my $err = refused(sub { (handle(via($fetch), $read))[1]->bytes });
      is(code_of($err), 'binary_truncated', 'truncated');
      unlike(text_of($err), qr{/local/x}, 'the cause unseen');
    });

    $add->('H5: a numeric option out of range takes its default; a range past 2^53 is invalid', sub {
      if (has('stream')) {
        for my $bad (-1, 'NaN', 9**9**9, 1.5) {
          my (undef, $fetch) = scripted(sub { reply(200, $typed->(), $FILE) });
          # The options' own validation may refuse a value before any call.
          my $sdk = eval { via($fetch, { size => { max => $bad } }) };
          unless ($sdk) {
            note("H5: size.max $bad is refused by the options validation");
            next;
          }
          my $reader = (handle($sdk, $read))[1]->stream;
          my $n = 0;
          while (defined(my $c = $reader->read)) { $n += length $c }
          is($n, length $FILE, "size.max $bad");
        }
      }
      my ($calls, $fetch) = scripted(sub { reply(200, $typed->(), $FILE) });
      is(code_of(refused(sub { (handle(via($fetch), $read))[1]->bytes({
        range => { start => 9007199254740991, length => 2 } }) })), 'binary_range_invalid', 'range');
      is(scalar @$calls, 0, 'no request');
    });

    $add->('H6: a digest that does not parse fails closed; of two, the last counts', sub {
      my (undef, $bad) = scripted(sub { reply(200, $typed->('repr-digest' => 'sha-256=:not base64!:'),
        $FILE) });
      is(code_of(refused(sub { (handle(via($bad), $read))[1]->bytes })), 'binary_digest_mismatch',
        'refused');
      my (undef, $twice) = scripted(sub { reply(200, $typed->('repr-digest' => sha('sha-256', 'x')
        . ', ' . sha('sha-256', $FILE)), $FILE) });
      my (undef, $h) = handle(via($twice), $read);
      is($h->bytes, $FILE, 'the file');
      is($h->info->{digest}{verified} ? 1 : 0, has('digest'), 'verified');
    });

    $add->('H7: an error answer to a file point is read to 64 KiB, the rest cancelled', sub {
      my ($seen, $body) = counted(1024, 1024);
      my (undef, $fetch) = scripted(sub { reply(500, { 'content-type' => 'application/json' }, $body,
        $seen) });
      my $err = refused(sub { (handle(via($fetch), $read))[1]->bytes });
      is($err->{status}, 500, 'status');
      ok($seen->{pulls} <= 64 + 3, "pulled $seen->{pulls} chunks of the error body");
      ok($seen->{cancelled}, 'the rest cancelled');
    });

    $add->('H13: the explain record never holds the transfer record', sub {
      my $canary = 'H13-CANARY-' . ('z' x 40);
      my (undef, $fetch) = scripted(sub { reply(200, $typed->(), $canary) });
      my $explain = {};
      (handle(via($fetch), $read))[1]->bytes(undef, { explain => $explain });
      ok(ref $explain->{fetchdef} eq 'HASH', 'an explain record');
      ok(!exists $explain->{fetchdef}{transfer} && !exists $explain->{fetchdef}{reopen},
        'the transfer is not shown');
      unlike($JSONX->encode([$explain]), qr/H13-CANARY/, 'the content is not in the record');
    });

    $add->('H16: a refused or abandoned download releases its body', sub {
      my ($wrong, $body) = counted(10, 100);
      my (undef, $fetch) = scripted(sub { reply(200, { 'content-type' => 'text/html' }, $body, $wrong) });
      is(code_of(refused(sub { (handle(via($fetch), $read))[1]->bytes })), 'binary_type_unexpected',
        'refused');
      ok($wrong->{cancelled}, 'the refused body was cancelled');
      if (has('stream')) {
        my ($left, $lbody) = counted(10, 100);
        my (undef, $t) = scripted(sub { reply(200, $typed->(), $lbody, $left) });
        my $reader = (handle(via($t), $read))[1]->stream;
        ok(defined $reader->read, 'a chunk');
        undef $reader;
        ok($left->{cancelled}, 'an abandoned stream() cancelled its body');
      }
    });

    $add->('H17: the feature knows its records weakly', sub {
      my $record;
      my (undef, $fetch) = scripted(sub {
        $record = $_[1]{transfer};
        Scalar::Util::weaken($record);
        reply(200, $typed->(), $FILE);
      });
      my ($ent, $h) = handle(via($fetch), $read);
      is($h->bytes, $FILE, 'read');
      ok(!defined $record, 'the transfer record is freed with its call');
      my $info = $h->info;
      Scalar::Util::weaken($info);
      my $entity = $ent;
      Scalar::Util::weaken($entity);
      undef $h;
      undef $ent;
      ok(!defined $info, 'info is freed with the entity');
      ok(!defined $entity, 'the feature keeps no entity alive');
    });

    $add->('H47: an answer that comes once the transfer timer has lapsed is let go', sub {
      my %shapes;
      # The alarm's die lands in the fetch, which answers all the same.
      my $lapsed = { cancelled => 0 };
      my ($calls, $late) = scripted(sub {
        eval { Time::HiRes::sleep(5); 1 };
        return reply(200, $typed->(), $FILE, $lapsed);
      });
      my $once = via($late, { connect => 20 }, {}, $ONCE);
      is(code_of(refused(sub { (handle($once, $read))[1]->bytes })),
        'timeout', 'at the lapse: the read timed out');
      is(scalar @$calls, 1, 'at the lapse: one request');
      $shapes{'at the lapse'} = $lapsed->{cancelled};
      # Where no alarm can be armed, the socket's own timeout stands in.
      my $beside = { cancelled => 0 };
      my $sdk = via(sub { die "not asked\n" });
      my $u = $sdk->get_utility;
      my $ctx = $u->{make_context}->({ opname => 'load', client => $sdk, utility => $u }, undef);
      my ($res, $err) = ProjectNameUtilities::socket_timed_transfer($ctx,
        { method => 'GET', headers => {} },
        sub { (reply(200, $typed->(), $FILE, $beside), 'Timed out while waiting for socket') }, 20, 0);
      ok(!defined $res && 'timeout' eq code_of($err), 'beside a timeout: the read timed out');
      $shapes{'beside a timeout'} = $beside->{cancelled};
      is_deeply(\%shapes, { 'at the lapse' => 1, 'beside a timeout' => 1 }, 'the answers were let go '
        . join(', ', map { "$_ $shapes{$_}" } sort keys %shapes) . ' time(s)');
    });

    if ($ProjectNameUtilities::ALARM) {
      $add->('an alarm that the application set goes on through a transfer', sub {
        my $rang = 0;
        local $SIG{ALRM} = sub { $rang++ };
        Time::HiRes::alarm(20);
        my (undef, $quick) = scripted(sub { reply(200, $typed->(), $FILE) });
        is((handle(via($quick), $read))[1]->bytes, $FILE, 'the file');
        my $left = Time::HiRes::alarm(0);
        ok(15 < $left && $left <= 20, "$left of 20 seconds left after a read");

        my (undef, $still) = scripted(sub {
          eval { Time::HiRes::sleep(5); 1 };
          return reply(200, $typed->(), $FILE);
        });
        Time::HiRes::alarm(20);
        my $once = via($still, { connect => 20 }, {}, $ONCE);
        is(code_of(refused(sub { (handle($once, $read))[1]->bytes })), 'timeout', 'the transfer has its own limit');
        $left = Time::HiRes::alarm(0);
        ok(15 < $left && $left < 20, "$left of 20 seconds left after that limit");

        if (has('stream')) {
          my ($seen, $body) = counted(64, 1024);
          my (undef, $fetch) = scripted(sub { reply(200, $typed->(), $body, $seen) });
          Time::HiRes::alarm(20);
          my $reader = (handle(via($fetch), $read))[1]->stream;
          1 while defined $reader->read;
          $left = Time::HiRes::alarm(0);
          ok(15 < $left && $left < 20, "$left of 20 seconds left after $seen->{pulls} reads of a stream");
        }
        is($rang, 0, 'it did not ring before it was due');
      });
    }

    if (has('stream')) {
      $add->('H42: a stream() that was never read is let go by cancel()', sub {
        for my $times (1, 2) {
          my ($seen, $body) = counted(64, 1024);
          my (undef, $fetch) = scripted(sub { reply(200, $typed->(), $body, $seen) });
          my $reader = (handle(via($fetch), $read))[1]->stream;
          $reader->cancel for 1 .. $times;
          ok($seen->{cancelled}, "$times: the response of an unread stream was let go");
          is($seen->{pulls}, 0, "$times: nothing read");
        }
      });

      $add->('H19: a slow reader holds the download back', sub {
        my ($seen, $body) = counted(64, 1024);
        my (undef, $fetch) = scripted(sub { reply(200, $typed->(), $body, $seen) });
        my $reader = (handle(via($fetch), $read))[1]->stream;
        $reader->read for 1 .. 3;
        ok($seen->{pulls} <= 3 + 3, "pulled $seen->{pulls} for 3 read");
        $reader->cancel;
      });
    }

    $add->('H20: a supplied fetch is asked not to follow, and its own redirect is refused', sub {
      my ($calls, $hop) = scripted(sub { reply(302, $typed->(location => 'http://elsewhere.test/f'), '') });
      is(code_of(refused(sub { (handle(via($hop), $read))[1]->bytes })), 'binary_redirect_refused',
        'its 3xx is decided by the hop rule');
      is($calls->[0]{def}{redirect}, 'manual', 'asked not to follow');
      my (undef, $followed) = scripted(sub { +{ %{ reply(200, $typed->(), $FILE) }, redirected => 1,
        url => 'http://elsewhere.test/f' } });
      is(code_of(refused(sub { (handle(via($followed), $read))[1]->bytes })), 'binary_redirect_refused',
        'a redirect it followed');
      my (undef, $moved) = scripted(sub { +{ %{ reply(200, $typed->(), $FILE) },
        url => 'http://elsewhere.test/f' } });
      is(code_of(refused(sub { (handle(via($moved), $read))[1]->bytes })), 'binary_redirect_refused',
        'a final URL on another origin');
    });

    $add->('a file that is not ready is asked for again by the same request, and no cache keeps that answer', sub {
      for my $features ({}, ($CONFIG->{feature} || {})->{cache} ? { cache => { active => $JTRUE } } : ()) {
        my ($calls, $fetch) = scripted(sub { 2 < $_[2] ? reply(200, $typed->(), $FILE)
          : reply(202, { 'content-type' => 'application/json', 'retry-after' => '0' }, '{}') });
        is((handle(via($fetch, {}, {}, $features), $read))[1]->bytes, $FILE, 'the file');
        my %asked = map { ($JSONX->encode([$_->{url}, $_->{def}{method}, $_->{def}{headers}]) => 1) } @$calls;
        is_deeply([scalar @$calls, scalar keys %asked], [3, 1], 'what is asked');
      }
    });

    $add->('a wait is a count of seconds or an HTTP date, and nothing else', sub {
      my $wait = sub { ProjectNameUtilities::retry_after_ms($_[0], 1767323045000) };
      my %waits = ('7' => 7000, " 7\t" => 7000, '0' => 0, 'Fri, 02 Jan 2026 03:04:12 GMT' => 7000,
        'Fri, 02 Jan 2026 03:04:60 GMT' => 55000, 'Fri, 02 Jan 2026 03:04:04 GMT' => 0,
        'Fri, 01 Jan 2027 03:04:05 GMT' => 364 * 86400000);
      is($wait->($_), $waits{$_}, "'$_'") for sort keys %waits;
      is($wait->($_), undef, "'$_'") for '', '-5', '1e3', 'soon', map { "Fri, $_ GMT" } '00 Jan 2026 03:04:12',
        '32 Jan 2026 03:04:12', '02 Foo 2026 03:04:12', '02 Jan 2026 24:04:12', '02 Jan 2026 03:60:12',
        '02 Jan 2026 03:04:61';
    });

    $add->('a file asked for by another method than GET is not asked for again', sub {
      my ($point, $method) = ($read->{point}, $read->{point}{method});
      my ($calls, $fetch) = scripted(sub { reply(202, { 'retry-after' => '0' }) });
      $point->{method} = 'POST';
      my $err = eval { refused(sub { (handle(via($fetch), $read))[1]->bytes }) };
      my $unrefused = $@;
      $point->{method} = $method;
      die $unrefused unless defined $err;
      is_deeply([code_of($err), $err->{status}, map { $_->{def}{method} } @$calls], ['request_status', 202, 'POST'],
        'the answer is the error of the one request');
    });

    $add->('H22: a progress callback that dies never changes a read', sub {
      my ($calls, $fetch) = scripted(sub { reply(200, $typed->(), $FILE) });
      is((handle(via($fetch), $read))[1]->bytes(undef, { progress => sub { die "CALLER-CALLBACK\n" } }),
        $FILE, 'the file');
      is(scalar @$calls, 1, 'one request');
      if (has('stream')) {
        my (undef, $t) = scripted(sub { reply(200, $typed->(), $FILE) });
        my $reader = (handle(via($t), $read))[1]->stream(undef,
          { progress => sub { die "CALLER-CALLBACK\n" } });
        my $got = '';
        while (defined(my $c = $reader->read)) { $got .= $c }
        is($got, $FILE, 'streamed');
      }
    });

    $add->('H29: a coded answer is never digest-verified; identity listed twice is identity', sub {
      my $coded;
      IO::Compress::Gzip::gzip(\$FILE => \$coded);
      my %digests = ('content-digest' => sha('sha-256', $coded), 'repr-digest' => sha('sha-256', $coded));
      my (undef, $fetch) = scripted(sub { reply(200, $typed->('content-encoding' => 'gzip', %digests),
        $FILE) });
      my (undef, $h) = handle(via($fetch, { identity => $JFALSE }), $read);
      is($h->bytes, $FILE, 'the bytes');
      is_deeply({ %{ $h->info->{digest} }, verified => ($h->info->{digest}{verified} ? 1 : 0) },
        { algorithm => 'sha-256', verified => 0, reason => 'coded' }, 'not verified, coded');
      my (undef, $required) = scripted(sub { reply(200, $typed->('content-encoding' => 'gzip',
        %digests), $FILE) });
      is(code_of(refused(sub { (handle(via($required, { identity => $JFALSE,
        digest => { required => $JTRUE } }), $read))[1]->bytes })), 'binary_digest_required', 'required');
      for my $listed ('identity, identity', ' IDENTITY ,identity') {
        my (undef, $t) = scripted(sub { reply(200, $typed->('content-encoding' => $listed,
          'repr-digest' => sha('sha-256', $FILE)), $FILE) });
        my (undef, $one) = handle(via($t), $read);
        is($one->bytes, $FILE, $listed);
        is($one->info->{digest}{verified} ? 1 : 0, has('digest'), "$listed verified");
      }
    });

    $add->('A11: a slot name is never a key of a plain table, nor is a digest name', sub {
      my (undef, $fetch) = scripted(sub { reply(200, $typed->('repr-digest' => '__proto__=:AAAA:, '
        . 'constructor=x, ' . sha('sha-256', $FILE)), $FILE) });
      my ($ent, $h) = handle(via($fetch), $read);
      $h->bytes;
      is($h->info->{digest}{verified} ? 1 : 0, has('digest'), 'verified');
      for my $name ('toString', '__proto__', 'constructor', 'DESTROY') {
        is(code_of(refused(sub { $ent->binary($name)->info })), 'binary_slot_unknown', "$name info");
      }
    });

    $add->('A11: an unread body is released, whatever refused it', sub {
      for my $status (304, 200) {
        my ($seen, $body) = counted(10, 10);
        my (undef, $fetch) = scripted(sub { reply($status, { 'content-type' =>
          (304 == $status ? $media : 'text/html') }, $body, $seen) });
        refused(sub { (handle(via($fetch), $read))[1]->bytes });
        ok($seen->{cancelled}, "the body of a $status was released");
      }
    });

    if (has('stream') && has('digest')) {
      $add->("A6: a stream() that fails while it is read is the SDK's error, with its prefix", sub {
        my (undef, $fetch) = scripted(sub { reply(200, $typed->('repr-digest' => sha('sha-256', 'other')),
          $FILE) });
        my $reader = (handle(via($fetch), $read))[1]->stream;
        my $err = refused(sub { 1 while defined $reader->read });
        is(code_of($err), 'binary_digest_mismatch', 'mismatch');
        like("$err", qr/\A\w+SDK: \w+: The file does not match/, 'prefixed once');
      });
    }
  }

  if ($read && has('fs')) {
    $add->('H1: a 304 to a conditional save leaves the file and creates nothing', sub {
      my $dir = tmpdir();
      my $file = "$dir/keep.wav";
      spew($file, 'PRECIOUS-LOCAL-COPY');
      my (undef, $fetch) = scripted(sub { reply(304, $typed->(etag => '"v1"')) });
      my $err = refused(sub { (handle(via($fetch), $read))[1]->save($file,
        { overwrite => $JTRUE, ifNoneMatch => '"v1"' }) });
      is(code_of($err), 'request_status', 'status error');
      is($err->{status}, 304, '304');
      is(slurp($file), 'PRECIOUS-LOCAL-COPY', 'kept');
      is_deeply(partials($dir), [], 'no partial');
    });

    $add->('H8 H9: a missing directory and a long name are refused before any request, naming no path', sub {
      my $dir = tmpdir();
      for my $pair (["$dir/no-such-sub/x.wav", 'no-such-sub'], ["$dir/" . ('n' x 300) . '.wav',
        'nnnnnnnnnn']) {
        my ($file, $secret) = @$pair;
        my ($calls, $fetch) = scripted(sub { reply(200, $typed->(), $FILE) });
        my $explain = {};
        my $err = refused(sub { (handle(via($fetch), $read))[1]->save($file, undef,
          { explain => $explain }) });
        is(code_of($err), 'binary_path_refused', "$err");
        is(scalar @$calls, 0, 'no request');
        my $text = text_of($err, $explain);
        ok(-1 == index($text, $dir) && -1 == index($text, $secret), 'no path: ' . $text);
      }
    });

    $add->('H9: a special file is never a destination, nor a source', sub {
      my $dir = tmpdir();
      my $fifo = "$dir/pipe";
      if (POSIX::mkfifo($fifo, 0600)) {
        my ($calls, $fetch) = scripted(sub { reply(200, $typed->(), $FILE) });
        is(code_of(refused(sub { (handle(via($fetch), $read))[1]->save($fifo,
          { overwrite => $JTRUE }) })), 'binary_path_refused', 'a FIFO destination');
        is(scalar @$calls, 0, 'no request');
        is(code_of(refused(sub { via($fetch)->binary->path($fifo) })), 'binary_source_refused',
          'a FIFO source');
      }
      else {
        note('H9: this platform makes no FIFO');
      }
      if (-e '/dev/zero') {
        is(code_of(refused(sub { client('http://api.test')->binary->path('/dev/zero') })),
          'binary_source_refused', 'a device');
      }
    });

    $add->('H10: a server name of 250 bytes saves whole; of 300, cut at a character', sub {
      for my $name (('a' x 246) . '.wav', ("\x{e9}" x 150) . '.wav') {
        utf8::upgrade($name);
        my $dir = tmpdir();
        my (undef, $fetch) = scripted(sub { reply(200, $typed->('content-disposition' =>
          "attachment; filename*=UTF-8''" . uri_escape($name)), $FILE) });
        (handle(via($fetch), $read))[1]->saveInto($dir);
        my ($saved) = @{ listing($dir) };
        ok(length($saved) <= 255, 'fits: ' . length $saved);
        my $text = $saved;
        ok(utf8::decode($text), 'whole characters');
        my $want = $name;
        utf8::encode($want);
        ok(0 == index($want, $saved =~ s/\.wav\z//r) || $saved eq $want, 'its own name');
        is_deeply(partials($dir), [], 'no partial');
      }
    });

    $add->('H11 A11: controls, format characters and dotfiles never reach a saved name', sub {
      my $ext = sub { my $s = $_[0]; utf8::upgrade($s); "attachment; filename*=UTF-8''" . uri_escape($s) };
      for my $row (['attachment; filename=".bashrc"', 'bashrc'],
        [$ext->("invoice\x{202e}txt.exe"), 'invoicetxt.exe'],
        [$ext->("a\x{85}b\x{2028}c.wav"), 'abc.wav'],
        [q{attachment; filename="plain.wav"; filename*=UTF-8''bad%ZZ.wav}, 'plain.wav'],
        [q{attachment; filename*=UTF-8''%E3%80%80}, undef],
        [$ext->("invoice\x{61c}txt.exe"), 'invoicetxt.exe'],
        [$ext->("pay\x{200b}pal.exe"), 'paypal.exe'],
        [$ext->("\x{feff}report.pdf"), 'report.pdf'],
        [$ext->("\x{200b}"), undef],
        [q{attachment; filename="safe.txt; filename*=UTF-8''evil.exe"},
          q{safe.txt; filename=UTF-8''evil.exe}],
        ['attachment; xfilename="chosen.exe"', undef],
        [q{attachment; filename="a.wav"; xfilename*=UTF-8''b.wav}, 'a.wav']) {
        my ($header, $want) = @$row;
        my $dir = tmpdir();
        my (undef, $fetch) = scripted(sub { reply(200, $typed->('content-disposition' => $header),
          $FILE) });
        my $h = (handle(via($fetch), $read))[1];
        if (!defined $want) {
          is(code_of(refused(sub { $h->saveInto($dir) })), 'binary_path_refused', $header);
        }
        else {
          $h->saveInto($dir);
          is_deeply(listing($dir), [$want], $header);
        }
      }
    });

    $add->('H12: a progress callback that dies is ignored; a body that breaks, or a callback that '
      . 'leaves by a loop exit, leaves no partial', sub {
      my $dir = tmpdir();
      my (undef, $fetch) = scripted(sub { reply(200, $typed->(), $FILE) });
      (handle(via($fetch), $read))[1]->save("$dir/p.wav", undef, { progress => sub { die "caller\n" } });
      is_deeply(listing($dir), ['p.wav'], 'saved');
      my $broken = tmpdir();
      my $n = 0;
      my (undef, $t) = scripted(sub { reply(200, $typed->('content-length' => length $FILE), sub {
        die "cut\n" if $n++;
        return substr($FILE, 0, 100);
      }) });
      refused(sub { (handle(via($t), $read))[1]->save("$broken/p.wav") });
      is_deeply(listing($broken), [], 'nothing left by a broken body');
      my $left = tmpdir();
      my (undef, $u) = scripted(sub { reply(200, $typed->(), $FILE) });
      my $h = (handle(via($u), $read))[1];
      no warnings 'exiting';
      LEAVE: for my $once (1) {
        $h->save("$left/p.wav", undef, { progress => sub { last LEAVE } });
      }
      is_deeply(listing($left), [], 'nothing left by a callback that left');
    });

    $add->('H22: a progress callback that dies never changes a save, nor makes it ask again', sub {
      my $dir = tmpdir();
      my ($calls, $fetch) = scripted(sub { reply(200, $typed->(etag => '"k1"'), $FILE) });
      my (undef, $h) = handle(via($fetch), $read);
      my @seen;
      $h->save("$dir/g.bin", undef, { progress => sub {
        push @seen, ($h->info // {})->{status};
        die "CALLER-CALLBACK\n";
      } });
      is(slurp("$dir/g.bin"), $FILE, 'saved');
      is(scalar @$calls, 1, 'one request');
      is($seen[-1], 200, 'the final report came after the record');
      is_deeply(listing($dir), ['g.bin'], 'nothing else');
    });

    $add->('H27: a name the server gives never replaces a file, whatever overwrite says', sub {
      my $dir = tmpdir();
      spew("$dir/keep-me.cfg", 'LOCAL');
      my (undef, $fetch) = scripted(sub { reply(200, $typed->('content-disposition' =>
        'attachment; filename="keep-me.cfg"'), $FILE) });
      my $err = refused(sub { (handle(via($fetch), $read))[1]->saveInto($dir,
        { overwrite => $JTRUE, name => 'mine.bin' }) });
      is(code_of($err), 'binary_exists', 'refused');
      like("$err", qr/keep-me\.cfg.*server|server.*keep-me\.cfg/, 'names the name and the server');
      ok(-1 == index("$err", $dir), 'no directory');
      is(slurp("$dir/keep-me.cfg"), 'LOCAL', 'kept');
      is_deeply(listing($dir), ['keep-me.cfg'], 'nothing else');
      spew("$dir/mine.bin", 'OLD');
      my (undef, $t) = scripted(sub { reply(200, $typed->(), $FILE) });
      (handle(via($t), $read))[1]->saveInto($dir, { overwrite => $JTRUE, name => 'mine.bin' });
      is(slurp("$dir/mine.bin"), $FILE, "the caller's own name is replaced");
    });

    $add->('H14: a cancel set while a read is stalled interrupts the save, and leaves nothing', sub {
      my $dir = tmpdir();
      set_fault('stall');
      my $began = Time::HiRes::time();
      my (undef, $h) = handle(client($BASE), $read);
      my $err = refused(sub { $h->save("$dir/s.wav", undef,
        { signal => sub { $began + 0.5 < Time::HiRes::time() } }) });
      is(code_of($err), 'request_aborted', 'aborted');
      ok(Time::HiRes::time() - $began < 5, 'the stalled read was interrupted');
      is_deeply(listing($dir), [], 'nothing left');
      set_fault();
    });
  }

  if ($read && has('fs') && has('resume')) {
    my $RSIZE = 20000;
    my $FULL = pack('C*', map { ($_ * 11 + 17) & 255 } 0 .. $RSIZE - 1);
    # A 200 of the whole file whose body breaks after `$at` bytes.
    my $cut = sub {
      my ($at, %over) = @_;
      my $sent = 0;
      return reply(200, $typed->(etag => '"k1"', 'content-length' => $RSIZE, %over), sub {
        die "cut\n" if $sent;
        $sent = 1;
        return substr($FULL, 0, $at);
      });
    };
    # A 206 for the rest of the file from `$first`, each header overridable,
    # or left out when given as undef.
    my $rest = sub {
      my ($first, $over, $body) = @_;
      my $headers = $typed->(etag => '"k1"', 'content-range' => "bytes $first-" . ($RSIZE - 1)
        . "/$RSIZE", 'content-length' => $RSIZE - $first);
      for my $name (keys %{ $over || {} }) {
        if (defined $over->{$name}) { $headers->{$name} = $over->{$name} }
        else { delete $headers->{$name} }
      }
      return reply(206, $headers, $body // substr($FULL, $first));
    };
    # A save broken at `$at` bytes that kept its partial.
    my $kept = sub {
      my ($at) = @_;
      my $dir = tmpdir();
      my $file = "$dir/k.bin";
      my (undef, $fetch) = scripted(sub { $cut->($at // 5000) });
      my (undef, $h) = handle(via($fetch, { attempts => 1 }), $read);
      my $err = refused(sub { $h->save($file, { keepPartial => $JTRUE }) });
      my $token = $h->token;
      my $part = "$dir/" . ($token ? $token->{part} : '');
      return { dir => $dir, file => $file, err => $err, token => $token, part => $part, h => $h,
        bytes => sub { slurp($part) } };
    };

    $add->('H24: a token resume takes a 206 only as its continuation; the partial is left as it was', sub {
      my $k = $kept->();
      is(code_of($k->{err}), 'binary_truncated', 'the first save broke');
      my $before = $k->{bytes}->();
      my @others = (
        ['no etag', sub { $rest->(5000, { etag => undef }) }],
        ['a weak etag', sub { $rest->(5000, { etag => 'W/"k1"' }) }],
        ['another etag', sub { $rest->(5000, { etag => '"k2"' }) }],
        ['another first byte', sub { $rest->(4000) }],
        ['another total', sub { $rest->(5000, { 'content-range' => 'bytes 5000-19999/30000' }) }],
        ['no total', sub { $rest->(5000, { 'content-range' => 'bytes 5000-19999/*' }) }],
      );
      for my $other (@others) {
        my ($name, $reply) = @$other;
        my (undef, $fetch) = scripted($reply);
        my $err = refused(sub { (handle(via($fetch), $read))[1]->save($k->{file},
          { resume => $k->{token} }) });
        is(code_of($err), 'binary_resume_invalid', $name);
        ok($k->{bytes}->() eq $before, "$name: the partial as it was");
        ok(!-e $k->{file}, "$name: no destination");
      }
      my (undef, $whole) = scripted(sub { reply(200, $typed->(etag => '"k2"',
        'content-length' => $RSIZE), $FULL) });
      is(code_of(refused(sub { (handle(via($whole, { restart => $JFALSE }), $read))[1]->save(
        $k->{file}, { resume => $k->{token} }) })), 'binary_changed', 'a changed whole file');
      ok($k->{bytes}->() eq $before, 'the partial as it was');
      my $elsewhere = { %{ $k->{token} }, match => { %{ $k->{token}{match} }, other => 'p2' } };
      my ($none, $nfetch) = scripted(sub { $rest->(5000) });
      is(code_of(refused(sub { (handle(via($nfetch), $read))[1]->save($k->{file},
        { resume => $elsewhere }) })), 'binary_resume_invalid', 'another record');
      is(scalar @$none, 0, 'no request');
      my (undef, $t) = scripted(sub { $rest->(5000,
        { 'content-digest' => sha('sha-256', substr($FULL, 5000)) }) });
      my (undef, $h) = handle(via($t), $read);
      $h->save($k->{file}, { resume => $k->{token} });
      ok(slurp($k->{file}) eq $FULL, 'saved whole');
      ok(!(($h->info // {})->{digest} // {})->{verified}, 'a digest of the part verified nothing');
      is_deeply(partials($k->{dir}), [], 'no partial');
    });

    $add->('H24: a continuation that sends more than it declared, or starts elsewhere, is final', sub {
      my $k = $kept->();
      my ($more, $mfetch) = scripted(sub { $rest->(5000, {}, substr($FULL, 5000) . ("\0" x 100)) });
      is(code_of(refused(sub { (handle(via($mfetch), $read))[1]->save($k->{file},
        { resume => $k->{token} }) })), 'binary_truncated', 'more than declared');
      is(scalar @$more, 1, 'one request');
      ok(!-e $k->{file}, 'no destination');
      my $dir = tmpdir();
      my ($calls, $fetch) = scripted(sub { 1 == $_[2] ? $cut->(5000) : $rest->(6000) });
      is(code_of(refused(sub { (handle(via($fetch), $read))[1]->save("$dir/g.bin") })),
        'binary_truncated', 'another first byte');
      is(scalar @$calls, 2, 'two requests');
      is_deeply(listing($dir), [], 'nothing left');
    });

    $add->('H40: a continuation is checked as the first answer is: its media type and its coding', sub {
      for my $wrong (['another media type', { 'content-type' => 'text/html' }],
        ['a coded answer', { 'content-encoding' => 'gzip' }]) {
        my ($name, $over) = @$wrong;
        my $dir = tmpdir();
        my ($calls, $fetch) = scripted(sub { 1 == $_[2] ? $cut->(5000) : $rest->(5000, $over) });
        my $err = refused(sub { (handle(via($fetch), $read))[1]->save("$dir/g.bin",
          { keepPartial => $JTRUE }) });
        is(code_of($err), 'binary_type_unexpected', $name);
        is(scalar @$calls, 2, "$name: two requests");
        ok(!-e "$dir/g.bin", "$name: no destination");
        ok(ref $err->{resume} && slurp("$dir/" . $err->{resume}{part}) eq substr($FULL, 0, 5000),
          "$name: the continuation was not written");

        my $bare = tmpdir();
        my (undef, $t) = scripted(sub { 1 == $_[2] ? $cut->(5000) : $rest->(5000, $over) });
        is(code_of(refused(sub { (handle(via($t), $read))[1]->save("$bare/g.bin") })),
          'binary_type_unexpected', "$name: without keepPartial");
        is_deeply(listing($bare), [], "$name: nothing left");

        my $k = $kept->();
        my $before = $k->{bytes}->();
        my (undef, $u) = scripted(sub { $rest->(5000, $over) });
        is(code_of(refused(sub { (handle(via($u), $read))[1]->save($k->{file},
          { resume => $k->{token} }) })), 'binary_type_unexpected', "$name: from a token");
        ok($k->{bytes}->() eq $before, "$name: the partial as it was");
        ok(!-e $k->{file}, "$name: no destination");
      }
    });

    if (has('digest')) {
      $add->('H41: a digest on a resumed download is verified, or it does not count', sub {
        my $part = sub { sha($_[0], substr($FULL, 5000)) };
        my $wrong = sha('sha-256', 'another file');
        my $resumed = sub {
          my ($over, $opts) = @_;
          my $k = $kept->();
          my $before = $k->{bytes}->();
          my (undef, $fetch) = scripted(sub { $rest->(5000, $over) });
          my (undef, $h) = handle(via($fetch, $opts), $read);
          my $ok = eval { $h->save($k->{file}, { resume => $k->{token} }); 1 };
          return { k => $k, h => $h, err => ($ok ? undef : $@), before => $before };
        };

        my $r = $resumed->({ 'content-digest' => $wrong });
        is(code_of($r->{err}), 'binary_digest_mismatch', 'a wrong digest of the part');
        ok(!-e $r->{k}{file}, 'no destination');

        $r = $resumed->({ 'content-digest' => $part->('sha-256') }, { digest => { required => $JTRUE } });
        is(code_of($r->{err}), 'binary_digest_required', 'a digest of the part stood for the file');
        ok(!-e $r->{k}{file}, 'no destination');
        ok($r->{k}{bytes}->() eq $r->{before}, 'the partial as it was');

        $r = $resumed->({ 'content-digest' => $part->('sha-256') });
        ok(!defined $r->{err}, 'saved');
        ok(!(($r->{h}->info // {})->{digest} // {})->{verified}, 'a digest of the part verified the file');

        for my $alg ('sha-256', 'sha-512') {
          $r = $resumed->({ 'repr-digest' => sha($alg, $FULL) }, { digest => { required => $JTRUE } });
          ok(!defined $r->{err}, "$alg: saved");
          ok(slurp($r->{k}{file}) eq $FULL, "$alg: whole");
          is_deeply($r->{h}->info->{digest}, { algorithm => $alg, verified => $JTRUE }, "$alg: verified");
        }

        $r = $resumed->({ 'repr-digest' => $wrong });
        is(code_of($r->{err}), 'binary_digest_mismatch', 'a wrong digest of the file');
        ok(!-e $r->{k}{file}, 'no destination');

        my $dir = tmpdir();
        my (undef, $s) = scripted(sub { 1 == $_[2] ? $cut->(5000)
          : $rest->(5000, { 'content-digest' => $wrong }) });
        is(code_of(refused(sub { (handle(via($s), $read))[1]->save("$dir/g.bin") })),
          'binary_digest_mismatch', "a continuation's wrong digest");
        is_deeply(listing($dir), [], 'nothing left');
        my (undef, $t) = scripted(sub { 1 == $_[2] ? $cut->(5000, 'repr-digest' => sha('sha-256', $FULL))
          : $rest->(5000, { 'content-digest' => $part->('sha-256') }) });
        my (undef, $h) = handle(via($t), $read);
        $h->save("$dir/g.bin");
        ok(slurp("$dir/g.bin") eq $FULL, 'whole');
        ok($h->info->{digest}{verified}, 'the whole file verified');
      });
    }

    $add->('H25: a kept partial that is a link, has another name, or other content is refused', sub {
      my $k = $kept->();
      ok(defined $k->{token}{sha256}, 'the token binds its content');
      my $before = $k->{bytes}->();
      my $victim = tmpdir() . '/victim.bin';
      my $resume = sub {
        my ($file, $token) = @_;
        my ($calls, $fetch) = scripted(sub { $rest->(5000) });
        my $err = refused(sub { (handle(via($fetch), $read))[1]->save($file // $k->{file},
          { resume => $token // $k->{token} }) });
        is(scalar @$calls, 0, 'no request');
        return code_of($err);
      };

      spew($victim, $before);
      rename($k->{part}, "$k->{part}.away") or die "rename: $!";
      if (symlink($victim, $k->{part})) {
        is($resume->(), 'binary_resume_invalid', 'a link');
        ok(slurp($victim) eq $before, 'the victim as it was');
        unlink($k->{part});
      }
      else {
        note('H25: this platform makes no symbolic link');
      }
      rename("$k->{part}.away", $k->{part}) or die "rename: $!";

      if (link($k->{part}, "$victim.hard")) {
        is($resume->(), 'binary_resume_invalid', 'a second link');
        unlink("$victim.hard");
      }
      else {
        note('H25: this platform makes no hard link');
      }

      my $other = $before;
      substr($other, 100, 1) = chr(ord(substr($other, 100, 1)) ^ 0xff);
      spew($k->{part}, $other);
      is($resume->(), 'binary_resume_invalid', 'other content');
      ok($k->{bytes}->() eq $other, 'the partial as it was');
      spew($k->{part}, $before);

      is($resume->("$k->{dir}/z.bin"), 'binary_resume_invalid', 'another destination');
      is($resume->("$k->{dir}/k"), 'binary_resume_invalid', 'a destination it prefixes');
      is($resume->(undef, { %{ $k->{token} }, sha256 => undef }), 'binary_resume_invalid', 'no hash');
      ok($k->{bytes}->() eq $before, 'the partial as it was');
      ok(!-e $k->{file}, 'no destination');
    });

    $add->('H25: a partial swapped for a link while it is written is never moved into place', sub {
      my $k = $kept->();
      my $victim = tmpdir() . '/victim.bin';
      spew($victim, 'VICTIM');
      unless (symlink($victim, "$k->{dir}/probe")) {
        note('H25: this platform makes no symbolic link');
        return;
      }
      unlink("$k->{dir}/probe");
      my $swapped = 0;
      my (undef, $fetch) = scripted(sub { $rest->(5000) });
      my $err = refused(sub { (handle(via($fetch), $read))[1]->save($k->{file},
        { resume => $k->{token} }, { progress => sub {
          return if $swapped;
          $swapped = 1;
          rename($k->{part}, "$k->{part}.away");
          symlink($victim, $k->{part});
        } }) });
      ok($swapped, 'progress was reported');
      is(code_of($err), 'binary_resume_invalid', 'refused');
      is(slurp($victim), 'VICTIM', 'the victim as it was');
      ok(!-e $k->{file}, 'no destination');
    });

    $add->("H26: a failed save's token is on its error, and a later save of the slot keeps it", sub {
      my $dir = tmpdir();
      my (undef, $fetch) = scripted(sub { my (undef, $def, $n) = @_;
        1 == $n ? $cut->(7000) : defined $def->{headers}{range} ? $rest->(7000)
          : reply(200, $typed->(etag => '"k1"'), $FULL) });
      my (undef, $h) = handle(via($fetch, { attempts => 1 }), $read);
      my $err = refused(sub { $h->save("$dir/a.bin", { keepPartial => $JTRUE }) });
      is(ref $err->{resume} ? $err->{resume}{offset} : undef, 7000, 'the token on the error');
      ok(-1 == index(text_of($err), $dir), 'the error names no path');
      # The error masks a credential that the token's match holds.
      my $token = $h->token;
      is_deeply({ %{ $err->{resume} }, match => $token->{match} }, $token, 'the same token');
      $h->save("$dir/b.bin");
      is_deeply($h->token, $token, 'kept by another save');
      $h->save("$dir/a.bin", { resume => $err->{resume} });
      ok(slurp("$dir/a.bin") eq $FULL, 'resumed whole');
      ok(!defined $h->token, 'the token is gone');
      is_deeply(listing($dir), ['a.bin', 'b.bin'], 'nothing else');
    });

    my $faulted = sub {
      my ($hooks, $run) = @_;
      local @FAULT{ keys %$hooks } = values %$hooks;
      return $run->();
    };
    # A disk that fills: the first write passes, the second writes half of
    # what it is asked to, and every one after fails.
    my $filling = sub {
      my $calls = 0;
      return sub {
        my ($fh, $data, $len, $at) = @_;
        $calls++;
        if (2 < $calls) {
          $! = POSIX::ENOSPC();
          return undef;
        }
        return CORE::syswrite($fh, $data, 2 == $calls ? int($len / 2) : $len, $at);
      };
    };
    # A truncation that fails, counting each one tried.
    my $stuck = sub {
      my ($tried) = @_;
      return sub {
        $$tried++;
        $! = POSIX::EIO();
        return undef;
      };
    };
    # The whole file, with a strong validator, a quarter at a time.
    my $quarters = sub {
      my ($etag, $seen) = @_;
      my @pieces = map { substr($FULL, $_ * $RSIZE / 4, $RSIZE / 4) } 0 .. 3;
      return reply(200, $typed->(etag => $etag // '"k1"', 'content-length' => $RSIZE),
        sub { shift @pieces }, $seen);
    };

    $add->('H44: a write that fails partway through a chunk keeps the partial its token resumes', sub {
      my $dir = tmpdir();
      my $file = "$dir/w.bin";
      my (undef, $fetch) = scripted(sub { $quarters->() });
      my (undef, $h) = handle(via($fetch), $read);
      my $err = $faulted->({ syswrite => $filling->() },
        sub { refused(sub { $h->save($file, { keepPartial => $JTRUE }) }) });
      is(code_of($err), 'binary_path_refused', 'refused');
      my $token = $err->{resume};
      ok(ref $token && 0 < $token->{offset}, 'the error carries a token') or return;
      my $part = "$dir/$token->{part}";
      ok(-e $part, "the token's partial is there") or return;
      my $held = -s $part;
      is($held, $token->{offset}, "the partial holds $held bytes, its token $token->{offset}");
      my (undef, $resumed) = scripted(sub { $rest->($token->{offset}) });
      (handle(via($resumed), $read))[1]->save($file, { resume => $token });
      ok(slurp($file) eq $FULL, 'resumed whole');
      is_deeply(partials($dir), [], 'no partial left');
    });

    $add->('H44: a partial that cannot be rolled back is not kept', sub {
      my $dir = tmpdir();
      my $file = "$dir/w.bin";
      my (undef, $fetch) = scripted(sub { $quarters->() });
      my (undef, $h) = handle(via($fetch), $read);
      my $tried = 0;
      my $err = $faulted->({ syswrite => $filling->(), truncate => $stuck->(\$tried) },
        sub { refused(sub { $h->save($file, { keepPartial => $JTRUE }) }) });
      is(code_of($err), 'binary_path_refused', 'refused');
      is(ref $err->{resume} ? $err->{resume}{offset} : undef, undef, 'the error carries no token');
      ok(!defined $h->token, 'the client holds no token for the slot');
      is_deeply(partials($dir), [], 'no partial is left beside the destination');
      ok(!-e $file, 'no destination');
      ok(0 < $tried, 'the partial was cut back');
    });

    $add->('H44: a restart whose truncation fails lets its answer go', sub {
      my $dir = tmpdir();
      my $seen = { cancelled => 0 };
      my ($calls, $fetch) = scripted(sub { 1 == $_[2] ? $cut->(5000) : $quarters->('"k2"', $seen) });
      my (undef, $h) = handle(via($fetch), $read);
      my $tried = 0;
      my $err = $faulted->({ truncate => $stuck->(\$tried) },
        sub { refused(sub { $h->save("$dir/g.bin", { keepPartial => $JTRUE }) }) });
      is(code_of($err), 'binary_path_refused', 'refused');
      is(scalar @$calls, 2, 'two requests');
      is($seen->{cancelled}, 1, "the restart's answer was let go $seen->{cancelled} time(s)");
      is_deeply(partials($dir), [], 'no partial is left beside the destination');
      ok(!defined $h->token, 'the client holds no token for the slot');
    });

    if (has('digest')) {
      $add->('H44: a resume whose partial cannot be re-read lets its answer go', sub {
        my $k = $kept->();
        my $seen = { cancelled => 0 };
        my $armed = 0;
        my (undef, $fetch) = scripted(sub {
          $armed = 1;
          return { %{ $rest->(5000, { 'repr-digest' => sha('sha-256', $FULL) }) },
            cancel => sub { $seen->{cancelled}++ } };
        });
        my $unreadable = sub {
          return CORE::sysread($_[0], $_[1], $_[2], $_[3] // 0) unless $armed;
          $! = POSIX::EIO();
          return undef;
        };
        $faulted->({ sysread => $unreadable }, sub {
          refused(sub { (handle(via($fetch), $read))[1]->save($k->{file}, { resume => $k->{token} }) }) });
        is($seen->{cancelled}, 1, "the continuation was let go $seen->{cancelled} time(s)");
      });
    }

    $add->('H45: a save whose final sync or close fails places nothing', sub {
      my $sync = \&IO::Handle::sync;
      my $failing = sub {
        my ($call, $save) = @_;
        no warnings 'redefine';
        local *IO::Handle::sync = 'sync' eq $call ? sub { $! = POSIX::EIO(); return undef } : $sync;
        # A close that fails has still let its descriptor go.
        my $close = sub { CORE::close($_[0]); $! = POSIX::EIO(); return 0 };
        return $faulted->('close' eq $call ? { close => $close } : {}, sub { refused($save) });
      };
      for my $call ('sync', 'close') {
        my $dir = tmpdir();
        my $file = "$dir/c.bin";
        my (undef, $fetch) = scripted(sub { $quarters->() });
        my $err = $failing->($call, sub { (handle(via($fetch), $read))[1]->save($file) });
        is(code_of($err), 'binary_path_refused', "$call: refused");
        ok(!-e $file, "$call: no destination");
        is_deeply(partials($dir), [], "$call: no partial is left beside the destination");
      }
      my $k = $kept->();
      my (undef, $fetch) = scripted(sub { $rest->(5000) });
      my $err = $failing->('close',
        sub { (handle(via($fetch), $read))[1]->save($k->{file}, { resume => $k->{token} }) });
      is(code_of($err), 'binary_path_refused', 'resumed: refused');
      ok(!-e $k->{file}, 'resumed: no destination');
      is_deeply(partials($k->{dir}), [], 'resumed: no partial is left beside the destination');
    });

    # Every answer the loop leaves behind is let go once: a cut one before
    # the rest is asked for, a refused continuation as it fails, an aborted
    # one where the signal stopped it.
    $add->('every answer the loop leaves is let go once, a broken one before the rest is asked for', sub {
      my $head = 5000;
      my $dir = tmpdir();
      my @problems;
      my $expect = sub { push @problems, $_[1] unless $_[0] };
      # A body that gives its pieces in turn, a code ref called for its piece,
      # and its cancels counted.
      my $let = sub {
        my @pieces = @_;
        return ({ cancelled => 0 }, sub {
          return undef unless @pieces;
          my $piece = shift @pieces;
          return ref $piece eq 'CODE' ? $piece->() : $piece;
        });
      };
      my $whole = sub {
        my ($seen, $body) = @_;
        return reply(200, $typed->(etag => '"k1"', 'content-length' => $RSIZE), $body, $seen);
      };
      my $from = sub {
        my ($first, $seen, $body) = @_;
        return { %{ $rest->($first, {}, $body) }, cancel => sub { $seen->{cancelled}++ } };
      };
      my $reset = sub { die "connection reset\n" };
      my $asked = sub { '[' . join(', ', @_) . ']' };

      my ($one, $onebody) = $let->(substr($FULL, 0, $head), $reset);
      my ($two, $twobody) = $let->(substr($FULL, $head, $head), $reset);
      my ($three, $threebody) = $let->(substr($FULL, 2 * $head));
      my @seen;
      my (undef, $twice) = scripted(sub {
        my $n = $_[2];
        return $whole->($one, $onebody) if 1 == $n;
        push @seen, (2 == $n ? $one : $two)->{cancelled};
        return 2 == $n ? $from->($head, $two, $twobody) : $from->(2 * $head, $three, $threebody);
      });
      (handle(via($twice), $read))[1]->save("$dir/cut.bin");
      ok(slurp("$dir/cut.bin") eq $FULL, 'the cut file is whole');
      $expect->("@seen" eq '1 1', 'cut: released before each ask ' . $asked->(@seen));
      $expect->(1 == $one->{cancelled} && 1 == $two->{cancelled} && 1 == $three->{cancelled},
        "cut: released $one->{cancelled}, $two->{cancelled}, $three->{cancelled}");

      my ($four, $fourbody) = $let->(substr($FULL, 0, $head), $reset);
      my ($five, $fivebody) = $let->(substr($FULL, $head + 1));
      my (undef, $refusing) = scripted(sub {
        1 == $_[2] ? $whole->($four, $fourbody) : $from->($head + 1, $five, $fivebody) });
      is(code_of(refused(sub { (handle(via($refusing), $read))[1]->save("$dir/refused.bin") })),
        'binary_truncated', 'the rest refused');
      $expect->(1 == $four->{cancelled} && 1 == $five->{cancelled},
        "refused: released $four->{cancelled}, $five->{cancelled}");

      my ($six, $sixbody) = $let->(substr($FULL, 0, $head), substr($FULL, $head));
      my $stopped = 0;
      my (undef, $aborting) = scripted(sub { $whole->($six, $sixbody) });
      is(code_of(refused(sub { (handle(via($aborting), $read))[1]->save("$dir/aborted.bin", undef,
        { signal => sub { $stopped }, progress => sub { $stopped = 1 } }) })), 'request_aborted', 'aborted');
      $expect->(1 == $six->{cancelled}, "aborted: released $six->{cancelled}");

      my ($seven, $sevenbody) = $let->(substr($FULL, 0, $head),
        sub { Time::HiRes::sleep(0.8); substr($FULL, $head) });
      my ($eight, $eightbody) = $let->(substr($FULL, $head));
      my @stall_seen;
      my (undef, $stalling) = scripted(sub {
        return $whole->($seven, $sevenbody) if 1 == $_[2];
        push @stall_seen, $seven->{cancelled};
        return $from->($head, $eight, $eightbody);
      });
      (handle(via($stalling, { idle => 200 }), $read))[1]->save("$dir/stall.bin");
      ok(slurp("$dir/stall.bin") eq $FULL, 'the stalled file is whole');
      $expect->("@stall_seen" eq '1' && 1 == $seven->{cancelled} && 1 == $eight->{cancelled},
        'stall: at ask ' . $asked->(@stall_seen) . ", released $seven->{cancelled}, $eight->{cancelled}");

      my ($nine, $ninebody) = $let->(substr($FULL, 0, $head));
      my ($ten, $tenbody) = $let->(substr($FULL, $head));
      my @short_seen;
      my (undef, $ending) = scripted(sub {
        return $whole->($nine, $ninebody) if 1 == $_[2];
        push @short_seen, $nine->{cancelled};
        return $from->($head, $ten, $tenbody);
      });
      (handle(via($ending), $read))[1]->save("$dir/short.bin");
      ok(slurp("$dir/short.bin") eq $FULL, 'the short file is whole');
      $expect->("@short_seen" eq '1' && 1 == $nine->{cancelled} && 1 == $ten->{cancelled},
        'short: at ask ' . $asked->(@short_seen) . ", released $nine->{cancelled}, $ten->{cancelled}");
      is_deeply(\@problems, [], join('; ', @problems) || 'each answer let go once');
    });

    # A transport of the caller's may return an answer and an error at once.
    for my $first (0, 1) {
      $add->($first ? "H46: an answer returned beside an error to a save's first request is let go"
        : 'H46: an answer returned beside an error is let go', sub {
        my $beside_error = sub {
          my ($body, $seen) = @_;
          my $asked = 0;
          my $fetch = sub {
            $asked++;
            return ($cut->(5000), undef) if !$first && 1 == $asked;
            my $answer = !defined $body ? undef
              : $first ? reply(200, $typed->(etag => '"k1"', 'content-length' => $RSIZE), $body, $seen)
              : { %{ $rest->(5000, {}, $body) }, cancel => sub { $seen->{cancelled}++ } };
            return ($answer, 'read: connection reset by peer');
          };
          my $err = refused(sub {
            (handle(via($fetch, { attempts => 2 }, {}, $ONCE), $read))[1]->save(tmpdir() . '/e.bin') });
          return ($asked, $err);
        };
        my $failure = sub { join(': ', ref($_[0]) || 'text', code_of($_[0]), "$_[0]") };
        my (undef, $alone) = $beside_error->(undef);
        my $seen = { cancelled => 0 };
        my ($asked, $err) = $beside_error->($first ? $FULL : substr($FULL, 5000), $seen);
        is($asked, $first ? 1 : 2, "$asked request(s)");
        is($failure->($err), $failure->($alone), 'the save failed as it fails with the error alone');
        is($seen->{cancelled}, 1,
          "the answer returned beside the error was let go $seen->{cancelled} time(s)");
      });
    }
  }

  if ($read && has('stream')) {
    # A filehandle is committed by its flush: a plain one by IO::Handle's, a
    # handle object by its own.
    $add->('H45: a stream sink whose final flush fails fails the transfer', sub {
      my $piped = sub {
        my ($sink) = @_;
        my (undef, $fetch) = scripted(sub { reply(200, $typed->(), $FILE) });
        return refused(sub { (handle(via($fetch), $read))[1]->pipe($sink) });
      };
      my $tied = sub { my $fh = Symbol::gensym(); tie *$fh, 'Tie::StdHandle', @_ or die "tie: $!"; $fh };
      # The sink's own write error, from a tied handle whose write fails.
      my $wrote = do {
        no warnings 'redefine';
        local *Tie::StdHandle::WRITE = sub { $! = POSIX::ENOSPC(); return 0 };
        $piped->($tied->('>', \my $none));
      };
      my $nospace = do { local $! = POSIX::ENOSPC(); "$!" };
      like("$wrote", qr/write failed: \Q$nospace\E\z/, 'the write fails for want of space');
      my $same = sub {
        is_deeply([code_of($_[0]), "$_[0]"], [code_of($wrote), "$wrote"], $_[1]);
      };
      {
        no warnings 'redefine';
        local *IO::Handle::flush = sub { $! = POSIX::ENOSPC(); return undef };
        open(my $plain, '+>', undef) or die "open: $!";
        $same->($piped->($plain), 'a plain handle whose flush fails');
        my $object = IO::File->new_tmpfile or die "new_tmpfile: $!";
        $same->($piped->($object), 'a handle object whose flush fails');
      }
      # Where the platform has a full device, its own flush fails as its own
      # write does.
      if (-c '/dev/full') {
        open(my $buffered, '>', '/dev/full') or die "open /dev/full: $!";
        open(my $direct, '>', '/dev/full') or die "open /dev/full: $!";
        $direct->autoflush(1);
        $same->($piped->($buffered), 'a full device whose flush fails');
        $same->($piped->($direct), 'a full device whose write fails');
        close $buffered;
        close $direct;
      }
      # A tied handle has no buffer of its own to flush.
      my $sunk = '';
      my $into = $tied->('>', \$sunk);
      my (undef, $fetch) = scripted(sub { reply(200, $typed->(), $FILE) });
      (handle(via($fetch), $read))[1]->pipe($into);
      untie *$into;
      ok($sunk eq $FILE, 'a tied handle takes the file');
    });
  }

  if ($write) {
    my $drained = sub { scripted(sub { json_reply() }, 1) };

    if (has('fs')) {
      $add->('H8: a path source removed after it was made fails naming no path', sub {
        my $dir = tmpdir();
        my $src = "$dir/secret-source-name.wav";
        spew($src, $FILE);
        my (undef, $fetch) = $drained->();
        my $sdk = via($fetch);
        my $source = $sdk->binary->path($src);
        unlink $src;
        my $err = refused(sub { (handle($sdk, $write))[1]->put($source) });
        is(code_of($err), 'binary_source_refused', "$err");
        my $text = text_of($err);
        ok(-1 == index($text, $dir) && -1 == index($text, 'secret-source-name'), $text);
      });

      $add->('H37: a path source replaced by a FIFO or another file is refused, without blocking', sub {
        my $dir = tmpdir();
        my $src = "$dir/src.bin";
        my (undef, $fetch) = $drained->();
        my $sdk = via($fetch);
        spew($src, $FILE);
        my $same = $sdk->binary->path($src);
        spew("$src.new", "\x01" x length $FILE);
        rename("$src.new", $src) or die "rename: $!";
        is(code_of(refused(sub { (handle($sdk, $write))[1]->put($same) })), 'binary_source_refused',
          'another file of the same size');
        my $fifo = $sdk->binary->path($src);
        unlink $src;
        if (POSIX::mkfifo($src, 0600)) {
          my $began = Time::HiRes::time();
          local $SIG{ALRM} = sub { die "BLOCKED\n" };
          alarm 5;
          my $err = refused(sub { (handle($sdk, $write))[1]->put($fifo) });
          alarm 0;
          is(code_of($err), 'binary_source_refused', 'a FIFO');
          ok(Time::HiRes::time() - $began < 5, 'the open did not block');
        }
        else {
          note('H37: this platform makes no FIFO');
        }
      });

      $add->('an empty file that has grown when it is sent again is refused', sub {
        my $src = tmpdir() . '/grown.bin';
        spew($src, '');
        my ($calls, $fetch) = scripted(sub {
          spew($src, 'late');
          return reply(307, { location => '/moved' });
        });
        my $sdk = via($fetch);
        my $source = $sdk->binary->path($src);
        is(code_of(refused(sub { (handle($sdk, $write))[1]->put($source) })), 'binary_source_refused', 'the code');
        is(scalar @$calls, 1, 'requests');
      });
    }

    if (has('stream')) {
      $add->('a stream source declaring more bytes than it yields, or fewer, is refused', sub {
        for my $size (10, 3) {
          my (undef, $fetch) = $drained->();
          my $sdk = via($fetch);
          my $once = "\x00" x 5;
          my $source = $sdk->binary->stream(sub { my $c = $once; $once = undef; $c }, { size => $size });
          is(code_of(refused(sub { (handle($sdk, $write))[1]->put($source) })), 'binary_source_refused',
            "size $size");
        }
      });

      $add->('a stream that declares no bytes and gives some sends nothing', sub {
        my $calls = 0;
        my $sdk = via(sub { $calls++; return (json_reply(), undef) });
        my @pieces = ('abc');
        my $source = $sdk->binary->stream(sub { shift @pieces }, { size => 0 });
        is(code_of(refused(sub { (handle($sdk, $write))[1]->put($source) })), 'binary_source_refused', 'the code');
        is($calls, 0, 'no request');
      });

      $add->('a stream longer than it declares gives no request the whole of that length', sub {
        my $got = 0;
        my $sdk = via(sub {
          my ($url, $def) = @_;
          while (defined(my $piece = $def->{body}->())) { $got += length $piece }
          return (json_reply(), undef);
        });
        my @pieces = ('abc', 'de');
        my $source = $sdk->binary->stream(sub { shift @pieces }, { size => 3 });
        is(code_of(refused(sub { (handle($sdk, $write))[1]->put($source) })), 'binary_source_refused', 'the code');
        ok($got < 3, "$got of the 3 bytes went");
      });

      $add->('H8: a stream source that fails while it is sent is refused, without its message', sub {
        my (undef, $fetch) = $drained->();
        my $sdk = via($fetch);
        my $n = 0;
        my $source = $sdk->binary->stream(sub { die "SOURCE-SECRET /local/y\n" if $n++; 'abc' });
        my $err = refused(sub { (handle($sdk, $write))[1]->put($source) });
        is(code_of($err), 'binary_source_refused', "$err");
        unlike(text_of($err), qr/SOURCE-SECRET/, 'its own message is not repeated');
      });

      $add->('H15: an upload answered early releases its stream source', sub {
        my (undef, $fetch) = scripted(sub { reply(413, { 'content-type' => 'application/json' }, '{}') });
        my $sdk = via($fetch);
        CORE::open(my $fh, '<', \("\x00" x 100000)) or die;
        my $source = $sdk->binary->stream($fh);
        is(refused(sub { (handle($sdk, $write))[1]->put($source) })->{status}, 413, '413');
        ok(!defined fileno($fh) && !Scalar::Util::openhandle($fh), "the caller's handle was closed");
      });

      $add->('H19: a slow transport holds the upload back', sub {
        my $produced = 0;
        my $seen = -1;
        my (undef, $fetch) = scripted(sub {
          my $body = $_[1]{body};
          $body->() for 1 .. 2;
          $seen = $produced;
          reply(413, { 'content-type' => 'application/json' }, '{}');
        });
        my $sdk = via($fetch);
        my $source = $sdk->binary->stream(sub { $produced++; "\x00" x 1024 });
        refused(sub { (handle($sdk, $write))[1]->put($source) });
        ok(0 <= $seen && $seen <= 2 + 3, "produced $seen chunks for 2 read");
      });
    }

    $add->('an upload that is answered 202 is done, whatever the answer says to ask', sub {
      my ($calls, $fetch) = scripted(sub {
        reply(202, { 'content-type' => 'application/json', 'retry-after' => '0' }, '{}') }, 1);
      my ($ent, $h) = handle(via($fetch), $write);
      is(Scalar::Util::refaddr($h->put($FILE)), Scalar::Util::refaddr($ent), 'its entity');
      is_deeply([scalar @$calls, $h->info->{status}], [1, 202], 'one request');
    });

    $add->('H22 B10: a progress callback that dies never changes a put; info() has the bytes sent', sub {
      my (undef, $fetch) = $drained->();
      my $sdk = via($fetch);
      my (undef, $h) = handle($sdk, $write);
      my $calls = 0;
      my $progress = sub { $calls++; die "CALLER-CALLBACK\n" };
      $h->put("\x00" x 300, undef, { progress => $progress });
      is($h->info->{size}, 300, 'from memory');
      ok(0 < $calls, 'progress called');
      if (has('stream')) {
        my $once = "\x00" x 400;
        $h->put($sdk->binary->stream(sub { my $c = $once; $once = undef; $c }, { size => 400 }), undef,
          { progress => $progress });
        is($h->info->{size}, 400, 'a stream');
      }
    });
  }

  if ($multi) {
    $add->('H21: a multipart create answered 302 is refused; a 303 is followed', sub {
      my ($field) = grep { $_->{binary} } @{ $multi->{point}{body}{fields} };
      my $action = action_of($multi->{point});
      my %select = defined $action ? ('$action' => $action) : ();
      my $accessor = $multi->{accessor};
      my $op = $multi->{op};
      for my $status (302, 301) {
        my (undef, $fetch) = scripted(sub { 'POST' eq $_[1]{method}
          ? reply($status, { location => '/elsewhere' }, '') : json_reply('{"id":"p1"}') }, 1);
        my $sdk = via($fetch);
        my $err = refused(sub { $sdk->$accessor()->$op({ %{ params($multi->{point}) }, %select,
          $field->{name} => $sdk->binary->bytes($FILE) }) });
        is(code_of($err), 'binary_redirect_refused', $status);
      }
      my ($calls, $fetch) = scripted(sub { 'POST' eq $_[1]{method}
        ? reply(303, { location => '/done' }, '') : json_reply('{"id":"p1"}') }, 1);
      my $sdk = via($fetch);
      $sdk->$accessor()->$op({ %{ params($multi->{point}) }, %select,
        $field->{name} => $sdk->binary->bytes($FILE) });
      is_deeply([ map { $_->{def}{method} } @$calls ], ['POST', 'GET'], 'a 303 is followed as a GET');
    });
  }

  if ($read && has('stream') && $featured->('metrics') && $featured->('audit')) {
    $add->('A6: a stream() is recorded as handed over, with no byte count', sub {
      my (undef, $fetch) = scripted(sub { reply(200, $typed->('content-length' => length $FILE), $FILE) });
      my $sdk = ProjectNameSDK->new(ProjectNameTestRunner::at_path({ base => 'http://api.test',
        auth => { active => 0 }, system => { fetch => $fetch },
        feature => { binary => { active => $JTRUE }, metrics => { active => $JTRUE },
          audit => { active => $JTRUE } } }));
      my (undef, $h) = handle($sdk, $read);
      my $reader = $h->stream;
      my $size = 0;
      while (defined(my $c = $reader->read)) { $size += length $c }
      is($size, length $FILE, 'read');
      my $records = $sdk->{_audit}{records};
      ok(!defined $sdk->{_metrics}{total}{bytes}, 'no byte count');
      ok($records->[-1]{streamed}, 'streamed');
      ok(!exists $records->[-1]{bytes}, 'no bytes in the entry');
      is($h->bytes, $FILE, 'then bytes()');
      is_deeply($sdk->{_metrics}{total}{bytes}, { read => length $FILE, written => 0 }, 'counted');
      ok(!exists $sdk->{_metrics}{total}{via}, 'as moved by no link');
      is($records->[-1]{bytes}, length $FILE, 'bytes in the entry');
      ok(!exists $records->[-1]{streamed}, 'not streamed');
    });
  }
  return @out;
}

sub transport_cases {
  my @out;
  my $add = sub { push @out, { name => $_[0], run => $_[1] } };
  my $read = $FOUND->{read}[0];
  my $write = $FOUND->{write}[0];
  my $multi = $FOUND->{multipart}[0];
  my $media = ($read ? $read->{point}{response}{media} : undef) // 'application/octet-stream';
  my $FILE = 'FILE-' . ('y' x 995);
  my $typed = sub { +{ 'content-type' => $media, @_ } };

  if ($read) {
    if (has('stream')) {
      $add->('H23: a body closed early under a slow reader fails the call, not the process', sub {
        set_fault('early');
        my $took = 0;
        my $err = refused(sub { (handle(client($BASE), $read))[1]->pipe(sub {
          $took += length $_[0];
          Time::HiRes::sleep(0.015);
        }) });
        is(code_of($err), 'binary_truncated', "$err");
        ok(0 < $took && $took < 200001, "took $took");
      });
    }

    if (has('fs')) {
      $add->('H23: a body closed early fails a save and leaves nothing behind', sub {
        set_fault('early');
        my $dir = tmpdir();
        is(code_of(refused(sub { (handle(client($BASE, { attempts => 1 }), $read))[1]
          ->save("$dir/early.bin") })), 'binary_truncated', 'truncated');
        is_deeply(listing($dir), [], 'nothing left');
      });
    }

    if (has('fs') && has('resume')) {
      $add->('H23: a body closed early is asked again from where it stopped, and completes', sub {
        set_fault('early');
        my $dir = tmpdir();
        (handle(client($BASE), $read))[1]->save("$dir/resumed.bin");
        my @asked = map { $_->{headers}{range} // '' } @{ arrivals() };
        is(scalar @asked, 2, 'two requests: ' . join(',', @asked));
        is($asked[0], '', 'the first asks the whole');
        my ($from) = ($asked[1] // '') =~ /\Abytes=(\d+)-/;
        ok(defined $from && 0 < $from && $from <= 200000, "from where it stopped: $asked[1]");
        my $whole = file_for(url_of($read->{point})) x 16;
        is(sha('sha-256', slurp("$dir/resumed.bin")), sha('sha-256', $whole), 'the whole file');
      });
    }

    $add->('a refusal keeps its status and a redirect is followed, whatever becomes of their text', sub {
      set_fault('odd', $media);
      my $reads = sub {
        my ($path, $limit) = @_;
        return (handle(client("$BASE$path", { connect => $limit, idle => $limit }), $read))[1]->bytes;
      };
      my $held = { why => 'held' };
      my $says = sub {
        my ($of, $run, $body) = @_;
        my $err = refused($run);
        is_deeply([code_of($err), $err->{status}, $err->{result}{body}], ['request_status', 403, $body], "$of: $err");
      };
      for my $is (['/open', $held], ['/cut', $held], ['/coded', $held], ['/false', undef]) {
        my ($path, $body) = @$is;
        $says->($path, sub { $reads->($path, 1000) }, $body);
      }
      my $pulls = 0;
      my $fetch = sub { return (reply(403, { 'content-type' => 'application/json' },
        sub { $pulls++ ? die("cut\n") : '{"why":"held"}' }), undef) };
      $says->('a supplied fetch', sub { (handle(via($fetch), $read))[1]->bytes }, $held);
      my $began = Time::HiRes::time();
      is($reads->('/moved', 20000), 'FILE', 'the redirect is followed');
      ok(Time::HiRes::time() - $began < 10, 'at once');
    });

    $add->('H28: a suffix range is answered whole, or refused', sub {
      my (undef, $short) = scripted(sub { reply(206, $typed->('content-range' => 'bytes 998-999/1000',
        'content-length' => 2), substr($FILE, 0, 2)) });
      is(code_of(refused(sub { (handle(via($short), $read))[1]->bytes({ range => { last => 100 } }) })),
        'binary_truncated', 'a part of the suffix');
      my (undef, $whole) = scripted(sub { reply(206, $typed->('content-range' => 'bytes 0-69/70',
        'content-length' => 70), substr($FILE, 0, 70)) });
      is((handle(via($whole), $read))[1]->bytes({ range => { last => 100 } }), substr($FILE, 0, 70),
        'the whole of a shorter file');
    });

    if (has('stream')) {
      $add->('H30: the idle limit times the network, not a reader that waits', sub {
        # Each reader waits once, half as long again as the limit: the reader
        # after its first chunk and the unread stream wait while the sink does.
        my $opts = { idle => 1000 };
        my $wait = 1.5;
        my $reader = (handle(client($BASE, $opts), $read))[1]->stream;
        my $unread = (handle(client($BASE, $opts), $read))[1]->stream;
        my $got = length($reader->read // '');
        my $piped = 0;
        (handle(client($BASE, $opts), $read))[1]->pipe(sub {
          Time::HiRes::sleep($wait) unless $piped;
          $piped += length $_[0];
        });
        while (defined(my $c = $reader->read)) { $got += length $c }
        my $late = 0;
        while (defined(my $c = $unread->read)) { $late += length $c }
        is($got, $SIZE, 'a reader that waits');
        is($piped, $SIZE, 'a sink that waits');
        is($late, $SIZE, 'a stream left unread');
      });
    }

    if (Voxgig::Struct::ismap($CONFIG->{feature}) && defined $CONFIG->{feature}{netsim}) {
      $add->('H38: a simulated body fault touches a transfer and nothing else', sub {
        my $json = '{"id":"p1","pad":"' . ('z' x 40) . '"}';
        my (undef, $fetch) = scripted(sub { $_[0] =~ m{/plain}
          ? +{ %{ json_reply($json) }, json => sub { JSON::PP->new->decode($json) } }
          : reply(200, $typed->(), $FILE) });
        my $sdk = ProjectNameSDK->new(ProjectNameTestRunner::at_path({ base => 'http://api.test',
          auth => { active => 0 }, system => { fetch => $fetch },
          feature => { binary => { active => $JTRUE }, netsim => { active => $JTRUE,
            body => { cut => { after => 10 }, corrupt => { at => 2 } } } } }));
        my $plain = $sdk->direct({ path => '/plain' });
        ok($plain->{ok}, 'the plain call resolved');
        is_deeply($plain->{data}, { id => 'p1', pad => 'z' x 40 }, 'its data whole');
        is(code_of(refused(sub { (handle($sdk, $read))[1]->bytes })), 'binary_truncated',
          'the transfer took the fault');
        is((handle($sdk, $read))[1]->bytes, $FILE, 'the next transfer whole');
      });
    }

    $add->("A11: a redirect's body is released, followed or refused", sub {
      my %released;
      my $hopping = sub { my ($name, $location) = @_;
        my $r = reply(302, { location => $location }, 'x');
        $r->{cancel} = sub { $released{$name}++ };
        return $r;
      };
      my (undef, $hop) = scripted(sub { $_[0] =~ m{/g\z} ? reply(200, $typed->(), $FILE)
        : $hopping->('hop', '/g') });
      is((handle(via($hop), $read))[1]->bytes, $FILE, 'followed');
      my (undef, $away) = scripted(sub { $hopping->('away', 'http://elsewhere.test/f') });
      is(code_of(refused(sub { (handle(via($away), $read))[1]->bytes })), 'binary_redirect_refused',
        'refused');
      is_deeply([ sort keys %released ], ['away', 'hop'], 'both released');
    });
  }

  # A request that carries a file follows a 307 or 308 by the upload rule, or
  # fails; the redirect is never its answer.
  my $redirected = sub {
    my ($send, $type) = @_;
    for my $status (307, 308) {
      my ($near, $fetch) = scripted(sub { $_[0] =~ m{/moved\z} ? json_reply('{"id":"p1"}')
        : reply($status, { location => '/moved' }, '') }, 1);
      my $sdk = via($fetch);
      my $source = sub {
        my ($s) = @_;
        return $s->binary->bytes($FILE, { type => $type }) unless has('fs');
        my $dir = tmpdir();
        spew("$dir/up.bin", $FILE);
        return $s->binary->path("$dir/up.bin", { type => $type });
      };
      $send->($sdk, $source);
      is(scalar @$near, 2, "$status: two requests");
      like($near->[1]{url}, qr{\Ahttp://api\.test/moved\z}, "$status: moved");
      is($near->[1]{size}, $near->[0]{size}, "$status: the whole body again");
      ok(length($FILE) <= $near->[1]{size}, "$status: the file in it");
      for my $location ('https://elsewhere.test/moved', undef) {
        my ($far, $ffetch) = scripted(sub { reply($status, defined $location ? { location => $location }
          : {}, '') }, 1);
        my $err = refused(sub { $send->(via($ffetch), sub { $_[0]->binary->bytes($FILE, { type => $type }) }) });
        is(code_of($err), 'binary_redirect_refused', $status . ' ' . ($location // 'no location'));
        is(scalar @$far, 1, 'one request');
      }
    }
  };

  if ($multi) {
    $add->('H34: a multipart create answered 307 or 308 follows by the upload rule, or fails', sub {
      my ($field) = grep { $_->{binary} } @{ $multi->{point}{body}{fields} };
      my $action = action_of($multi->{point});
      my %select = defined $action ? ('$action' => $action) : ();
      my ($accessor, $op) = ($multi->{accessor}, $multi->{op});
      $redirected->(sub { my ($sdk, $source) = @_;
        $sdk->$accessor()->$op({ %{ params($multi->{point}) }, %select, $field->{name} => $source->($sdk) });
      }, $field->{media} // 'application/octet-stream');
    });
  }

  if ($write && has('stream')) {
    # HTTP::Tiny sends an idempotent request again by itself, with what is left of its body.
    $add->('an upload whose server closes without an answer is not sent again', sub {
      set_fault('unanswered');
      my $sdk = client($BASE);
      my $gave = 0;
      my $source = $sdk->binary->stream(sub { $gave++ ? undef : 'FILE' });
      my $err = refused(sub { (handle($sdk, $write))[1]->put($source) });
      is_deeply([map { $_->{body} } @{ arrivals() }], ['FILE'], "$err");
    });
  }

  my $own = takes_any();
  if (%$own) {
    my $put = sub { my ($sdk, $source) = @_; return (handle($sdk, $own))[1]->put($source) };
    # Only an alarm ends a call that waits for no socket.
    my $timed = $ProjectNameUtilities::ALARM;

    $add->('an upload from memory runs on past the connect limit while it moves', sub {
      my $bytes = substr('0123456789abcde' x 14000, 0, 200000);
      set_fault('late');
      ok($put->(client($BASE, { connect => 1000, idle => 20000 }, {}, $ONCE), $bytes), 'put');
      my ($came) = @{ arrivals() };
      is($came->{headers}{'content-length'}, 200000, 'its length');
      ok($bytes eq $came->{body}, 'its bytes');
      my $err = refused(sub { $put->(client($BASE, { connect => 20000, idle => 300 }, {}, $ONCE), $bytes) });
      is_deeply([code_of($err), $err->{timeout}], ['timeout', { kind => 'idle', ms => 300 }], "$err");
    });

    $add->('an upload from memory ends with its caller\'s signal', sub {
      set_fault('slowly');
      my $large = 'x' x (1 << 24);
      my (undef, $h) = handle(client($BASE, {}, {}, $ONCE), $own);
      my $signal = sub { -s "$CTL/arrivals" ? 1 : 0 };
      my $err = refused(sub { $h->put($large, undef, { signal => $signal }) });
      is(code_of($err), 'request_aborted', "$err");
      my $came = arrivals();
      for (1 .. 400) {
        last if 1 < @$came;
        Time::HiRes::sleep(0.05);
        $came = arrivals();
      }
      ok(1 < @$came && $came->[1]{size} < length $large, "$came->[-1]{size} bytes arrived");
    });

    $add->('a connection that is never made ends at the connect limit', sub {
      (my $mute = $BASE) =~ s/\Ahttp:/https:/;
      for my $on ([], ['timeout'], ['retry', 'timeout']) {
        my %on = map { $_ => { active => $JTRUE } } grep { $featured->($_) } @$on;
        my $sdk = client($mute, { connect => 300, idle => 20000 }, {}, { %$ONCE, %on });
        my @once = ('FILE');
        for my $source ('FILE', has('stream') ? $sdk->binary->stream(sub { shift @once }, { size => 4 }) : ()) {
          my $err = refused(sub { $put->($sdk, $source) });
          is_deeply([code_of($err), $err->{timeout}], ['timeout', { kind => 'connect', ms => 300 }], "$err");
        }
      }
    }) if $timed && HTTP::Tiny->can_ssl;

    $add->('a supplied fetch has the time that an upload from memory may take', sub {
      my $late = sub { my ($s) = @_; (scripted(sub { Time::HiRes::sleep($s); json_reply() }))[1] };
      ok($put->(via($late->(0.4), { connect => 100, idle => 20000 }, {}, $ONCE), $FILE), 'put');
      my $err = refused(sub { $put->(via($late->(5), { connect => 100, idle => 200 }, {}, $ONCE), $FILE) });
      is_deeply([code_of($err), $err->{timeout}], ['timeout', { kind => 'idle', ms => 200 }], "$err");
    }) if $timed;
  }

  if ($write) {
    $add->('H34: a plain operation sending a file as $body follows a 307 or 308 by the upload rule, or fails', sub {
      my $action = action_of($write->{point});
      my %select = defined $action ? ('$action' => $action) : ();
      my ($accessor, $op) = ($write->{accessor}, $write->{op});
      $redirected->(sub { my ($sdk, $source) = @_;
        $sdk->$accessor()->$op({ %{ params($write->{point}) }, %select, '$body' => $source->($sdk) });
      }, $write->{point}{body}{media} // 'application/octet-stream');
    });
  }
  return @out;
}

for my $block (['hardening', \&hardening_cases], ['transport', \&transport_cases]) {
  my ($name, $make) = @$block;
  my @cases = $make->();
  my ($bran, $bfailed) = (0, 0);
  ok(0 < @cases, "this SDK has a slot for the $name block") unless $NOSLOT;
  note("binary: $name skipped, $ANY") if $ANY;
  for my $kase (@cases) {
    $bran++;
    set_fault();
    my $ok = subtest "$name: $kase->{name}" => sub {
      my $done = eval { $kase->{run}->(); 1 };
      fail($kase->{name} . ': ' . (ref $@ ? code_of($@) . ' ' . "$@" : $@)) unless $done;
    };
    $bfailed++ unless $ok;
  }
  note("binary: $name ran $bran case(s), $bfailed failed");
}


# A broken save() asked again from where it stopped: a listener of its own
# that cuts each answer where the case says, honours Range and If-Range, and
# changes or misstates the file on request. An answer of no declared length
# is chunked, and a cut one stops inside its chunk.
my $RCTL = File::Temp::tempdir(CLEANUP => 1);
my %RVERSION;

sub rversion {
  my ($v) = @_;
  return $RVERSION{$v} //= pack('C*', map { ($_ * 7 + $v * 31) & 255 } 0 .. $SIZE - 1);
}

sub rplan {
  my (%plan) = @_;
  spew("$RCTL/plan", JSON::PP->new->encode({ cuts => [], weak => 0, norange => 0, lie => 0,
    retagAfter => undef, unsized => 0, shortRange => 0, starShort => undef, nodigest => 0, %plan }));
  spew("$RCTL/gets", '');
  return;
}

sub rgets {
  my $text = slurp_shared("$RCTL/gets");
  return [ map { JSON::PP->new->decode($_) } grep { length } split /\n/, $text ];
}

sub ranswer {
  my ($conn, $media) = @_;
  my $head = '';
  while ($head !~ /\r\n\r\n/) {
    my $n = sysread($conn, my $buf, 1);
    return unless $n;
    $head .= $buf;
  }
  my (undef, @lines) = split /\r\n/, $head;
  my %headers = map { my ($k, $v) = split /:\s*/, $_, 2; (lc $k => $v) } grep { length } @lines;
  my $plan = JSON::PP->new->decode(slurp("$RCTL/plan"));
  open(my $log, '>>:raw', "$RCTL/gets") or die "gets: $!";
  flock($log, 2);
  # Counted without the shared read, which would wait on this process's own lock.
  my $count = 1 + scalar(grep { length } split /\n/, slurp("$RCTL/gets"));
  print {$log} JSON::PP->new->canonical->encode(\%headers) . "\n";
  close $log;

  my $version = defined $plan->{retagAfter} && $plan->{retagAfter} < $count ? 2 : 1;
  my $body = rversion($version);
  my $tag = ($plan->{weak} ? 'W/' : '') . "\"r$version\"";
  my %h = ('content-type' => $media, etag => $tag, 'accept-ranges' => 'bytes');
  $h{'repr-digest'} = sha('sha-256', $body) unless $plan->{nodigest};
  my $status = 200;
  my $part = $body;
  my $star = 0;
  my ($start, $end) = ($headers{range} // '') =~ /\Abytes=(\d+)-(\d*)\z/;
  my $if_range = $headers{'if-range'};
  my $honour = defined $start && !$plan->{norange} && (!defined $if_range || $if_range eq $tag);
  if ($honour || ($plan->{lie} && defined $start)) {
    $end = $SIZE - 1 if '' eq $end;
    $end -= $plan->{shortRange};
    $part = substr($body, $start, $end - $start + 1);
    $status = 206;
    $star = defined $plan->{starShort};
    $h{'content-range'} = "bytes $start-$end/" . ($star ? '*' : $SIZE);
    if ($star) {
      $part = substr($part, 0, length($part) - $plan->{starShort});
      spew("$RCTL/plan", JSON::PP->new->encode({ %$plan, starShort => undef }));
    }
  }
  my $chunked = $star || ($plan->{unsized} && 200 == $status);
  if ($chunked) {
    $h{'transfer-encoding'} = 'chunked';
  }
  else {
    $h{'content-length'} = length $part;
  }
  my $cut = $plan->{cuts}[ $count - 1 ];
  my $sent = defined $cut ? substr($part, 0, $cut) : $part;
  $sent = sprintf('%x', length $part) . "\r\n" . $sent . (defined $cut ? '' : "\r\n0\r\n\r\n")
    if $chunked;
  print {$conn} "HTTP/1.1 $status X\r\n" . join('', map { "$_: $h{$_}\r\n" } sort keys %h)
    . "Connection: close\r\n\r\n" . $sent;
  if (defined $cut) {
    $conn->flush;
    Time::HiRes::sleep(0.02);
  }
  return;
}

sub rlisten {
  my ($media) = @_;
  my $listen = IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => 0,
    Listen => 16, Proto => 'tcp', ReuseAddr => 1) or die "listen: $!";
  my $port = $listen->sockport;
  my $pid = fork();
  die "fork: $!" unless defined $pid;
  if (0 == $pid) {
    local $SIG{CHLD} = 'IGNORE';
    while (my $conn = $listen->accept) {
      my $child = fork();
      if (defined $child && 0 == $child) {
        local $SIG{PIPE} = 'IGNORE';
        alarm 20;
        eval { ranswer($conn, $media) };
        close $conn;
        POSIX::_exit(0);
      }
      close $conn;
    }
    POSIX::_exit(0);
  }
  close $listen;
  return ($pid, "http://127.0.0.1:$port");
}

sub resume_cases {
  my ($base) = @_;
  my @out;
  my $add = sub { push @out, { name => $_[0], run => $_[1] } };
  my $read = $FOUND->{read}[0];
  return () unless $read && has('fs');

  unless (has('resume')) {
    $add->('without the resume plugin a cut save fails once, and a token is refused', sub {
      rplan(cuts => [1000]);
      my $dir = tmpdir();
      my (undef, $h) = handle(client($base), $read);
      refused(sub { $h->save("$dir/r.bin", { keepPartial => $JTRUE }) });
      is(scalar @{ rgets() }, 1, 'one request');
      is_deeply(listing($dir), [], 'nothing left');
      my $err = refused(sub { $h->save("$dir/r.bin", { resume => { 'binary$' => 'resume' } }) });
      is(code_of($err), 'binary_feature_inactive', 'inactive');
      like("$err", qr/resume plugin/, 'names the plugin');
    });
    return @out;
  }

  $add->('a cut body is asked again from where it stopped, If-Range on its validator', sub {
    rplan(cuts => [1000]);
    my $dir = tmpdir();
    my (undef, $h) = handle(client($base), $read);
    my @seen;
    $h->save("$dir/r.bin", undef, { progress => sub { push @seen, $_[0] } });
    ok(slurp("$dir/r.bin") eq rversion(1), 'the file is version 1');
    my $gets = rgets();
    is(scalar @$gets, 2, 'two requests');
    is($gets->[1]{range}, 'bytes=1000-' . ($SIZE - 1), 'the rest asked');
    is($gets->[1]{'if-range'}, '"r1"', 'on its validator');
    is($seen[-1]{count}, $SIZE, 'count');
    is($seen[-1]{attempt}, 2, 'attempt');
    ok(!$seen[-1]{restarted}, 'not restarted');
    is_deeply(partials($dir), [], 'no partial');
  });

  $add->('a cut body of no declared length takes its length from the resume', sub {
    rplan(cuts => [1000], unsized => 1);
    my $dir = tmpdir();
    my (undef, $h) = handle(client($base), $read);
    my @seen;
    $h->save("$dir/r.bin", undef, { progress => sub { push @seen, $_[0] } });
    ok(slurp("$dir/r.bin") eq rversion(1), 'the file is version 1');
    is(rgets()->[1]{range}, 'bytes=1000-', 'the rest asked, to an end not known');
    is($seen[-1]{total}, $SIZE, 'the total from the resume');
  });

  $add->('a resume of no declared length that stops short of the file is refused', sub {
    rplan(cuts => [1000], unsized => 1, shortRange => 100, nodigest => 1);
    my $dir = tmpdir();
    my (undef, $h) = handle(client($base), $read);
    is(code_of(refused(sub { $h->save("$dir/r.bin") })), 'binary_truncated', 'refused');
    is_deeply(listing($dir), [], 'nothing left');
  });

  $add->('a resume of unknown total is held to its own range, and asked again', sub {
    rplan(cuts => [1000], unsized => 1, starShort => 2000, nodigest => 1);
    my $dir = tmpdir();
    (handle(client($base), $read))[1]->save("$dir/r.bin");
    ok(slurp("$dir/r.bin") eq rversion(1), 'the file is version 1');
    my $gets = rgets();
    is_deeply([ map { $_->{range} } @$gets[1 .. $#$gets] ],
      ['bytes=1000-', 'bytes=' . ($SIZE - 2000) . '-' . ($SIZE - 1)], 'its own range, then the rest');
  });

  $add->('three cuts at different offsets still make one whole file', sub {
    rplan(cuts => [500, 20000, 9000]);
    my $dir = tmpdir();
    (handle(client($base), $read))[1]->save("$dir/r.bin");
    ok(slurp("$dir/r.bin") eq rversion(1), 'the file is version 1');
    my $gets = rgets();
    is(scalar @$gets, 4, 'four requests');
    is_deeply([ map { $_->{range} } @$gets[1 .. 3] ],
      ['bytes=500-69999', 'bytes=20500-69999', 'bytes=29500-69999'], 'each from where it stopped');
  });

  $add->('a server that ignores the range restarts the file from zero, and says so', sub {
    rplan(cuts => [4000], norange => 1);
    my $dir = tmpdir();
    my @seen;
    (handle(client($base), $read))[1]->save("$dir/r.bin", undef,
      { progress => sub { push @seen, $_[0] } });
    ok(slurp("$dir/r.bin") eq rversion(1), 'the file is version 1, not doubled');
    ok($seen[-1]{restarted}, 'restarted');
  });

  $add->('a file that changes between attempts is never joined: it restarts whole', sub {
    rplan(cuts => [30000], retagAfter => 1);
    my $dir = tmpdir();
    (handle(client($base), $read))[1]->save("$dir/r.bin");
    ok(slurp("$dir/r.bin") eq rversion(2), 'the file is version 2');
    is(rgets()->[1]{'if-range'}, '"r1"', 'asked on the first validator');
  });

  $add->('with restart: false a changed file fails binary_changed, and leaves nothing', sub {
    rplan(cuts => [30000], retagAfter => 1);
    my $dir = tmpdir();
    my (undef, $h) = handle(client($base, { restart => $JFALSE }), $read);
    is(code_of(refused(sub { $h->save("$dir/r.bin") })), 'binary_changed', 'changed');
    is_deeply(listing($dir), [], 'nothing left');
  });

  $add->('a server that answers a resume with another version is refused', sub {
    rplan(cuts => [30000], retagAfter => 1, lie => 1);
    my $dir = tmpdir();
    is(code_of(refused(sub { (handle(client($base), $read))[1]->save("$dir/r.bin") })),
      'binary_truncated', 'refused');
    is_deeply(listing($dir), [], 'nothing left');
  });

  $add->('a weak validator means no resume: one request, and the failure is final', sub {
    rplan(cuts => [1000], weak => 1);
    my $dir = tmpdir();
    my (undef, $h) = handle(client($base), $read);
    refused(sub { $h->save("$dir/r.bin", { keepPartial => $JTRUE }) });
    is(scalar @{ rgets() }, 1, 'one request');
    is_deeply(listing($dir), [], 'nothing left');
    ok(!defined $h->token, 'no token');
  });

  $add->('the attempts option bounds the loop', sub {
    rplan(cuts => [100, 100, 100, 100]);
    my $dir = tmpdir();
    refused(sub { (handle(client($base, { attempts => 3 }), $read))[1]->save("$dir/r.bin") });
    is(scalar @{ rgets() }, 3, 'three requests');
    is_deeply(listing($dir), [], 'nothing left');
  });

  if (has('digest')) {
    $add->('the digest is verified over the whole resumed file', sub {
      rplan(cuts => [33333]);
      my $dir = tmpdir();
      my (undef, $h) = handle(client($base), $read);
      $h->save("$dir/r.bin");
      is_deeply($h->info->{digest}, { algorithm => 'sha-256', verified => $JTRUE }, 'verified');
    });
  }

  $add->('a kept partial resumes in another client from its token', sub {
    rplan(cuts => [5000]);
    my $dir = tmpdir();
    my $file = "$dir/r.bin";
    my (undef, $first) = handle(client($base, { attempts => 1 }), $read);
    refused(sub { $first->save($file, { keepPartial => $JTRUE }) });
    my $token = $first->token;
    is($token->{offset}, 5000, 'offset');
    is($token->{size}, $SIZE, 'size');
    is($token->{etag}, '"r1"', 'etag');
    ok(-1 == index($JSONX->encode($token), $dir), 'the token names no path');
    is(scalar @{ partials($dir) }, 1, 'one partial');

    my (undef, $other) = handle(client($base), $read);
    for my $bad ({ %$token, slot => 'other' }, { %$token, offset => 4000 },
      { %$token, etag => 'W/"r1"' }, { %$token, part => '../x.part' }) {
      is(code_of(refused(sub { $other->save($file, { resume => $bad }) })), 'binary_resume_invalid',
        'refused');
    }
    is(scalar @{ rgets() }, 1, 'no request for a token that does not fit');
    $other->save($file, { resume => $token });
    ok(slurp($file) eq rversion(1), 'the file is version 1');
    my $gets = rgets();
    is($gets->[1]{range}, 'bytes=5000-69999', 'the rest asked');
    is($gets->[1]{'if-range'}, '"r1"', 'on its validator');
    is_deeply(partials($dir), [], 'no partial');
  });

  if (has('stream')) {
    $add->('stream() is not resumed: a cut stream fails once', sub {
      rplan(cuts => [1000]);
      my $reader = (handle(client($base), $read))[1]->stream;
      refused(sub { 1 while defined $reader->read });
      is(scalar @{ rgets() }, 1, 'one request');
    });
  }

  # The same loop against the store and its simulated faults: no socket.
  my $seed = rversion(3);
  my $offline = sub {
    my ($net, $opts) = @_;
    my $sdk = ProjectNameSDK->test({
      entity => { $read->{entity} => { p1 => { id => 'p1', %{ params($read->{point}) } } } },
      binary => { $read->{entity} => { p1 => { ('' eq $read->{slot} ? '$body' : $read->{slot}) => {
        data => $seed, type => $read->{point}{response}{media} } } } },
      net => $net,
    }, ProjectNameTestRunner::at_path(
      { feature => { binary => { active => $JTRUE, %{ $opts || {} } } } }));
    return (handle($sdk, $read))[1];
  };

  $add->("offline: a cut in the store's answer is resumed to the whole file", sub {
    my $h = $offline->({ body => { cut => { after => 12345, times => 2 } } });
    my $dir = tmpdir();
    $h->save("$dir/r.bin");
    ok(slurp("$dir/r.bin") eq $seed, 'the seed');
    ok($h->info->{digest}{verified}, 'verified') if has('digest');
  });

  if (has('digest')) {
    $add->('offline: a corrupt byte fails the digest, and nothing is kept', sub {
      my $h = $offline->({ body => { corrupt => { at => 777 } } });
      my $dir = tmpdir();
      is(code_of(refused(sub { $h->save("$dir/r.bin", { keepPartial => $JTRUE }) })),
        'binary_digest_mismatch', 'mismatch');
      is_deeply(listing($dir), [], 'nothing left');
    });
  }

  $add->('offline: a stall shorter than the idle limit is waited through', sub {
    my @slept;
    my $h = $offline->({ sleep => sub { push @slept, $_[0] }, body => { stall => { after => 100, ms => 5 } } });
    my $dir = tmpdir();
    $h->save("$dir/r.bin");
    ok(slurp("$dir/r.bin") eq $seed, 'the seed');
    is_deeply(\@slept, [5], 'slept once');
  });

  return @out;
}

{
  my $read = $FOUND->{read}[0];
  my $media = ($read ? $read->{point}{response}{media} : undef) // 'application/octet-stream';
  my ($rpid, $rbase) = rlisten($media);
  my @cases = resume_cases($rbase);
  my ($rran, $rfailed) = (0, 0);
  ok(0 < @cases || !$read || !has('fs'), 'this SDK has a save() to resume, or says why not');
  for my $kase (@cases) {
    $rran++;
    rplan();
    my $ok = subtest "resume: $kase->{name}" => sub {
      my $done = eval { $kase->{run}->(); 1 };
      fail($kase->{name} . ': ' . (ref $@ ? code_of($@) . ' ' . "$@" : $@)) unless $done;
    };
    $rfailed++ unless $ok;
  }
  kill 'TERM', $rpid;
  waitpid($rpid, 0);
  note("binary: resume skipped, $READ") if $READ;
  note("binary: resume ran $rran case(s), $rfailed failed");
}


# Upload sessions: each session entity this SDK has, driven through send(),
# token() and resume() against a listener that serves both dialects by path,
# and against a scripted system.fetch for what a server may not do.
my $SESSION_SIZE = 5000;
my $SESSION_SIGNED = 'q8Zt4LmW2xYb';
my $SCTL = File::Temp::tempdir(CLEANUP => 1);
my $SJSON = JSON::PP->new->canonical;

sub session_content {
  my ($seed) = @_;
  return join('', map { chr(($_ * 13 + $seed) & 255) } 0 .. $SESSION_SIZE - 1);
}

sub sessions {
  my $acc = accessors($PROBE);
  my @out;
  for my $ename (sort keys %{ $CONFIG->{entity} }) {
    my $accessor = $acc->{$ename};
    next unless defined $accessor && $PROBE->$accessor()->can('resume');
    my $sessioned = client('http://127.0.0.1:1')->$accessor();
    my $dialect = eval { $sessioned->token->{dialect} } // '';
    my $create = ((($CONFIG->{entity}{$ename}{op} || {})->{create} || {})->{points} || [])->[0];
    # An upload in parts has a suite of its own.
    next if !$create || '' eq $dialect || 'parts' eq $dialect;
    push @out, { entity => $ename, accessor => $accessor, dialect => $dialect,
      path => '/' . join('/', @{ $create->{parts} || [] }) };
  }
  return @out;
}

# The listener's state is in files under one lock, as each connection is a
# process of its own.
sub slocked {
  my ($fn) = @_;
  open(my $lock, '>>', "$SCTL/lock") or die "lock: $!";
  flock($lock, 2);
  my @out = $fn->();
  close $lock;
  return @out;
}

sub sstate { -e "$SCTL/state" ? $SJSON->decode(slurp("$SCTL/state")) : { n => 0, kept => {} } }

sub sbytes {
  my ($id) = @_;
  return defined $id && -e "$SCTL/$id.bin" ? slurp("$SCTL/$id.bin") : undef;
}

sub slog {
  my ($name, $entry) = @_;
  open(my $log, '>>:raw', "$SCTL/$name") or die "$name: $!";
  print {$log} $SJSON->encode($entry) . "\n";
  close $log;
  return;
}

sub slogged {
  my ($name) = @_;
  my ($text) = slocked(sub { -e "$SCTL/$name" ? slurp("$SCTL/$name") : '' });
  return [ map { $SJSON->decode($_) } grep { length } split /\n/, $text ];
}

sub splan {
  my ($fault) = @_;
  slocked(sub {
    spew("$SCTL/plan", $SJSON->encode({ fault => $fault // '' }));
    spew("$SCTL/patches", '');
    spew("$SCTL/reads", '');
  });
  return;
}

# A request body, read until `$limit` bytes when one is given.
sub sbody {
  my ($conn, $headers, $limit) = @_;
  my $body = '';
  my $enough = sub { defined $limit && $limit <= length $body };
  if (defined $headers->{'content-length'}) {
    while (length $body < $headers->{'content-length'} && !$enough->()) {
      my $n = sysread($conn, my $buf, $headers->{'content-length'} - length $body);
      last unless $n;
      $body .= $buf;
    }
    return $body;
  }
  return $body unless ($headers->{'transfer-encoding'} // '') =~ /chunked/i;
  my $raw = '';
  my $more = sub { my $n = sysread($conn, my $buf, 65536); $raw .= $buf if $n; $n };
  while (!$enough->()) {
    until ($raw =~ /\A([0-9A-Fa-f]+)[^\r\n]*\r\n/) { return $body unless $more->() }
    my $len = hex $1;
    my $need = length($&) + $len + 2;
    while (length $raw < $need) { return $body unless $more->() }
    last unless $len;
    $raw =~ s/\A[0-9A-Fa-f]+[^\r\n]*\r\n//;
    $body .= substr($raw, 0, $len, '');
    $raw =~ s/\A\r\n//;
  }
  return $body;
}

sub sanswer {
  my ($conn, $paths, $other) = @_;
  my $head = '';
  while ($head !~ /\r\n\r\n/) {
    my $n = sysread($conn, my $buf, 1);
    return unless $n;
    $head .= $buf;
  }
  my ($line, @lines) = split /\r\n/, $head;
  my ($method, $target) = split / /, $line;
  my %headers = map { my ($k, $v) = split /:\s*/, $_, 2; (lc $k => $v) } grep { length } @lines;
  my ($url) = split /\?/, $target;
  my ($ref) = grep { 0 == index($url, $_->{path}) } @$paths;
  my $dialect = $ref ? $ref->{dialect} : '';

  # What the case planned for this request is taken as it arrives, in one
  # step under the lock, before a byte is answered; a one-shot fault is
  # spent by the request that takes it.
  my ($fault) = slocked(sub {
    my $plan = $SJSON->decode(slurp("$SCTL/plan"));
    my $f = $plan->{fault} // '';
    spew("$SCTL/plan", $SJSON->encode({ %$plan, fault => '' }))
      if 'PATCH' eq $method && ('drop' eq $f || 'advance' eq $f);
    return $f;
  });

  my $drop = 'drop' eq $fault && 'PATCH' eq $method;
  my $body = sbody($conn, \%headers, $drop ? 1000 : undef);
  my $own = 'tus' eq $dialect ? { 'tus-resumable' => '1.0.0' } : {};
  my $json = { 'content-type' => 'application/json' };

  my ($status, $hdrs, $out) = slocked(sub {
    my $state = sstate();
    if ('POST' eq $method) {
      my $spec = eval { $SJSON->decode('' eq $body ? '{}' : $body) } || {};
      my $id = 's' . $state->{n}++;
      my $location = 'elsewhere' eq $fault ? "$other$url/$id?signature=$SESSION_SIGNED" : "$url/$id";
      $state->{kept}{$id} = { size => 0 + ($spec->{size} // 0), dialect => $dialect,
        location => $location };
      spew("$SCTL/$id.bin", '');
      spew("$SCTL/state", $SJSON->encode($state));
      return (201, { %$json, location => $location, %$own },
        $SJSON->encode({ id => $id, size => $state->{kept}{$id}{size}, offset => 0 }));
    }
    my ($id) = $url =~ m{/([^/]+)\z};
    my $k = defined $id ? $state->{kept}{$id} : undef;
    if ($drop) {
      spew("$SCTL/$id.bin", sbytes($id) . substr($body, 0, 600)) if $k;
      return ();
    }
    return (404, $json, '{"error":"gone"}')
      if !$k || 'expire' eq $fault || ('lapse' eq $fault && 'PATCH' eq $method);
    my $bytes = sbytes($id);
    if ('GET' eq $method) {
      slog('reads', { id => $id });
      return (200, { %$json, %$own,
        ('ietf' eq $k->{dialect} ? ('upload-offset' => length $bytes) : ()),
        ('limit' eq $fault ? ('upload-limit' => 'max-append-size=1024') : ()) },
        $SJSON->encode({ id => $id, size => $k->{size}, offset => length $bytes }));
    }
    if ('DELETE' eq $method) {
      delete $state->{kept}{$id};
      spew("$SCTL/state", $SJSON->encode($state));
      return (204, $own, '');
    }
    slog('patches', { headers => \%headers, length => length $body });
    my $type = $headers{'content-type'} // '';
    my $offset = $headers{'upload-offset'} // '';
    return (412, $own, '') if 'tus' eq $k->{dialect}
      && ('1.0.0' ne ($headers{'tus-resumable'} // '') || 'application/offset+octet-stream' ne $type);
    return (400, {}, '') if 'ietf' eq $k->{dialect}
      && ('11' ne ($headers{'upload-draft-interop-version'} // '') || 'application/partial-upload' ne $type);
    if ('advance' eq $fault) {
      $bytes .= substr($body, 0, 100);
      spew("$SCTL/$id.bin", $bytes);
    }
    return (409, { %$own, 'upload-offset' => length $bytes,
      ('ietf' eq $k->{dialect} ? ('upload-complete' => '?0') : ()) }, '')
      if $offset !~ /\A\d+\z/ || $offset != length $bytes;
    $bytes .= $body;
    spew("$SCTL/$id.bin", $bytes);
    my $complete = length $bytes == $k->{size} ? 1 : 0;
    return (400, {}, '')
      if 'ietf' eq $k->{dialect} && $complete != ('?1' eq ($headers{'upload-complete'} // '') ? 1 : 0);
    return (204, { %$own, 'upload-offset' => length $bytes,
      ('ietf' eq $k->{dialect} ? ('upload-complete' => $complete ? '?1' : '?0') : ()) }, '');
  });
  return unless defined $status;
  $hdrs = { %$hdrs, 'content-length' => length $out } unless 204 == $status;
  print {$conn} "HTTP/1.1 $status X\r\n" . join('', map { "$_: $hdrs->{$_}\r\n" } sort keys %$hdrs)
    . "Connection: close\r\n\r\n" . $out;
  return;
}

sub slisten {
  my ($paths, $other) = @_;
  my $listen = IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => 0,
    Listen => 16, Proto => 'tcp', ReuseAddr => 1) or die "listen: $!";
  my $port = $listen->sockport;
  my $pid = fork();
  die "fork: $!" unless defined $pid;
  if (0 == $pid) {
    local $SIG{CHLD} = 'IGNORE';
    while (my $conn = $listen->accept) {
      my $child = fork();
      if (defined $child && 0 == $child) {
        local $SIG{PIPE} = 'IGNORE';
        alarm 20;
        eval { sanswer($conn, $paths, $other) };
        close $conn;
        POSIX::_exit(0);
      }
      close $conn;
    }
    POSIX::_exit(0);
  }
  close $listen;
  return ($pid, "http://127.0.0.1:$port");
}

sub body_of {
  my ($body) = @_;
  return '' unless defined $body;
  return "$body" unless ref $body eq 'CODE';
  my $out = '';
  while (defined(my $c = $body->())) { $out .= $c }
  return $out;
}

# A session server on system.fetch that keeps one upload and answers as its
# dialect does, unless the case's script answers first.
sub scripted_session {
  my ($ref, $script) = @_;
  $script //= {};
  my $s = { size => 0, bytes => '', patches => 0, reads => 0, puts => [], complete => 0, asked => '' };
  my $say = sub {
    my ($said) = @_;
    my $text = defined $said->{body} ? $SJSON->encode($said->{body}) : '';
    my $parsed = defined $said->{body} ? $said->{body} : undef;
    return { status => $said->{status}, statusText => 'X', headers => {
      'content-type' => 'application/json',
      ('tus' eq $ref->{dialect} ? ('tus-resumable' => '1.0.0') : ()),
      %{ $said->{headers} || {} } }, json => sub { $parsed }, body => $text };
  };
  $s->{fetch} = sub {
    my ($url, $def) = @_;
    my $method = uc($def->{method} // 'GET');
    my $body = body_of($def->{body});
    my $sent = $def->{headers} || {};
    if ('POST' eq $method) {
      $s->{size} = 0 + (($SJSON->decode('' eq $body ? '{}' : $body))->{size} // 0);
      $s->{complete} = 'tus' eq $ref->{dialect} && 0 == $s->{size} ? 1 : 0;
      my ($path) = $url =~ m{\A[^:]+://[^/]+([^?]*)};
      $s->{asked} = $url;
      return ($say->({ status => 201, headers => { location => $script->{location} // "$path/s1" },
        body => { id => 's1', size => $s->{size}, offset => 0 } }), undef);
    }
    if ('GET' eq $method) {
      $s->{reads}++;
      my $said = $script->{read} ? $script->{read}->($s) : undef;
      return ($say->($said // { status => 200,
        headers => { 'upload-offset' => length $s->{bytes}, ietf_done($ref, $s->{complete}) },
        body => { id => 's1', size => $s->{size}, offset => length $s->{bytes} } }), undef);
    }
    $s->{patches}++;
    push @{ $s->{puts} }, header_of($sent, 'upload-complete');
    my $offset = 0 + (header_of($sent, 'upload-offset') || 0);
    my $last = '?1' eq header_of($sent, 'upload-complete') ? 1 : 0;
    my $scripted = $script->{append} ? $script->{append}->($s, $offset, $body, $last) : undef;
    return ($say->($scripted), undef) if $scripted;
    return ($say->({ status => 409, headers => { 'upload-offset' => length $s->{bytes} } }), undef)
      if $offset != length $s->{bytes};
    $s->{bytes} .= $body;
    $s->{complete} = length $s->{bytes} == $s->{size} && ('tus' eq $ref->{dialect} || $last) ? 1 : 0;
    return ($say->({ status => 204, headers => { 'upload-offset' => length $s->{bytes},
      ietf_done($ref, $s->{complete}) } }), undef);
  };
  return $s;
}

sub header_of {
  my ($headers, $name) = @_;
  my ($key) = grep { $name eq lc $_ } keys %{ $headers || {} };
  return defined $key ? "$headers->{$key}" : '';
}

sub ietf_done {
  my ($ref, $done) = @_;
  return 'ietf' eq $ref->{dialect} ? ('upload-complete' => $done ? '?1' : '?0') : ();
}

sub scripted_open {
  my ($ref, $s, $opts, $size, $sdkopts) = @_;
  my $sdk = client('http://api.test', $opts, { %{ $sdkopts || {} }, system => { fetch => $s->{fetch} } });
  my $accessor = $ref->{accessor};
  my $ent = $sdk->$accessor();
  $ent->create({ size => $size // $SESSION_SIZE });
  return ($sdk, $ent);
}

sub sha256_of { MIME::Base64::encode_base64(Digest::SHA::sha256($_[0]), '') }

sub conflicted {
  my ($what, $why) = @_;
  my $err = refused($what);
  is(code_of($err), 'binary_session_conflict', "$why: $err");
  is($err->{status}, 409, $why);
  return $err;
}

# A caller's filehandle that says whether it was let go.
sub caller_stream {
  my ($total) = @_;
  my $buf = join('', map { chr($_ & 255) x 500 } 1 .. $total / 500);
  open(my $fh, '<', \$buf) or die "stream: $!";
  return $fh;
}

# The arguments outside their path that both endpoints send() calls declare.
sub session_args {
  my ($ref) = @_;
  my $ops = $CONFIG->{entity}{ $ref->{entity} }{op};
  my ($append) = grep { ref $_->{body} eq 'HASH' && 'raw' eq ($_->{body}{kind} // '') && $_->{body}{binary} }
    map { @{ ($ops->{$_} || {})->{points} || [] } } qw(update patch create);
  my %others = map { (join("\0", @$_{qw(kind name wire)}) => 1) } slot_args($append);
  return grep { $others{ join("\0", @$_{qw(kind name wire)}) } }
    slot_args((($ops->{load} || {})->{points} || [])->[0]);
}

sub session_cases {
  my ($base, $other, $first) = @_;
  my @out;
  my $add = sub { push @out, { name => $_[0], run => $_[1] } };
  my $stored = sub { sbytes($_[0]->data_get->{id}) // '' };
  my $opened = sub {
    my ($sdk, $ref) = @_;
    my $accessor = $ref->{accessor};
    my $ent = $sdk->$accessor();
    $ent->create({ size => $SESSION_SIZE });
    return $ent;
  };
  my $plugin = sub { 'tus' eq $_[0]{dialect} ? 'session-tus' : 'session-rufh' };
  my $content = sub {
    my ($sdk, $seed) = @_;
    my $all = session_content($seed);
    my $at = 0;
    return $sdk->binary->stream(sub {
      return undef if $at >= length $all;
      my $c = substr($all, $at, 500);
      $at += 500;
      return $c;
    }, { size => length $all });
  };

  $add->("send() moves the whole source in chunks, with the dialect's own headers", sub {
    my ($ref) = @_;
    my $sdk = client($base, { session => { chunk => 1000 } });
    my $ent = $opened->($sdk, $ref);
    my @seen;
    is($ent->send(session_content(1), undef, { progress => sub { push @seen, $_[0] } }), $ent,
      'send() resolves to the entity');
    ok($stored->($ent) eq session_content(1), 'stored equal');
    my $patches = slogged('patches');
    is(scalar @$patches, 5, 'five appends');
    if ('tus' eq $ref->{dialect}) {
      is($patches->[-1]{headers}{'tus-resumable'}, '1.0.0', 'tus header on the last');
    }
    else {
      is($patches->[-1]{headers}{'upload-complete'}, '?1', 'the last says complete');
      is($patches->[0]{headers}{'upload-complete'}, '?0', 'the first does not');
    }
    is($seen[-1]{count}, $SESSION_SIZE, 'the last report counts the whole');
  });

  $add->("send() takes the arguments its entity's match holds", sub {
    my ($ref) = @_;
    my @args = session_args($ref);
    my $s = scripted_session($ref);
    my $fetch = $s->{fetch};
    my @sent;
    $s->{fetch} = sub {
      my ($url, $def) = @_;
      if ('POST' ne uc($def->{method} // 'GET')) {
        push @sent, carried($url, $def->{headers}, @args);
        is(ProjectNameUtilities::header_value($def->{headers}, 'x-trace'), 't1', "the call's own header goes with it");
      }
      return $fetch->($url, $def);
    };
    my (undef, $ent) = scripted_open($ref, $s, { session => { chunk => 2000 } });
    $ent->match_set({ %{ $ent->match_get }, named(@args) });
    $ent->send(session_content(16), undef, { headers => { 'x-trace' => 't1' } });
    is(length $s->{bytes}, $SESSION_SIZE, 'the whole content');
    ok($s->{reads} && $s->{patches}, "$s->{reads} $s->{patches}");
    is_deeply(\@sent, [(expected(@args)) x ($s->{reads} + $s->{patches})], 'each request');
  });

  $add->("the session's size is its record's, and its offset what the answer's header states first", sub {
    my ($ref) = @_;
    return pass('no stream plugin') unless has('stream');
    my $s = scripted_session($ref, { read => sub {
      my ($one) = @_;
      return { status => 200, headers => { 'upload-offset' => length $one->{bytes}, ietf_done($ref, $one->{complete}) },
        body => { id => 's1', size => $SESSION_SIZE, offset => 7 } };
    } });
    my ($sdk, $ent) = scripted_open($ref, $s, { session => { chunk => 2000 } });
    $ent->send($sdk->binary->stream(caller_stream($SESSION_SIZE)));
    is(length $s->{bytes}, $SESSION_SIZE, 'the session has it whole');
  });

  $add->('a dropped append resumes from the offset the server holds', sub {
    my ($ref) = @_;
    return pass('no fs plugin') unless has('fs');
    my $dir = tmpdir();
    my $file = File::Spec->catfile($dir, 'up.bin');
    spew($file, session_content(2));
    my $sdk = client($base, { session => { chunk => 2000 } });
    my $ent = $opened->($sdk, $ref);
    splan('drop');
    $ent->send($sdk->binary->path($file));
    ok($stored->($ent) eq session_content(2), 'stored equal');
  });

  $add->('a stream source that failed after bytes left is spent, never buffered', sub {
    my ($ref) = @_;
    return pass('no stream plugin') unless has('stream');
    my $sdk = client($base, { session => { chunk => 2000 } });
    my $ent = $opened->($sdk, $ref);
    splan('drop');
    is(code_of(refused(sub { $ent->send($content->($sdk, 3)) })), 'binary_source_spent', 'spent');
    is(scalar @{ slogged('reads') }, 1, 'one offset read');
  });

  $add->('a 409 moves the append to the offset read after it', sub {
    my ($ref) = @_;
    my $sdk = client($base, { session => { chunk => 1000 } });
    my $ent = $opened->($sdk, $ref);
    splan('advance');
    $ent->send(session_content(4));
    ok($stored->($ent) eq session_content(4), 'stored equal');
    is(scalar @{ slogged('reads') }, 2, 'two offset reads');
  });

  $add->('an expired session is final, with its status', sub {
    my ($ref) = @_;
    for my $lapse (qw(expire lapse)) {
      my $sdk = client($base);
      my $ent = $opened->($sdk, $ref);
      splan($lapse);
      my $err = refused(sub { $ent->send(session_content(5)) });
      is(code_of($err), 'binary_session_expired', $lapse);
      is($err->{status}, 404, $lapse);
    }
  });

  $add->('a token resumes the session in another client', sub {
    my ($ref) = @_;
    my $sdk = client($base, { session => { chunk => 2000, attempts => 1 } });
    my $ent = $opened->($sdk, $ref);
    splan('drop');
    ok(defined refused(sub { $ent->send(session_content(6)) }), 'the first send fails');
    my $token = JSON::PP->new->decode(JSON::PP->new->encode($ent->token));
    is($token->{'binary$'}, 'session', 'a session token');
    is($token->{entity}, $ref->{entity}, 'for this entity');
    my $accessor = $ref->{accessor};
    my $again = client($base, { session => { chunk => 2000 } })->$accessor()->resume($token);
    $again->send(session_content(6));
    ok((sbytes($token->{match}{id}) // '') eq session_content(6), 'stored equal');
  });

  $add->('a token on the server its operations declare resumes there', sub {
    my ($ref) = @_;
    my $accessor = $ref->{accessor};
    my @points = map { @{ $_->{points} } } values %{ $CONFIG->{entity}{ $ref->{entity} }{op} };
    my @held = map { $_->{servers} } @points;
    $_->{servers} = [{ url => $base }] for @points;
    my $ran = eval {
      my $own = sub { client('', { session => { chunk => 2000, attempts => 1 } })->$accessor() };
      my $ent = $own->();
      $ent->create({ size => $SESSION_SIZE });
      splan('drop');
      ok(defined refused(sub { $ent->send(session_content(10)) }), 'the first send fails');
      my $token = JSON::PP->new->decode(JSON::PP->new->encode($ent->token));
      ok(0 == index($token->{url}, $base), $token->{url});
      $own->()->resume($token)->send(session_content(10));
      ok((sbytes($token->{match}{id}) // '') eq session_content(10), 'stored equal');
      is(code_of(refused(sub { $own->()->resume({ %$token, url => "$other/x" }) })), 'binary_resume_invalid',
        'another origin is refused');
      1;
    };
    my $err = $@;
    for my $i (0 .. $#points) {
      defined $held[$i] ? ($points[$i]{servers} = $held[$i]) : delete $points[$i]{servers};
    }
    die $err unless $ran;
  });

  $add->('a token for another entity, or none, is refused', sub {
    my ($ref) = @_;
    my $accessor = $ref->{accessor};
    my $ent = client($base)->$accessor();
    for my $token (undef,
      { 'binary$' => 'session', entity => 'other', dialect => $ref->{dialect}, match => {}, offset => 0 },
      { 'binary$' => 'session', entity => $ref->{entity}, dialect => $ref->{dialect},
        match => { id => {} }, offset => 0 },
      { 'binary$' => 'session', entity => $ref->{entity}, dialect => $ref->{dialect}, match => {},
        offset => -1 }) {
      is(code_of(refused(sub { $ent->resume($token) })), 'binary_resume_invalid',
        $JSONX->encode([$token]));
    }
  });

  $add->('a session on another origin is refused, and its URL is a secret', sub {
    my ($ref) = @_;
    my $sdk = client($base);
    splan('elsewhere');
    my $ent = $opened->($sdk, $ref);
    splan();
    my $told = sstate()->{kept}{ $ent->data_get->{id} }{location};
    my $root = $sdk->get_root_ctx;
    my $clean = sub { $JSONX->encode($root->{utility}{clean}->($root, $_[0])) };
    ok(0 > index($clean->({ told => $told }), $told), 'the Location is a secret before token()');
    my $masked = sub {
      my ($own, $when) = @_;
      my $forms = [$told, $told =~ s{\Ahttp://}{}r, "signature=$SESSION_SIGNED", $SESSION_SIGNED];
      is_deeply($own->get_utility->{clean}->($own->get_root_ctx, $forms), [('[redacted]') x 4], $when);
    };
    $masked->($sdk, 'the client masks each form of the Location');
    is(code_of(refused(sub { $ent->send(session_content(7)) })), 'binary_redirect_refused', 'refused');
    my $url = $ent->token->{url};
    ok(0 == index($url, $other), $url);
    ok(0 > index($clean->({ url => $url }), $url), 'the token URL is a secret');
    is($url, $told, 'the token holds the URL as it was told');
    my $later = client($base, { hosts => ['localhost'] });
    my $accessor = $ref->{accessor};
    $later->$accessor()->resume($ent->token);
    $masked->($later, 'a later client that resumes the session masks each form of its URL');
  });

  $add->('write: false refuses before any request', sub {
    my ($ref) = @_;
    my $ent = $opened->(client($base, { write => $JFALSE }), $ref);
    splan();
    is(code_of(refused(sub { $ent->send(session_content(8)) })), 'binary_denied', 'denied');
    is(scalar @{ slogged('patches') }, 0, 'no append');
  });

  $add->("a server's max-append-size bounds each append", sub {
    my ($ref) = @_;
    return pass('tus has no append limit') unless 'ietf' eq $ref->{dialect};
    my $sdk = client($base, { session => { chunk => 4000 } });
    my $ent = $opened->($sdk, $ref);
    splan('limit');
    $ent->send(session_content(9));
    my @lengths = map { $_->{length} } @{ slogged('patches') };
    ok(!grep({ $_ > 1024 } @lengths), "append lengths: @lengths");
    ok($stored->($ent) eq session_content(9), 'stored equal');
  });

  $add->("send() names the dialect's plugin when the SDK lacks it", sub {
    my ($ref) = @_;
    return pass('the plugin is here') if has($plugin->($ref));
    my $ent = $opened->(client($base), $ref);
    my $err = refused(sub { $ent->send(session_content(10)) });
    is(code_of($err), 'binary_feature_inactive', 'inactive');
    ok(0 <= index("$err", $plugin->($ref) . ' plugin'), "$err");
  });

  $add->('H32: an append answered with an offset past what it sent is refused for good', sub {
    my ($ref) = @_;
    my $s = scripted_session($ref, { append => sub {
      my ($s, undef, $body) = @_;
      $s->{bytes} .= $body;
      return { status => 204, headers => { 'upload-offset' => $SESSION_SIZE } };
    } });
    my (undef, $ent) = scripted_open($ref, $s, { session => { chunk => 1000 } });
    conflicted(sub { $ent->send(session_content(11)) }, 'offset past the bytes sent');
    is($s->{patches}, 1, 'one append');
    is(length $s->{bytes}, 1000, 'the server holds one');
  });

  $add->('H32: an offset read past the size is refused before any append', sub {
    my ($ref) = @_;
    my $s = scripted_session($ref, { read => sub {
      my ($s) = @_;
      return { status => 200, headers => { 'upload-offset' => '999999' },
        body => { id => 's1', size => $s->{size}, offset => 999999 } };
    } });
    my (undef, $ent) = scripted_open($ref, $s, { session => { chunk => 1000 } });
    conflicted(sub { $ent->send(session_content(12)) }, 'read past the size');
    is($s->{patches}, 0, 'no append');
  });

  $add->('H32: an offset that does not fit a safe integer is refused, read or answered', sub {
    my ($ref) = @_;
    my $huge = '99999999999999999999';
    my $read = scripted_session($ref, { read => sub {
      return { status => 200, headers => { 'upload-offset' => $huge },
        body => { id => 's1', size => $_[0]{size} } };
    } });
    my (undef, $first) = scripted_open($ref, $read);
    conflicted(sub { $first->send(session_content(13)) }, 'read');
    is($read->{patches}, 0, 'no append');
    my $answered = scripted_session($ref, { append => sub {
      return { status => 204, headers => { 'upload-offset' => $huge } };
    } });
    my (undef, $second) = scripted_open($ref, $answered, { session => { chunk => 1000 } });
    like(conflicted(sub { $second->send(session_content(13)) }, 'answered')->msg, qr/safe integer/,
      'the answer does not fit');
    is($answered->{patches}, 1, 'one append');
  });

  $add->('H32: a 409 is judged by the offset read after it, never by its own header', sub {
    my ($ref) = @_;
    my $s = scripted_session($ref, { append => sub {
      return { status => 409, headers => { 'upload-offset' => $SESSION_SIZE } };
    } });
    my (undef, $ent) = scripted_open($ref, $s, { session => { chunk => 1000, attempts => 3 } });
    refused(sub { $ent->send(session_content(14)) });
    is(length $s->{bytes}, 0, 'nothing stored');
    is($s->{patches}, 3, 'three appends');
    is($s->{reads}, 3, 'three reads');
  });

  $add->('H32: an append answered without the offset it reached is refused', sub {
    my ($ref) = @_;
    my $s = scripted_session($ref, { append => sub {
      my ($s, undef, $body) = @_;
      $s->{bytes} .= $body;
      return { status => 204 };
    } });
    my (undef, $ent) = scripted_open($ref, $s, { session => { chunk => 1000 } });
    like(conflicted(sub { $ent->send(session_content(15)) }, 'no offset')->msg, qr/without the offset/,
      'without the offset');
    is($s->{patches}, 1, 'one append');
  });

  $add->('H32: an offset short of what was sent is continued from', sub {
    my ($ref) = @_;
    my $s = scripted_session($ref, { append => sub {
      my ($s, $offset, $body, $last) = @_;
      return undef if $offset != length $s->{bytes};
      $s->{bytes} .= length $body <= 100 ? $body : substr($body, 0, length($body) - 100);
      $s->{complete} = length $s->{bytes} == $s->{size} && ('tus' eq $ref->{dialect} || $last) ? 1 : 0;
      return { status => 204, headers => { 'upload-offset' => length $s->{bytes},
        ietf_done($ref, $s->{complete}) } };
    } });
    my (undef, $ent) = scripted_open($ref, $s, { session => { chunk => 1000 } });
    $ent->send(session_content(16));
    ok($s->{bytes} eq session_content(16), 'the whole file arrives');
  });

  $add->('H32: an append the server takes no bytes of is a failure', sub {
    my ($ref) = @_;
    my $s = scripted_session($ref, { append => sub {
      my ($s) = @_;
      return 20 < $s->{patches} ? { status => 410, body => {} }
        : { status => 204, headers => { 'upload-offset' => length $s->{bytes}, ietf_done($ref, 0) } };
    } });
    my (undef, $ent) = scripted_open($ref, $s, { session => { chunk => 1000, attempts => 3 } });
    conflicted(sub { $ent->send(session_content(17)) }, 'no advance');
    is($s->{patches}, 3, 'three appends');
  });

  $add->("H32: an empty source completes the session the dialect's way", sub {
    my ($ref) = @_;
    for my $streamed (0, has('stream') ? 1 : ()) {
      my $s = scripted_session($ref);
      my ($sdk, $ent) = scripted_open($ref, $s, {}, 0);
      my $source = $streamed ? $sdk->binary->stream(sub { undef }, { size => 0 }) : '';
      is($ent->send($source), $ent, 'send() resolves to the entity');
      is_deeply($s->{puts}, 'ietf' eq $ref->{dialect} ? ['?1'] : [], 'the appends');
      ok($s->{complete}, 'the server holds the upload complete');
    }
  });

  $add->('a stream that declares no bytes and gives some is refused by send()', sub {
    my ($ref) = @_;
    return pass('no stream plugin') unless has('stream');
    my $s = scripted_session($ref);
    my ($sdk, $ent) = scripted_open($ref, $s, {}, 0);
    my @pieces = ('abc');
    my $source = $sdk->binary->stream(sub { shift @pieces }, { size => 0 });
    is(code_of(refused(sub { $ent->send($source) })), 'binary_source_refused', 'the code');
    is($s->{patches} // 0, 0, 'no append');
  });

  $add->('H32: the IETF upload ends only when the server says it is complete', sub {
    my ($ref) = @_;
    return pass('tus says complete by the offset') unless 'ietf' eq $ref->{dialect};
    my $unconfirmed = scripted_session($ref, { append => sub {
      my ($s, $offset, $body, $last) = @_;
      return undef if $offset != length $s->{bytes};
      $s->{bytes} .= $body;
      return { status => 204, headers => { 'upload-offset' => length $s->{bytes},
        ($last ? ('upload-complete' => '?0') : ()) } };
    } });
    my (undef, $first) = scripted_open($ref, $unconfirmed, { session => { chunk => 1000 } });
    conflicted(sub { $first->send(session_content(18)) }, 'unconfirmed');
    is($unconfirmed->{reads}, 2, 'the offset read again');

    my $confirmed = scripted_session($ref, { append => sub {
      my ($s, $offset, $body, $last) = @_;
      return undef if $offset != length $s->{bytes};
      $s->{bytes} .= $body;
      $s->{complete} = $last;
      return $last ? { status => 200, headers => { 'upload-complete' => '?1' }, body => { id => 's1' } }
        : { status => 204, headers => { 'upload-offset' => length $s->{bytes} } };
    } });
    my (undef, $second) = scripted_open($ref, $confirmed, { session => { chunk => 1000 } });
    is($second->send(session_content(18)), $second, 'complete');
    ok($confirmed->{bytes} eq session_content(18), 'stored equal');
  });

  $add->('H32: an IETF append answered with Upload-Complete alone took all it was sent', sub {
    my ($ref) = @_;
    return pass('tus states every offset') unless 'ietf' eq $ref->{dialect};
    my $s = scripted_session($ref, { append => sub {
      my ($s, $offset, $body, $last) = @_;
      return undef if $offset != length $s->{bytes};
      $s->{bytes} .= $body;
      $s->{complete} = $last;
      return { status => 204, headers => { ietf_done($ref, $last) } };
    } });
    my (undef, $ent) = scripted_open($ref, $s, { session => { chunk => 1000 } });
    is($ent->send(session_content(18)), $ent, 'send() resolves to the entity');
    ok($s->{bytes} eq session_content(18), 'stored equal');
    is_deeply([$s->{patches}, $s->{reads}], [5, 1], 'five appends and one offset read');
  });

  $add->('H32: an IETF upload whose target refuses it is over', sub {
    my ($ref) = @_;
    return pass('tus has no word for it') unless 'ietf' eq $ref->{dialect};
    for my $case ([403, 1], [422, 5]) {
      my ($status, $at) = @$case;
      my $s = scripted_session($ref, { append => sub {
        my ($s, undef, $body) = @_;
        return undef if $at != $s->{patches};
        $s->{bytes} .= $body;
        $s->{complete} = 1;
        return { status => $status, headers => { ietf_done($ref, 1) }, body => { message => 'refused' } };
      } });
      my ($sdk, $ent) = scripted_open($ref, $s, { session => { chunk => 1000 } });
      is(refused(sub { $ent->send(session_content(18)) })->{status}, $status, "the status is $status");
      like(conflicted(sub { $ent->send(session_content(18)) }, 'sent again')->msg,
        qr/ended with HTTP $status/, 'a second send says how the upload ended');
      is_deeply([$s->{patches}, $s->{reads}], [$at, 1], "the requests up to $status");
      my $token = $SJSON->decode($SJSON->encode($ent->token));
      is($token->{refused}, $status, 'the token keeps it');
      my $accessor = $ref->{accessor};
      is(code_of(refused(sub { $sdk->$accessor()->resume($token) })), 'binary_resume_invalid',
        'the token is not resumed');
    }
  });

  $add->('H32: an IETF upload that is complete before its last byte is refused', sub {
    my ($ref) = @_;
    return pass('tus says complete by the offset') unless 'ietf' eq $ref->{dialect};
    my $early = sub {
      my ($patches, $script) = @_;
      my $s = scripted_session($ref, $script);
      my (undef, $ent) = scripted_open($ref, $s, { session => { chunk => 1000 } });
      like(conflicted(sub { $ent->send(session_content(18)) }, 'complete early')->msg,
        qr/before its last byte/, 'before its last byte');
      is_deeply([$s->{patches}, $s->{reads}], [$patches, 1], "$patches appends and one offset read");
    };
    for my $stated ({ 'upload-offset' => '1000' }, {}) {
      $early->(1, { append => sub {
        return { status => 204, headers => { %$stated, ietf_done($ref, 1) } };
      } });
    }
    $early->(0, { read => sub {
      my ($s) = @_;
      return { status => 200, headers => { 'upload-offset' => '1000', ietf_done($ref, 1) },
        body => { id => 's1', size => $s->{size}, offset => 1000 } };
    } });
  });

  $add->('H32: a parameter on a header of the IETF dialect changes nothing', sub {
    my ($ref) = @_;
    return pass('tus has no structured header') unless 'ietf' eq $ref->{dialect};
    my $stated = sub {
      my ($s) = @_;
      return { 'upload-offset' => length($s->{bytes}) . ';a=1', 'upload-length' => "$s->{size};a",
        'upload-complete' => ($s->{complete} ? '?1' : '?0') . ';a="b;c"',
        'upload-limit' => 'max-size=9000;a, max-append-size=2000;a="b"' };
    };
    my $s = scripted_session($ref, {
      read => sub {
        my ($s) = @_;
        return { status => 200, headers => $stated->($s), body => { id => 's1', offset => length $s->{bytes} } };
      },
      append => sub {
        my ($s, $offset, $body, $last) = @_;
        return undef if $offset != length $s->{bytes};
        $s->{bytes} .= $body;
        $s->{complete} = $last;
        return { status => 204, headers => $stated->($s) };
      },
    });
    my (undef, $ent) = scripted_open($ref, $s, {});
    is($ent->send(session_content(18)), $ent, 'send() resolves to the entity');
    ok($s->{bytes} eq session_content(18), 'stored equal');
    is_deeply([$s->{patches}, $s->{reads}], [3, 1], 'three appends and one offset read');
  });

  $add->('H33: a server that rewinds after every success fails within attempts', sub {
    my ($ref) = @_;
    my $s = scripted_session($ref, { append => sub {
      my ($s, $offset, $body) = @_;
      return undef if 50 < $s->{patches};
      if (0 != $offset) {
        $s->{bytes} = '';
        return { status => 409, headers => { 'upload-offset' => '0' } };
      }
      $s->{bytes} = $body;
      return { status => 204, headers => { 'upload-offset' => length $s->{bytes}, ietf_done($ref, 0) } };
    } });
    my (undef, $ent) = scripted_open($ref, $s, { session => { chunk => 1000, attempts => 3 } });
    conflicted(sub { $ent->send(session_content(19)) }, 'rewinds');
    ok($s->{patches} <= 6, "appends sent: $s->{patches}");
  });

  $add->('H22: a progress callback that dies changes nothing in send()', sub {
    my ($ref) = @_;
    my @sources = (['bytes', sub { session_content(20) }]);
    push @sources, ['stream', sub { $content->($_[0], 20) }] if has('stream');
    for my $source (@sources) {
      my ($kind, $make) = @$source;
      for my $progress (sub { die "caller bug\n" }, sub { die { caller => 'bug' } }) {
        my $s = scripted_session($ref);
        my ($sdk, $ent) = scripted_open($ref, $s, { session => { chunk => 1000 } });
        my $calls = 0;
        is($ent->send($make->($sdk), undef, { progress => sub { $calls++; $progress->() } }), $ent, $kind);
        ok($s->{bytes} eq session_content(20), "$kind: stored equal");
        is($s->{reads}, 1, "$kind: one offset read");
        ok(0 < $calls, "$kind: the callback was called");
      }
    }
  });

  $add->("H22: a progress callback that dies does not cut a put()'s body", sub {
    my ($ref) = @_;
    my $write = $FOUND->{write}[0];
    return pass('not this entity, or no write slot') if $ref->{entity} ne $first || !$write;
    my $body = "\x07" x 70000;
    my $dir = tmpdir();
    my $file = File::Spec->catfile($dir, 'up.bin');
    spew($file, $body);
    my @sources;
    if (has('stream')) {
      push @sources, ['stream', sub {
        my $at = 0;
        $_[0]->binary->stream(sub {
          return undef if $at >= length $body;
          my $c = substr($body, $at, 7000);
          $at += 7000;
          return $c;
        }, { size => length $body });
      }];
    }
    push @sources, ['path', sub { $_[0]->binary->path($file) }] if has('fs');
    for my $source (@sources) {
      my ($kind, $make) = @$source;
      my @arrived;
      my $sdk = via(sub {
        push @arrived, length body_of($_[1]{body});
        return (json_reply(), undef);
      });
      my ($ent, $h) = handle($sdk, $write);
      is($h->put($make->($sdk), undef, { progress => sub { die "caller bug\n" } }), $ent, $kind);
      is_deeply(\@arrived, [length $body], "$kind: the body arrived whole, once");
    }
  });

  $add->("H35: send() lets the caller's stream go, whatever the end", sub {
    my ($ref) = @_;
    return pass('no stream plugin') unless has('stream');
    for my $status (410, 413) {
      my $s = scripted_session($ref, { append => sub { { status => $status, body => {} } } });
      my ($sdk, $ent) = scripted_open($ref, $s, { session => { chunk => 1000 } });
      my $fh = caller_stream($SESSION_SIZE);
      ok(defined refused(sub { $ent->send($sdk->binary->stream($fh, { size => $SESSION_SIZE })) }),
        "$status: refused");
      ok(!defined Scalar::Util::openhandle($fh), "$status: the caller's stream was let go");
    }
    my $unread = scripted_session($ref, { read => sub { { status => 410, body => {} } } });
    my ($esdk, $early) = scripted_open($ref, $unread);
    my $fh = caller_stream($SESSION_SIZE);
    is(code_of(refused(sub { $early->send($esdk->binary->stream($fh, { size => $SESSION_SIZE })) })),
      'binary_session_expired', 'expired before a read');
    ok(!defined Scalar::Util::openhandle($fh), 'the unread stream was let go');

    my $s = scripted_session($ref);
    my ($sdk, $ent) = scripted_open($ref, $s, { session => { chunk => 1000 } }, 3000);
    my $longer = caller_stream($SESSION_SIZE);
    is($ent->send($sdk->binary->stream($longer), { size => 3000 }), $ent, 'sent');
    is(length $s->{bytes}, 3000, 'the session size arrived');
    ok(!defined Scalar::Util::openhandle($longer), 'the longer stream was let go after the send');
  });

  # A session the server dropped after its first append, and its token.
  my $dropped = sub {
    my ($ref, $body) = @_;
    my $s = scripted_session($ref, { append => sub {
      2 == $_[0]{patches} ? { status => 500, body => {} } : undef
    } });
    my (undef, $ent) = scripted_open($ref, $s, { session => { chunk => 1000, attempts => 1 } });
    ok(defined refused(sub { $ent->send($body) }), 'the first send fails');
    return ($s, JSON::PP->new->decode(JSON::PP->new->encode($ent->token)));
  };

  $add->('H36: a resumed session refuses a source of another size', sub {
    my ($ref) = @_;
    my ($s, $token) = $dropped->($ref, session_content(21));
    is($token->{offset}, 1000, 'the token holds the offset');
    my $accessor = $ref->{accessor};
    my $again = client('http://api.test', {}, { system => { fetch => $s->{fetch} } })->$accessor();
    my $patches = $s->{patches};
    is(code_of(refused(sub { $again->resume($token)->send(session_content(21) x 2) })),
      'binary_resume_invalid', 'a bigger source');
    is(code_of(refused(sub { $again->resume($token)->send(session_content(21), { size => 6000 }) })),
      'binary_resume_invalid', 'another size option');
    is($s->{patches}, $patches, 'no append');

    my $fresh = scripted_session($ref);
    my (undef, $ent) = scripted_open($ref, $fresh);
    is(code_of(refused(sub { $ent->send(session_content(21), { size => 6000 }) })),
      'binary_source_refused', 'a fresh session and another size option');
    my $told = scripted_session($ref, { read => sub {
      return { status => 200, headers => { 'upload-offset' => '0', 'upload-length' => '6000' },
        body => { id => 's1', size => $_[0]{size}, offset => 0 } };
    } });
    my (undef, $opened) = scripted_open($ref, $told);
    is(code_of(refused(sub { $opened->send(session_content(21)) })), 'binary_source_refused',
      'a server stating another length');
    is($fresh->{patches} + $told->{patches}, 0, 'no append');
  });

  $add->('H36: a resumed session refuses a source of other content, and takes its own', sub {
    my ($ref) = @_;
    my ($s, $token) = $dropped->($ref, session_content(22));
    is($token->{sha256}, sha256_of(substr(session_content(22), 0, 1000)), 'the token binds the bytes');
    my $accessor = $ref->{accessor};
    my $again = client('http://api.test', { session => { chunk => 1000 } },
      { system => { fetch => $s->{fetch} } })->$accessor();
    my $patches = $s->{patches};
    is(code_of(refused(sub { $again->resume($token)->send(session_content(23)) })),
      'binary_resume_invalid', 'other content');
    is($s->{patches}, $patches, 'no append');
    my $resumed = $again->resume($token);
    is($resumed->send(session_content(22)), $resumed, 'its own content');
    ok($s->{bytes} eq session_content(22), 'stored equal');
    is($resumed->token->{sha256}, sha256_of(session_content(22)), 'the next token binds the whole');
  });

  $add->('H39: a token naming credentials, another scheme or an unlisted origin is refused', sub {
    my ($ref) = @_;
    my $token = sub { { 'binary$' => 'session', entity => $ref->{entity}, dialect => $ref->{dialect},
      match => { id => 's1' }, offset => 0, size => 10, %{ $_[0] } } };
    my $accessor = $ref->{accessor};
    my $ent = client('http://api.test', { hosts => ['cdn.test'] })->$accessor();
    for my $extra ({ url => 'http://user:pw@api.test/upload/s1' }, { url => 'ftp://api.test/upload/s1' },
      { url => 'ftp://cdn.test/upload/s1' }, { url => 'javascript:alert(1)' },
      { url => 'http://elsewhere.test/upload/s1' }, { offset => 11 }, { sha256 => 'not a digest' }) {
      is(code_of(refused(sub { $ent->resume($token->($extra)) })), 'binary_resume_invalid',
        $JSONX->encode([$extra]));
    }
    for my $url ('http://api.test/upload/s1', 'https://cdn.test/upload/s1') {
      is($ent->resume($token->({ url => $url }))->token->{url}, $url, $url);
    }
  });

  $add->('H39: a session whose Location is a query alone keeps the path of its create', sub {
    my ($ref) = @_;
    my $s = scripted_session($ref, { location => '?upload_id=s1' });
    my (undef, $ent) = scripted_open($ref, $s);
    my ($path) = split /\?/, $s->{asked};
    is($ent->token->{url}, "$path?upload_id=s1", 'the token\'s URL');
  });

  $add->("H39: resume() makes the token's URL and record a secret of the client", sub {
    my ($ref) = @_;
    my $sdk = client('http://api.test');
    my $url = 'http://api.test/upload/s1?sig=CAPSIG-r5t6y7u8i9';
    my $id = 'CAPID-o9i8u7y6t5';
    my $accessor = $ref->{accessor};
    $sdk->$accessor()->resume({ 'binary$' => 'session', entity => $ref->{entity},
      dialect => $ref->{dialect}, match => { id => $id }, offset => 0, url => $url });
    my $root = $sdk->get_root_ctx;
    my $seen = $JSONX->encode($root->{utility}{clean}->($root, { url => $url, id => $id }));
    ok(0 > index($seen, 'CAPSIG') && 0 > index($seen, $id), $seen);
  });

  $add->('H39: an append limit below the floor is refused; a limit of zero is none', sub {
    my ($ref) = @_;
    return pass('tus has no append limit') unless 'ietf' eq $ref->{dialect};
    for my $pair (['500', 0], ['0', 5]) {
      my ($limit, $patches) = @$pair;
      my $s = scripted_session($ref, { read => sub {
        my ($s) = @_;
        return { status => 200, headers => { 'upload-offset' => length $s->{bytes},
          'upload-limit' => "max-append-size=$limit", ietf_done($ref, $s->{complete}) },
          body => { id => 's1', size => $s->{size}, offset => length $s->{bytes} } };
      } });
      my (undef, $ent) = scripted_open($ref, $s, { session => { chunk => 1000 } });
      if ('500' eq $limit) {
        ok(0 <= index(conflicted(sub { $ent->send(session_content(24)) }, 'limit')->msg, '500'),
          'the conflict names the limit');
      }
      else {
        $ent->send(session_content(24));
      }
      is($s->{patches}, $patches, "max-append-size=$limit");
    }
  });

  $add->('a chunk option of 0 takes the default chunk', sub {
    my ($ref) = @_;
    my $s = scripted_session($ref);
    my (undef, $ent) = scripted_open($ref, $s, { session => { chunk => 0 } });
    $ent->send(session_content(25));
    is($s->{patches}, 1, 'one append');
    ok($s->{bytes} eq session_content(25), 'stored equal');
  });

  $add->('a source in a field the operation does not declare binary is refused, unsent', sub {
    my ($ref) = @_;
    my $s = scripted_session($ref);
    my $sdk = client('http://api.test', {}, { system => { fetch => $s->{fetch} } });
    my $accessor = $ref->{accessor};
    is(code_of(refused(sub { $sdk->$accessor()->create({ size => 5, note => $sdk->binary->bytes('x') }) })),
      'binary_source_refused', 'refused');
    is($s->{size}, 0, 'no create arrived');
  });

  $add->('a source that changes, says more than it has, or is spent is refused', sub {
    my ($ref) = @_;
    my $write = $FOUND->{write}[0];
    return pass('not this entity, or no write slot') if $ref->{entity} ne $first || !$write;
    my @calls;
    my $sdk = via(sub {
      push @calls, length body_of($_[1]{body});
      return (json_reply(), undef);
    });
    if (has('stream')) {
      my $once = 0;
      my $more = $sdk->binary->stream(sub { $once++ ? undef : "\0" x 4000 }, { size => 3000 });
      my (undef, $h) = handle($sdk, $write);
      my $err = refused(sub { $h->put($more) });
      is(code_of($err), 'binary_source_refused', 'more than declared');
      like("$err", qr/more than the 3000 bytes/, "$err");

      @calls = ();
      my $given = 0;
      my $single = $sdk->binary->stream(sub { $given++ ? undef : "\0" x 100 }, { size => 100 });
      (undef, $h) = handle($sdk, $write);
      $h->put($single);
      (undef, $h) = handle($sdk, $write);
      is(code_of(refused(sub { $h->put($single) })), 'binary_source_spent', 'spent');
      is_deeply(\@calls, [100], 'sent once');
    }
    if (has('fs')) {
      my $dir = tmpdir();
      my $file = File::Spec->catfile($dir, 'grows.bin');
      spew($file, "\x01" x 3000);
      my $named = $sdk->binary->path($file);
      open(my $fh, '>>:raw', $file) or die "append: $!";
      print {$fh} "\x02" x 10;
      close $fh;
      my (undef, $h) = handle($sdk, $write);
      my $err = refused(sub { $h->put($named) });
      is(code_of($err), 'binary_source_refused', 'changed');
      like("$err", qr/changed size/, "$err");
    }
  });

  return @out;
}

{
  my @found = sessions();
  note('binary: session skipped, this SDK declares no upload session') unless @found;
  my $hold = IO::Socket::INET->new(LocalAddr => 'localhost', LocalPort => 0, Listen => 1,
    Proto => 'tcp', ReuseAddr => 1) or die "listen: $!";
  my $other = 'http://localhost:' . $hold->sockport;
  splan();
  my ($spid, $sbase) = slisten(\@found, $other);
  my @cases = session_cases($sbase, $other, @found ? $found[0]{entity} : '');
  my ($sran, $sfailed) = (0, 0);
  for my $ref (@found) {
    my $plugin = 'tus' eq $ref->{dialect} ? 'session-tus' : 'session-rufh';
    for my $kase (@cases) {
      my $named = 0 == index($kase->{name}, 'send() names') ? 1 : 0;
      next if $named == has($plugin);
      next if 0 == index($kase->{name}, 'send() takes the arguments') && !session_args($ref);
      $sran++;
      splan();
      my $ok = subtest "session: $ref->{entity} ($ref->{dialect}): $kase->{name}" => sub {
        my $done = eval { $kase->{run}->($ref); 1 };
        fail($kase->{name} . ': ' . (ref $@ ? code_of($@) . ' ' . "$@" : $@)) unless $done;
      };
      $sfailed++ unless $ok;
    }
  }
  kill 'TERM', $spid;
  waitpid($spid, 0);
  close $hold;
  note("binary: session ran $sran case(s), $sfailed failed");
}

kill 'TERM', $PID;
waitpid($PID, 0);

note("binary: skipped, $ANY") if $ANY;
note("binary: ran $ran case(s), $failed failed");

done_testing();
