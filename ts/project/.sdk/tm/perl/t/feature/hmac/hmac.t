# Behavioural tests for the hmac feature: each request the transport sends is
# signed as the API's scheme describes, afresh on every attempt.

use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../../lib";
use Digest::SHA ();
use JSON::PP ();
use MIME::Base64 ();
use Scalar::Util ();
use Cwd ();

use ProjectNameSDK;
require(Cwd::abs_path("$FindBin::Bin/../../runner.pm"));

# The vendor's published example request, and the same request as a POST.
my %VENDOR = (
  id => 'api_0c169931aa624727a6d7202ab1e9d320',
  secret => '6bf6b48e1794489598bbef89aab69948',
  nonce => '42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67',
  now => 1664932648,
  base => 'https://api.payconex.net',
  path => '/api/v4/accounts/220614966801/webhooks/wbh_5249941f13564471b3be9f96a6d532c1',
  header => 'Hmac id="api_0c169931aa624727a6d7202ab1e9d320", '
    . 'nonce="42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67", '
    . 'timestamp="1664932648", '
    . 'response="9c478d98a80468e42c7acdcd070b7a531042725b28752e631d25118099f9460a"',
);

my %POSTED = (
  body => '{"url":"https://example.test/hook","events":["payment.created"]}',
  header => 'Hmac id="api_0c169931aa624727a6d7202ab1e9d320", '
    . 'nonce="42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67", '
    . 'timestamp="1664932648", '
    . 'response="71defdfbb5d3835c147534dd8f8d35cf17980f63d51984e73254b7641d227882"',
);

# The vendor's format as the generator compiles it.
my $VENDOR_FORMAT = {
  header => 'authorization',
  value => ['Hmac id="', 'id', '", nonce="', 'nonce', '", timestamp="', 'timestamp',
    '", response="', 'signature', '"'],
  sign => ['', 'method', ' ', 'path', "\n", 'nonce', "\n", 'timestamp', "\n\n", 'bodyhash', ''],
  digest => 'sha256', decode => 'utf8', output => 'hex',
  body => { digest => 'sha256', output => 'hex' },
  nonce => { bytes => 32, output => 'hex' },
  time => 'unix', path => 'path',
};

my %RFC4231_2 = (
  key => 'Jefe',
  data => 'what do ya want for nothing?',
  sha256 => '5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843',
  sha512 => '164b7a7bfcf819e2e395fbe73b56e0a387bd64222e831fd610270cd7ea2505549758bf75c05a99'
    . '4a6d034f65f8f0e6fdcaeab1a34d4a6b4b636e070a38bce737',
);

