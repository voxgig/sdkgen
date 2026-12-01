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
use Time::HiRes ();

use ProjectNameSDK;

my $JTRUE = Voxgig::Struct::JTRUE();
my $JFALSE = Voxgig::Struct::JFALSE();

my $PROBE = ProjectNameSDK->new({ 'base' => 'http://127.0.0.1:1' });
my $CONFIG = $PROBE->get_root_ctx->{config};
# The plugins this SDK was generated with, as the active feature holds them.
my %PLUGINS = map { ($_ => 1) } @{ ProjectNameSDK->new({ 'base' => 'http://127.0.0.1:1',
  feature => { binary => { active => $JTRUE } } })->{_binary}->plugins };
sub has { $PLUGINS{ $_[0] } ? 1 : 0 }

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

sub params {
  my ($point) = @_;
  my %out;
  for my $part (@{ $point->{parts} || [] }) {
    $out{$1} = 'p1' if defined $part && !ref $part && $part =~ /\A\{(.+)\}\z/;
  }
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

# The slots: an action's (or the entity's own) raw binary load, and its raw
# binary upload by update, patch or create.
sub slots {
  my $acc = accessors($PROBE);
  my $out = { read => [], write => [], multipart => [] };
  for my $ename (sort keys %{ $CONFIG->{entity} }) {
    my $accessor = $acc->{$ename};
    next unless defined $accessor;
    my $ops = $CONFIG->{entity}{$ename}{op} || {};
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
          if (grep { $_ eq $opname } qw(update patch create)) && ref $rb eq 'HASH'
            && 'raw' eq ($rb->{kind} // '') && $rb->{binary}
            && !grep { $_->{entity} eq $ename && $_->{slot} eq $slot } @{ $out->{write} };
        push @{ $out->{multipart} }, $one
          if (grep { $_ eq $opname } qw(create update patch)) && ref $rb eq 'HASH'
            && 'multipart' eq ($rb->{kind} // '') && grep { $_->{binary} } @{ $rb->{fields} || [] };
      }
    }
  }
  return $out;
}

my $FOUND = slots();

# An SDK built with every feature need not declare a binary slot; the binary
# lane requires the counted lines, so a skip there still fails it.
unless (grep { @{ $FOUND->{$_} } } qw(read write multipart)) {
  note('binary: skipped, this SDK declares no binary slot');
  plan skip_all => 'this SDK declares no binary slot';
}

sub client {
  my ($base, $opts, $sdkopts) = @_;
  return ProjectNameSDK->new({ base => $base, %{ $sdkopts || {} },
    feature => { binary => { active => $JTRUE, %{ $opts || {} } } } });
}

sub handle {
  my ($sdk, $slot) = @_;
  my $accessor = $slot->{accessor};
  my $ent = $sdk->$accessor();
  $ent->data_set(params($slot->{point}));
  $ent->match_set(params($slot->{point}));
  return ($ent, '' eq $slot->{slot} ? $ent->binary : $ent->binary($slot->{slot}));
}

sub refused {
  my ($what) = @_;
  my $ok = eval { $what->(); 1 };
  die "expected a refusal\n" if $ok;
  return $@;
}

sub code_of { Scalar::Util::blessed($_[0]) && $_[0]->can('code') ? $_[0]->code : "$_[0]" }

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
  my $text = -e "$CTL/arrivals" ? slurp("$CTL/arrivals") : '';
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
  my ($fault, $name) = @{ JSON::PP->new->decode(slurp("$CTL/fault")) };

  open(my $log, '>>:raw', "$CTL/arrivals") or die "arrivals: $!";
  flock($log, 2);
  print {$log} JSON::PP->new->latin1->canonical->encode({ method => $method, url => $url,
    headers => \%headers, body => $body }) . "\n";
  close $log;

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

  $add->('past maxBuffer is refused in memory', sub {
    my ($base) = @_;
    my (undef, $h) = handle(client($base, {}, { maxBuffer => 100 }), $slot);
    is(code_of(refused(sub { $h->bytes })), 'binary_too_large', 'refused');
  });

  $add->('past maxBuffer with no declared length is refused as it arrives', sub {
    my ($base) = @_;
    set_fault('chunked');
    my (undef, $h) = handle(client($base, {}, { maxBuffer => 100 }), $slot);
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

  $add->('requireDigest refuses a file with no digest', sub {
    my ($base) = @_;
    set_fault('nodigest');
    my (undef, $h) = handle(client($base, { requireDigest => $JTRUE }), $slot);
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

    $add->('an undeclared length past maxBytes fails, and leaves no partial file', sub {
      my ($base) = @_;
      set_fault('chunked');
      my $dir = tmpdir();
      my (undef, $h) = handle(client($base, { maxBytes => 100 }), $slot);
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

    $add->('a source that fails mid-send under its transfer limits reports its own error', sub {
      my ($base) = @_;
      my $sdk = client($base, { idle => 5000, connect => 5000 });
      my (undef, $h) = handle($sdk, $slot);
      my $sent = 0;
      my $src = $sdk->binary->stream(sub {
        die "the source broke mid-send\n" if $sent++;
        return 'x' x 65536;
      });
      my $err = refused(sub { $h->put($src) });
      is(code_of($err), 'binary_source_refused', 'refused');
      unlike(text_of($err), qr/the source broke mid-send/, 'without its own message');
      # The listener records the broken request once it sees the connection
      # end, which must not land in the next case.
      for (1 .. 100) { last if @{ arrivals() }; select(undef, undef, undef, 0.02) }
    });

    $add->('a stream source moves past maxBuffer', sub {
      my ($base) = @_;
      my $sdk = client($base, {}, { maxBuffer => 1024 });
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
  return () unless has('fs') || has('stream');
  my ($field) = grep { $_->{binary} } @{ $slot->{point}{body}{fields} };
  my $content = "part\x00\xff$label";
  return ({ name => "$label: a multipart body streams its file part", run => sub {
    my ($base) = @_;
    my $sdk = client($base);
    my $src;
    if (has('fs')) {
      my $dir = tmpdir();
      spew("$dir/part.bin", $content);
      $src = $sdk->binary->path("$dir/part.bin", { type => 'application/octet-stream' });
    }
    else {
      my @once = ($content);
      $src = $sdk->binary->stream(sub { shift @once }, { name => 'part.bin' });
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
      }, { feature => { binary => { active => $JTRUE } } });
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
      }, { feature => { binary => { active => $JTRUE } } });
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
      my $sdk = ProjectNameSDK->test({
        entity => { $slot->{entity} => { p1 => { id => 'p1', %{ params($slot->{point}) } } } },
        binary => { $slot->{entity} => { p1 => { ('' eq $slot->{slot} ? '$body' : $slot->{slot}) =>
          { data => 'before', type => $read->{point}{response}{media} } } } },
      }, { feature => { binary => { active => $JTRUE } } });
      return ($sdk, handle($sdk, $slot));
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

ok(0 < @CASES, 'this SDK has a binary slot to drive');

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
  my ($fetch, $opts, $sdkopts) = @_;
  return client('http://api.test', $opts, { %{ $sdkopts || {} }, system => { fetch => $fetch } });
}

sub json_reply { reply(200, { 'content-type' => 'application/json' }, $_[0] // '{}') }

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
          my $sdk = eval { via($fetch, { maxBytes => $bad }) };
          unless ($sdk) {
            note("H5: maxBytes $bad is refused by the options validation");
            next;
          }
          my $reader = (handle($sdk, $read))[1]->stream;
          my $n = 0;
          while (defined(my $c = $reader->read)) { $n += length $c }
          is($n, length $FILE, "maxBytes $bad");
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
      undef $h;
      undef $ent;
      ok(!defined $info, 'info is freed with the entity');
    });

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
        requireDigest => $JTRUE }), $read))[1]->bytes })), 'binary_digest_required', 'required');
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

        $r = $resumed->({ 'content-digest' => $part->('sha-256') }, { requireDigest => $JTRUE });
        is(code_of($r->{err}), 'binary_digest_required', 'a digest of the part stood for the file');
        ok(!-e $r->{k}{file}, 'no destination');
        ok($r->{k}{bytes}->() eq $r->{before}, 'the partial as it was');

        $r = $resumed->({ 'content-digest' => $part->('sha-256') });
        ok(!defined $r->{err}, 'saved');
        ok(!(($r->{h}->info // {})->{digest} // {})->{verified}, 'a digest of the part verified the file');

        for my $alg ('sha-256', 'sha-512') {
          $r = $resumed->({ 'repr-digest' => sha($alg, $FULL) }, { requireDigest => $JTRUE });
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
      is_deeply($h->token, $err->{resume}, 'the same token');
      $h->save("$dir/b.bin");
      is_deeply($h->token, $err->{resume}, 'kept by another save');
      $h->save("$dir/a.bin", { resume => $err->{resume} });
      ok(slurp("$dir/a.bin") eq $FULL, 'resumed whole');
      ok(!defined $h->token, 'the token is gone');
      is_deeply(listing($dir), ['a.bin', 'b.bin'], 'nothing else');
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

  # An SDK without a feature makes the base feature for its name.
  my $featured = sub {
    my $f = eval { ProjectNameConfig::make_feature($_[0]) };
    return ref $f && ref($f) !~ /BaseFeature\z/ ? 1 : 0;
  };
  if ($read && has('stream') && $featured->('metrics') && $featured->('audit')) {
    $add->('A6: a stream() is recorded as handed over, with no byte count', sub {
      my (undef, $fetch) = scripted(sub { reply(200, $typed->('content-length' => length $FILE), $FILE) });
      my $sdk = ProjectNameSDK->new({ base => 'http://api.test', system => { fetch => $fetch },
        feature => { binary => { active => $JTRUE }, metrics => { active => $JTRUE },
          audit => { active => $JTRUE } } });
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
        my $opts = { idle => 200 };
        my $reader = (handle(client($BASE, $opts), $read))[1]->stream;
        my $got = 0;
        while (defined(my $c = $reader->read)) {
          $got += length $c;
          Time::HiRes::sleep(0.3);
        }
        is($got, $SIZE, 'a reader that waits');
        my $piped = 0;
        (handle(client($BASE, $opts), $read))[1]->pipe(sub { $piped += length $_[0];
          Time::HiRes::sleep(0.3) });
        is($piped, $SIZE, 'a sink that waits');
        my $unread = (handle(client($BASE, $opts), $read))[1]->stream;
        Time::HiRes::sleep(0.5);
        my $late = 0;
        while (defined(my $c = $unread->read)) { $late += length $c }
        is($late, $SIZE, 'a stream left unread');
      });
    }

    if (Voxgig::Struct::ismap($CONFIG->{feature}) && defined $CONFIG->{feature}{netsim}) {
      $add->('H38: a simulated body fault touches a transfer and nothing else', sub {
        my $json = '{"id":"p1","pad":"' . ('z' x 40) . '"}';
        my (undef, $fetch) = scripted(sub { $_[0] =~ m{/plain}
          ? +{ %{ json_reply($json) }, json => sub { JSON::PP->new->decode($json) } }
          : reply(200, $typed->(), $FILE) });
        my $sdk = ProjectNameSDK->new({ base => 'http://api.test', system => { fetch => $fetch },
          feature => { binary => { active => $JTRUE }, netsim => { active => $JTRUE,
            body => { cut => { after => 10 }, corrupt => { at => 2 } } } } });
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
  ok(0 < @cases, "this SDK has a slot for the $name block");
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
# changes or misstates the file on request.
my $RCTL = File::Temp::tempdir(CLEANUP => 1);
my %RVERSION;

sub rversion {
  my ($v) = @_;
  return $RVERSION{$v} //= pack('C*', map { ($_ * 7 + $v * 31) & 255 } 0 .. $SIZE - 1);
}

sub rplan {
  my (%plan) = @_;
  spew("$RCTL/plan", JSON::PP->new->encode({ cuts => [], weak => 0, norange => 0, lie => 0,
    retagAfter => undef, %plan }));
  spew("$RCTL/gets", '');
  return;
}

sub rgets {
  my $text = slurp("$RCTL/gets");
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
  my $count = 1 + scalar(@{ rgets() });
  print {$log} JSON::PP->new->canonical->encode(\%headers) . "\n";
  close $log;

  my $version = defined $plan->{retagAfter} && $plan->{retagAfter} < $count ? 2 : 1;
  my $body = rversion($version);
  my $tag = ($plan->{weak} ? 'W/' : '') . "\"r$version\"";
  my %h = ('content-type' => $media, etag => $tag, 'accept-ranges' => 'bytes',
    'repr-digest' => sha('sha-256', $body));
  my $status = 200;
  my $part = $body;
  my ($start, $end) = ($headers{range} // '') =~ /\Abytes=(\d+)-(\d*)\z/;
  my $if_range = $headers{'if-range'};
  my $honour = defined $start && !$plan->{norange} && (!defined $if_range || $if_range eq $tag);
  if ($honour || ($plan->{lie} && defined $start)) {
    $end = $SIZE - 1 if '' eq $end;
    $part = substr($body, $start, $end - $start + 1);
    $status = 206;
    $h{'content-range'} = "bytes $start-$end/$SIZE";
  }
  $h{'content-length'} = length $part;
  my $cut = $plan->{cuts}[ $count - 1 ];
  print {$conn} "HTTP/1.1 $status X\r\n" . join('', map { "$_: $h{$_}\r\n" } sort keys %h)
    . "Connection: close\r\n\r\n" . (defined $cut ? substr($part, 0, $cut) : $part);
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
    }, { feature => { binary => { active => $JTRUE, %{ $opts || {} } } } });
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
  note("binary: resume ran $rran case(s), $rfailed failed");
}

kill 'TERM', $PID;
waitpid($PID, 0);

note("binary: ran $ran case(s), $failed failed");

done_testing();
