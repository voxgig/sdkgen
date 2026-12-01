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

    $add->('a source that breaks mid-send fails with its own error', sub {
      my ($base) = @_;
      my $sdk = client($base, { idle => 5000, connect => 5000 });
      my (undef, $h) = handle($sdk, $slot);
      my $sent = 0;
      my $src = $sdk->binary->stream(sub {
        die "the source broke mid-send\n" if $sent++;
        return 'x' x 65536;
      });
      like("" . refused(sub { $h->put($src) }), qr/the source broke mid-send/, 'its own error');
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

kill 'TERM', $PID;
waitpid($PID, 0);

note("binary: ran $ran case(s), $failed failed");

done_testing();