my $JSON = JSON::PP->new->canonical->allow_blessed->convert_blessed->allow_unknown;
my $CONFIG = ProjectNameConfig::shared_config();
my ($SCHEME) = grep { 'hmac' eq ($_->{kind} // '') } @{ $CONFIG->{schemes} || [] };
my $NO_SCHEME = $SCHEME ? undef : "this SDK's API declares no hmac scheme";
my $NO_VENDOR = $NO_SCHEME // ($JSON->encode($SCHEME->{hmac}) eq $JSON->encode($VENDOR_FORMAT) ? undef
  : "this SDK's hmac scheme does not sign as the vendor example does");
my $HASHES = $SCHEME && grep { 'bodyhash' eq $_ } @{ $SCHEME->{hmac}{sign} }, @{ $SCHEME->{hmac}{value} };

# Whether the project requires the credential of the set the scheme is sent alone in.
my $REQUIRED = do {
  my ($set) = grep {
    'HASH' eq ref $_ && 'ARRAY' eq ref $_->{scheme} && 1 == @{ $_->{scheme} }
      && $SCHEME && ($SCHEME->{name} // '') eq ($_->{scheme}[0]{name} // '')
  } @{ $CONFIG->{sets} || [] };
  $set && @{ $set->{credential} || [] } ? 1 : 0;
};

sub without {
  my $features = $CONFIG->{feature} || {};
  my ($missing) = grep { !exists $features->{$_} } @_;
  return defined $missing ? "this SDK was generated without the $missing feature" : undef;
}

# A client of the hmac scheme, in test mode unless told otherwise, whose
# transport records what it is sent and answers with the statuses given.
sub client {
  my (%o) = @_;
  my @sent;
  my @statuses = @{ $o{statuses} || [200] };
  my $fetch = sub {
    my ($url, $fetchdef) = @_;
    push @sent, { url => $url, method => $fetchdef->{method},
      headers => { %{ $fetchdef->{headers} || {} } }, body => $fetchdef->{body} };
    my $i = scalar(@sent) < scalar(@statuses) ? scalar(@sent) - 1 : $#statuses;
    return ({ status => $statuses[$i], statusText => '',
      headers => { 'content-type' => 'application/json' },
      json => sub { { id => 'i1' } }, body => '{"id":"i1"}' }, undef);
  };
  my $seam = exists $o{seam} ? $o{seam} : { now => $VENDOR{now}, nonce => $VENDOR{nonce} };
  my $sdk = ProjectNameSDK->new(ProjectNameTestRunner::at_path({
    test => { active => (exists $o{test} ? $o{test} : 1) },
    %{ ProjectNameTestRunner::credential($o{id} // $VENDOR{id}, $o{secret} // $VENDOR{secret}, $SCHEME) },
    base => $VENDOR{base}, path => { prefix => '', suffix => '' },
    auth => { scheme => $SCHEME ? $SCHEME->{name} : undef },
    system => { fetch => $fetch, %$seam },
    feature => unmocked($o{feature} // { hmac => { active => 1 } }),
  }));
  return ($sdk, \@sent);
}

# Test mode answers from the mock unless the test feature is switched off,
# as these clients' own transport must answer.
sub unmocked {
  my ($feature) = @_;
  return $feature unless exists(($CONFIG->{feature} || {})->{test});
  return 'ARRAY' eq ref $feature ? [ @$feature, { name => 'test', active => 0 } ]
    : { test => { active => 0 }, %$feature };
}

# The client signing with the format given in place of its API's.
sub signing_as {
  my ($sdk, $format) = @_;
  $_->{format} = $format for grep { 'hmac' eq $_->{name} } @{ $sdk->{features} };
  return $sdk;
}

sub signed_parts {
  my ($req) = @_;
  return $req->{headers}{authorization} =~ /nonce="([^"]*)", timestamp="([^"]*)", response="([^"]*)"/;
}

# What Digest::SHA signs for a request the transport received, in the vendor's format.
sub verify {
  my ($req, $secret) = @_;
  my ($nonce, $timestamp, $response) = signed_parts($req);
  my ($path) = $req->{url} =~ m{^(?:[a-z]+://[^/]*)?([^?#]*)}i;
  my $signed = "$req->{method} $path\n$nonce\n$timestamp\n\n"
    . Digest::SHA::sha256_hex($req->{body} // '');
  is($response, Digest::SHA::hmac_sha256_hex($signed, $secret // $VENDOR{secret}), 'the signature verifies');
  return $nonce;
}

# The client marking each request a transfer, whose redirects the SDK follows
# itself rather than its transport.
sub sending_as_transfer {
  my ($sdk) = @_;
  my $fetcher = $sdk->{_utility}{fetcher};
  $sdk->{_utility}{fetcher} = sub {
    my ($ctx, $url, $fetchdef) = @_;
    return $fetcher->($ctx, $url, { %$fetchdef, transfer => { slot => '', direction => 'read' } });
  };
  return $sdk;
}

# Local servers in a child process: $listeners of them (one unless told
# otherwise), answering $requests requests between them. A URL among the
# redirects $route returns for their base URLs answers 307 to its location
# (by default /first to /second), anything else 200. $run is handed the base
# URLs; each request seen is returned, in the order the servers saw them.
sub serving {
  my ($requests, $run, $listeners, $route) = @_;
  require IO::Select;
  require IO::Socket::INET;
  require POSIX;
  my @servers = map {
    IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => 0, Listen => 5, ReuseAddr => 1)
      or die "no listener: $!"
  } 1 .. ($listeners // 1);
  my @bases = map { 'http://127.0.0.1:' . $_->sockport } @servers;
  my $redirects = $route ? $route->(@bases) : { "$bases[0]/first" => '/second' };
  pipe(my $seen_r, my $seen_w) or die "no pipe: $!";
  my $pid = fork();
  die "no fork: $!" unless defined $pid;
  if (0 == $pid) {
    close $seen_r;
    $seen_w->autoflush(1);
    my $select = IO::Select->new(@servers);
    my @records;
    for (1 .. $requests) {
      my ($server) = $select->can_read(20) or last;
      my $sock = $server->accept or last;
      my ($method, $path) = split / /, (<$sock> // '');
      my $url = 'http://127.0.0.1:' . $server->sockport . $path;
      my %headers;
      while (defined(my $line = <$sock>)) {
        last if $line =~ /\A\r?\n\z/;
        $headers{ lc $1 } = $2 if $line =~ /\A([^:]+):\s*(.*?)\r?\n\z/;
      }
      my $body = '';
      read($sock, $body, $headers{'content-length'}) if $headers{'content-length'};
      push @records, $JSON->encode({ method => $method, path => $path, url => $url, headers => \%headers,
        body => $body });
      my $reply = '{"id":"i1"}';
      print {$sock} exists $redirects->{$url}
        ? "HTTP/1.1 307 X\r\nLocation: $redirects->{$url}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        : "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: " . length($reply)
          . "\r\nConnection: close\r\n\r\n$reply";
      close $sock;
    }
    # Written once every request is answered: perl's Windows pipe holds 512
    # bytes, and a record written before the answer blocks the child until
    # the parent reads, which it does only when $run returns.
    print {$seen_w} "$_\n" for @records;
    close $seen_w;
    # Windows forks a thread, where _exit ends the whole test process.
    $^O eq 'MSWin32' ? exit(0) : POSIX::_exit(0);
  }
  close $seen_w;
  close $_ for @servers;
  $run->(@bases);
  my @seen = map { $JSON->decode($_) } <$seen_r>;
  waitpid($pid, 0);
  return @seen;
}

sub live_client {
  my ($base) = @_;
  return ProjectNameSDK->new(ProjectNameTestRunner::at_path({
    test => { active => 0 },
    %{ ProjectNameTestRunner::credential($VENDOR{id}, $VENDOR{secret}, $SCHEME) },
    base => $base, path => { prefix => '', suffix => '' },
    auth => { scheme => $SCHEME->{name} },
    feature => { hmac => { active => 1 } },
  }));
}

my @OPS = qw(create list load patch remove update);

# The first operation, of those named, that completes against a plain 200:
# with no arguments, else with every path parameter its points declare. Where
# none does, an error not the SDK's own, or nothing tried, fails the search.
sub usable_op {
  my ($only) = (@_, \@OPS);
  my @failures;
  my ($probe) = client(feature => {});
  my $entities = $CONFIG->{entity} || {};
  my $pkg = ref $probe;
  no strict 'refs';
  my @syms = sort grep { /^[A-Z]/ && defined &{"${pkg}::$_"} } keys %{"${pkg}::"};
  use strict 'refs';
  for my $attr (@syms) {
    my $inst = eval { $probe->$attr() };
    next unless Scalar::Util::blessed($inst) && $inst->can('get_name');
    my $opdefs = ($entities->{ $inst->get_name } || {})->{op} || {};
    for my $op (grep { $opdefs->{$_} } @$only) {
      my %filled;
      for my $point (@{ $opdefs->{$op}{points} || [] }) {
        for my $p (@{ ((($point || {})->{args} || {})->{params}) || [] }) {
          $filled{ $p->{name} } = 'p1' if defined $p->{name} && !ref $p->{name};
        }
      }
      for my $match ({}, \%filled) {
        my ($fresh) = client(feature => {});
        if (!eval { $fresh->$attr()->$op({ %$match }, {}); 1 }) {
          push @failures, $@;
          next;
        }
        return sub { $_[0]->$attr()->$op({ %$match }, {}) };
      }
    }
  }
  my ($broken) = grep { !(Scalar::Util::blessed($_) && $_->isa('ProjectNameError')) } @failures;
  die $broken if defined $broken;
  my @declared = map { my $ops = $_->{op} || {}; grep { $ops->{$_} } @$only } values %$entities;
  die "the search tried none of the operations this SDK declares\n" if @declared && !@failures;
  return undef;
}

subtest 'a GET is signed as the vendor example is' => sub {
  plan skip_all => $NO_VENDOR if $NO_VENDOR;
  my ($sdk, $sent) = client();
  my $res = $sdk->direct({ method => 'GET', path => $VENDOR{path} });
  ok($res->{ok}, 'answered') or diag($res->{err});
  is($sent->[0]{headers}{authorization}, $VENDOR{header});
  is_deeply($sdk->{_hmac}, { signed => 1, refused => 0 });
};

subtest 'a POST hashes its body exactly as sent' => sub {
  plan skip_all => $NO_VENDOR if $NO_VENDOR;
  my ($sdk, $sent) = client();
  my $res = $sdk->direct({ method => 'POST', path => $VENDOR{path}, body => $POSTED{body} });
  ok($res->{ok}, 'answered') or diag($res->{err});
  is($sent->[0]{body}, $POSTED{body});
  is($sent->[0]{headers}{authorization}, $POSTED{header});

  for ([42, '42'], [2.5, '2.5'], [JSON::PP::true, 'true'], [JSON::PP::false, 'false']) {
    my ($body, $text) = @$_;
    my ($sdk, $sent) = client();
    my $res = $sdk->direct({ method => 'POST', path => $VENDOR{path}, body => $body });
    ok($res->{ok}, "$text answered") or diag($res->{err});
    is($sent->[0]{body}, $text);
    is(ref \$sent->[0]{body}, 'SCALAR', "$text is sent as text");
    verify($sent->[0]);
  }
};

subtest 'an untyped body is signed with the type it is sent with' => sub {
  plan skip_all => $NO_SCHEME if $NO_SCHEME;
  my @seen = serving(1, sub {
    my ($base) = @_;
    my $sdk = signing_as(live_client($base), { %$VENDOR_FORMAT,
      sign => ['', 'method', ' ', 'path', "\n", 'contenttype', "\n", 'nonce', "\n", 'timestamp', ''] });
    # The request reaches the signer untyped, whatever this SDK's default headers say.
    my $utility = $sdk->{_utility};
    my $signing = $utility->{fetcher};
    $utility->{fetcher} = sub {
      my ($ctx, $url, $fetchdef) = @_;
      my $headers = $fetchdef->{headers} || {};
      return $signing->($ctx, $url, { %$fetchdef,
        headers => { map { ($_ => $headers->{$_}) } grep { 'content-type' ne lc } keys %$headers } });
    };
    my $res = $sdk->direct({ method => 'POST', path => '/typed', body => $POSTED{body} });
    ok($res->{ok}, 'answered') or diag($res->{err});
  });
  is(scalar(@seen), 1, 'one request');
  my $type = $seen[0]{headers}{'content-type'} // '';
  is($type, 'application/octet-stream', 'the type HTTP::Tiny sends');
  my ($nonce, $timestamp, $response) = signed_parts($seen[0]);
  is($response, Digest::SHA::hmac_sha256_hex("POST /typed\n$type\n$nonce\n$timestamp", $VENDOR{secret}),
    'the type sent is the type signed');
};

subtest 'the signing primitive meets RFC 4231 test case 2' => sub {
  for my $digest (qw(sha256 sha512)) {
    my $mac = ProjectNameHmacFeature::hmac($digest, $RFC4231_2{key}, $RFC4231_2{data});
    is(unpack('H*', $mac), $RFC4231_2{$digest}, $digest);
  }
};

subtest 'a hex key signs as the bytes it spells' => sub {
  plan skip_all => $NO_SCHEME if $NO_SCHEME;
  my @headers;
  for my $case ([$RFC4231_2{key}, 'utf8'], ['4a656665', 'hex']) {
    my ($secret, $decode) = @$case;
    my ($sdk, $sent) = client(secret => $secret);
    signing_as($sdk, { %$VENDOR_FORMAT, decode => $decode });
    my $res = $sdk->direct({ method => 'GET', path => $VENDOR{path} });
    ok($res->{ok}, 'answered') or diag($res->{err});
    is_deeply($sdk->{_hmac}, { signed => 1, refused => 0 }, $decode);
    verify($sent->[0], $RFC4231_2{key});
    push @headers, $sent->[0]{headers}{authorization};
  }
  is($headers[0], $headers[1], 'one signature for both spellings');
};

subtest 'a retry is signed afresh wherever hmac is activated' => sub {
  my $reason = $NO_SCHEME // without('retry');
  plan skip_all => $reason if $reason;
  my $retry = { name => 'retry', active => 1, delay => { min => 1 }, jitter => 0 };
  my $signer = { name => 'hmac', active => 1 };
  for my $feature ([$signer, $retry], [$retry, $signer]) {
    my ($sdk, $sent) = client(feature => $feature, statuses => [503, 200], seam => { now => $VENDOR{now} });
    my $res = $sdk->direct({ method => 'GET', path => $VENDOR{path} });
    ok($res->{ok}, 'answered') or diag($res->{err});
    is(scalar(@$sent), 2, 'two attempts');
    my $header = $SCHEME->{hmac}{header};
    isnt($sent->[0]{headers}{$header}, $sent->[1]{headers}{$header}, 'one signature per attempt');
    isnt(verify($sent->[0]), verify($sent->[1]), 'one nonce per attempt') unless $NO_VENDOR;
    is_deeply($sdk->{_hmac}, { signed => 2, refused => 0 });
  }
};

subtest 'a redirect on the same origin is signed afresh for its own path' => sub {
  plan skip_all => $NO_SCHEME if $NO_SCHEME;
  my $sdk;
  my @seen = serving(2, sub {
    my ($base) = @_;
    $sdk = signing_as(live_client($base), $VENDOR_FORMAT);
    my $res = $sdk->direct({ method => 'GET', path => '/first' });
    ok($res->{ok}, 'answered') or diag($res->{err});
  });
  is_deeply([map { $_->{path} } @seen], ['/first', '/second'], 'both hops sent');
  isnt(verify($seen[0]), verify($seen[1]), 'one nonce per hop');
  is_deeply($sdk->{_hmac}, { signed => 2, refused => 0 });
};

subtest 'a redirect chain that has left its first origin is never signed again' => sub {
  plan skip_all => $NO_SCHEME if $NO_SCHEME;
  my $route = sub {
    my ($home, $away) = @_;
    return { "$home/first" => "$away/second", "$away/second" => '/third', "$away/third" => "$home/fourth" };
  };
  for my $transfer (0, 1) {
    my ($sdk, $home, $away);
    my @seen = serving(4, sub {
      ($home, $away) = @_;
      $sdk = signing_as(live_client($home), $VENDOR_FORMAT);
      sending_as_transfer($sdk) if $transfer;
      my $res = $sdk->direct({ method => 'GET', path => '/first' });
      ok($res->{ok}, 'answered') or diag($res->{err});
    }, 2, $route);
    is_deeply([map { $_->{url} } @seen], ["$home/first", "$away/second", "$away/third", "$home/fourth"],
      'every hop sent, in order');
    verify($seen[0]);
    ok(!exists $_->{headers}{ $VENDOR_FORMAT->{header} }, "unsigned: $_->{url}") for @seen[1 .. $#seen];
    is_deeply($sdk->{_hmac}, { signed => 1, refused => 0 }, 'signed once');
  }
};

subtest 'a retried write keeps its idempotency key and is signed afresh' => sub {
  my $reason = $NO_SCHEME // without('retry', 'idempotency');
  plan skip_all => $reason if $reason;
  my $write = usable_op([qw(create update remove)]);
  plan skip_all => 'no write of this SDK completes against a plain 200' unless $write;
  my ($sdk, $sent) = client(statuses => [503, 200], seam => { now => $VENDOR{now} }, feature => [
    { name => 'idempotency', active => 1 },
    { name => 'retry', active => 1, delay => { min => 1 }, jitter => 0 },
    { name => 'hmac', active => 1 },
  ]);
  $write->($sdk);
  is(scalar(@$sent), 2, 'two attempts');
  my @keys = map { $_->{headers}{'Idempotency-Key'} } @$sent;
  ok(defined $keys[0] && !ref $keys[0] && $keys[0] eq ($keys[1] // ''), 'one key for both');
  my $header = $SCHEME->{hmac}{header};
  isnt($sent->[0]{headers}{$header}, $sent->[1]{headers}{$header}, 'one signature per attempt');
};

subtest 'a response served from the cache is never signed' => sub {
  my $reason = $NO_SCHEME // without('cache');
  plan skip_all => $reason if $reason;
  my ($sdk, $sent) = client(feature => [{ name => 'cache', active => 1, ttl => 10000 },
    { name => 'hmac', active => 1 }]);
  $sdk->direct({ method => 'GET', path => $VENDOR{path} });
  $sdk->direct({ method => 'GET', path => $VENDOR{path} });
  is(scalar(@$sent), 1, 'one request');
  is_deeply($sdk->{_hmac}, { signed => 1, refused => 0 });
};

subtest 'a stream body is refused, naming it, before it is sent' => sub {
  plan skip_all => $NO_SCHEME if $NO_SCHEME;
  plan skip_all => "this SDK's hmac scheme does not hash the body" unless $HASHES;
  my ($sdk, $sent) = client();
  open(my $stream, '<', \"\x01\x02\x03") or die;
  my $res = $sdk->direct({ method => 'POST', path => $VENDOR{path}, body => $stream });
  ok(!$res->{ok}, 'refused');
  is($res->{err}->code, 'hmac_body');
  like("$res->{err}", qr/a stream body/);
  is(scalar(@$sent), 0, 'nothing sent');
  is_deeply($sdk->{_hmac}, { signed => 0, refused => 1 });

  # A body planned from sources reaches the transport as a reader.
  ($sdk, $sent) = client();
  $res = $sdk->direct({ method => 'POST', path => $VENDOR{path},
    body => ProjectNameBodyPlan->new([ ProjectNameBinary->bytes("\x01\x02\x03") ]) });
  ok(!$res->{ok}, 'a planned body is refused');
  is($res->{err}->code, 'hmac_body');
  like("$res->{err}", qr/a stream body/);
  is(scalar(@$sent), 0, 'nothing sent');
  is_deeply($sdk->{_hmac}, { signed => 0, refused => 1 });
};

subtest 'the time and nonce options are read in test mode only' => sub {
  plan skip_all => $NO_SCHEME if $NO_SCHEME;
  my ($first, $first_sent) = client();
  my ($second, $second_sent) = client();
  $first->direct({ method => 'GET', path => $VENDOR{path} });
  $second->direct({ method => 'GET', path => $VENDOR{path} });
  my $header = $SCHEME->{hmac}{header};
  is($first_sent->[0]{headers}{$header}, $second_sent->[0]{headers}{$header});

  my ($live, $live_sent) = client(test => 0);
  $live->direct({ method => 'GET', path => $VENDOR{path} });
  isnt($live_sent->[0]{headers}{$header}, $first_sent->[0]{headers}{$header});
  unlike($live_sent->[0]{headers}{$header}, qr/\Q$VENDOR{nonce}\E/);
};

subtest 'a test client without its credentials is sent unsigned' => sub {
  plan skip_all => $NO_SCHEME if $NO_SCHEME;
  my ($sdk, $sent) = client(id => '', secret => '');
  ok($sdk->direct({ method => 'GET', path => $VENDOR{path} })->{ok}, 'answered');
  ok(!exists $sent->[0]{headers}{ $SCHEME->{hmac}{header} }, 'unsigned');
  is_deeply($sdk->{_hmac}, { signed => 0, refused => 0 });
};

# Switched off by name: an empty map keeps a model default that turns it on.
# Where the project requires the credential the client is refused; else it
# sends the request unsigned, and the refusal names the feature.
subtest 'a live client of the scheme without the feature is refused only where its credential is required' => sub {
  plan skip_all => $NO_SCHEME if $NO_SCHEME;
  if ($REQUIRED) {
    my $built = eval { client(test => 0, feature => { hmac => { active => 0 } }); 1 };
    ok(!$built, 'refused');
    like("$@", qr/hmac_inactive|signs every request/);
    return;
  }
  my ($sdk, $sent) = client(test => 0, feature => { hmac => { active => 0 } }, statuses => [401]);
  my $utility = $sdk->get_utility;
  my $point = { parts => [], args => { params => [] }, params => [], alias => {}, transform => {} };
  my $ctx = $utility->{make_context}->({ opname => 'list', point => $point }, $sdk->get_root_ctx);
  for my $step (qw(make_spec make_request make_response)) {
    my (undef, $err) = $utility->{$step}->($ctx);
    die $err if defined $err;
  }
  is(scalar(@$sent), 1, 'one request');
  ok(!exists $sent->[0]{headers}{ $SCHEME->{hmac}{header} }, 'unsigned');
  is($ctx->{result}{status}, 401, 'answered 401');
  my $err = $ctx->{result}{err};
  like(defined $err ? "$err" : '', qr/: the hmac feature is not active$/, 'the refusal names the feature');
  print STDERR "hmac: a client without the feature constructed and its 401 named the feature\n";
};

subtest 'neither a credential nor a signature reaches a diagnostic' => sub {
  plan skip_all => $NO_SCHEME if $NO_SCHEME;
  my %canary = (id => 'CANARY-ID-r4t7y1u3i9', secret => 'CANARY-SECRET-o2p5a8s1d4');
  my @forms = map {
    my $v = $_;
    (my $pct = $v) =~ s/([^A-Za-z0-9\-_.!~*'()])/sprintf('%%%02X', ord($1))/ge;
    ($v, MIME::Base64::encode_base64($v, ''), $pct)
  } values %canary;
  my @records;
  my $sink = sub { push @records, $_[0] };

  my %feature = (hmac => { active => 1 });
  $feature{log} = { active => 1, logger => $sink } unless without('log');
  $feature{debug} = { active => 1, trace => 1, sink => $sink } unless without('debug');
  $feature{audit} = { active => 1, sink => $sink } unless without('audit');
  $feature{telemetry} = { active => 1, exporter => $sink } unless without('telemetry');

  # Each call is answered once with success and once with a failure.
  my $op = usable_op();
  my ($sdk, $sent) = client(id => $canary{id}, secret => $canary{secret},
    feature => \%feature, statuses => [200, 401, 200, 401]);
  my @results;
  for my $call ($op ? ($op, $op) : ()) {
    my $out = eval { $call->($sdk) };
    push @results, $@ ? $@ : $out;
  }
  for my $body (undef, $POSTED{body}) {
    my $res = $sdk->direct({ method => defined $body ? 'POST' : 'GET', path => $VENDOR{path},
      body => $body });
    push @results, $res, $res->{err};
  }
  print STDERR 'hmac: swept ', ($op ? 2 : 0), " operation call(s), 2 direct call(s)\n";

  my $header = $SCHEME->{hmac}{header};
  ok(@$sent && !grep({ !defined $_->{headers}{$header} } @$sent), 'every request signed');
  ok(scalar(@records), 'the diagnostics recorded the calls they are swept for')
    if $op && 1 < keys %feature;

  my $swept = join(' ', map { defined $_ ? "$_" : '' } @records, @results)
    . ' ' . $JSON->encode([\@records, \@results]);
  for my $value (@forms, map { $_->{headers}{$header} } @$sent) {
    unlike($swept, qr/\Q$value\E/, "not emitted: $value");
  }
};

done_testing;
