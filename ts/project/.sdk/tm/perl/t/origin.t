#!perl
# ProjectName SDK origin test
#
# The API's origins are the client's base, the servers a point declares, for
# that point, and the origins a link declares, for that link. A request to any
# other origin is built bare and sent bare. Two listeners record every request
# they are sent; 127.0.0.1 and localhost differ as hosts, so as origins.

use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Cwd ();
use File::Temp ();
use IO::Select ();
use IO::Socket::INET ();
use JSON::PP ();
use POSIX ();
use Scalar::Util ();
use Tie::Hash ();

use ProjectNameSDK;
require(Cwd::abs_path("$FindBin::Bin/runner.pm"));

my $KEY = 'APIKEY-canary-k4f8w2';
my $BEARER = 'BEARER-canary-b7d2x5';
my $REFRESH = 'REFRESH-canary-r3n6y8';
my $BOUGHT = 'BOUGHT-canary-t9q1z4';
my $OPT = 'OPTION-canary-o5h3j7';
my $COOKIE = 'COOKIE-canary-c2m8l6';
my $HSECRET = 'HMAC-secret-s6v4p9';
my $STATED = 'STATED-canary-l1k5m3';

my @CREDENTIAL_NAMES = qw(authorization cookie x-api-key x-hmac);
my $CHANGED = 'a request to another origin had its headers changed after it was built: ';
my $UNREAD = 'a request to another origin carries headers that cannot be read';

my $HMAC_SCHEME = {
  name => 'hmac', kind => 'hmac', credential => ['apikey', 'secret'],
  hmac => {
    header => 'x-hmac',
    value => ['Hmac id="', 'id', '", nonce="', 'nonce', '", timestamp="', 'timestamp',
      '", response="', 'signature', '"'],
    sign => ['', 'method', ' ', 'path', "\n", 'nonce', "\n", 'timestamp', "\n\n", 'bodyhash', ''],
    digest => 'sha256', decode => 'utf8', output => 'hex',
    body => { digest => 'sha256', output => 'hex' },
    nonce => { bytes => 32, output => 'hex' },
    time => 'unix', path => 'path',
  },
};

my $CONFIG = ProjectNameConfig::shared_config();
my $JSON = JSON::PP->new->canonical->ascii;
my $RAN = 0;

# A case that cannot run says why, so a run that skips everything cannot pass unseen.
sub skipped {
  my ($why) = @_;
  plan skip_all => $why if defined $why;
  $RAN++;
  return;
}

sub without {
  my ($name) = @_;
  return exists(($CONFIG->{feature} || {})->{$name}) ? undef
    : "this SDK was generated without the $name feature";
}


# Both listeners in a child process, which records each request in a file
# before it answers: a request of the test's own is answered only once every
# request before it is recorded.
my $PARENT = $$;
my (%BASES, $CHILD, $LOGPATH, $APIPORT);
my $READ = 0;
my (@ARRIVALS, @SIGNATURES);

sub request_of {
  my ($sock) = @_;
  my ($method, $full) = split / /, (<$sock> // '');
  my %headers;
  while (defined(my $line = <$sock>)) {
    last if $line =~ /\A\r?\n\z/;
    my ($name, $value) = $line =~ /\A([^:]+):\s*(.*?)\s*\z/s or next;
    $name = lc $name;
    $headers{$name} = exists $headers{$name} ? "$headers{$name}, $value" : $value;
  }
  my $body = '';
  if (($headers{'transfer-encoding'} // '') =~ /chunked/i) {
    while (defined(my $head = <$sock>)) {
      my $size = $head =~ /\A\s*([0-9A-Fa-f]+)/ ? hex $1 : 0;
      if (0 == $size) {
        while (defined(my $line = <$sock>)) { last if $line =~ /\A\r?\n\z/ }
        last;
      }
      read($sock, my $chunk, $size);
      $body .= $chunk;
      my $crlf = <$sock>;
    }
  }
  elsif (my $length = $headers{'content-length'}) {
    read($sock, $body, $length);
  }
  return ($method // '', $full // '', \%headers, $body);
}

sub route {
  my ($where, $full, $headers) = @_;
  my ($path) = $full =~ /\A([^?]*)/;
  my %json = ('content-type' => 'application/json');
  if ('api' eq $where) {
    return (200, \%json, $JSON->encode({ access_token => $BOUGHT })) if '/token' eq $path;
    if ('/guarded' eq $path) {
      my $held = grep { 0 <= index($_, $BOUGHT) } $full, values %$headers;
      return $held ? (200, \%json, '{"ok":true}') : (403, \%json, '{}');
    }
    return (307, { location => "$BASES{declared}/landed" }, '') if '/up' eq $path;
    return (307, { location => "$BASES{otherhost}/landed" }, '') if '/up-other' eq $path;
    return (200, \%json, '{"ok":true}');
  }
  return (403, \%json, '{}') if '/denied' eq $path;
  return (401, \%json, '{}') if '/unauthorized' eq $path;
  return (302, { location => "$BASES{otherhost}/landed" }, '') if '/hop' eq $path;
  return (302, { location => '/landed' }, '') if '/hop-same' eq $path;
  return (200, { %json, 'x-cost' => '5' }, '{"id":"landed","title":"Landed"}');
}

sub serve {
  my ($api, $other) = @_;
  $SIG{PIPE} = 'IGNORE';
  open my $log, '>>', $LOGPATH or return;
  $log->autoflush(1);
  my $select = IO::Select->new($api, $other);
  SERVE: while (my @ready = $select->can_read(120)) {
    for my $srv (@ready) {
      my $sock = $srv->accept or next;
      my $where = $srv == $api ? 'api' : 'other';
      my ($method, $full, $headers, $body) = request_of($sock);
      print {$log} $JSON->encode({ where => $where, origin => 'http://' . ($headers->{host} // ''),
        method => $method, url => $full, headers => $headers, body => $body }), "\n";
      if ('/stop' eq $full) {
        close $sock;
        last SERVE;
      }
      my ($status, $out, $text) = route($where, $full, $headers);
      $text = '' if 'HEAD' eq $method;
      my %answer = (%$out, 'content-length' => length($text), connection => 'close');
      print {$sock} "HTTP/1.1 $status X\r\n", (map { "$_: $answer{$_}\r\n" } sort keys %answer),
        "\r\n", $text;
      close $sock;
    }
  }
  close $log;
  return;
}

sub listeners {
  return \%BASES if defined $CHILD;
  my @listen = (LocalAddr => '127.0.0.1', LocalPort => 0, Listen => 16, ReuseAddr => 1);
  my $api = IO::Socket::INET->new(@listen) or die "no listener: $!";
  my $other = IO::Socket::INET->new(@listen) or die "no listener: $!";
  $APIPORT = $api->sockport;
  %BASES = (api => "http://127.0.0.1:$APIPORT", declared => 'http://127.0.0.1:' . $other->sockport,
    otherhost => 'http://localhost:' . $other->sockport);
  (my $fh, $LOGPATH) = File::Temp::tempfile('sdkoriginXXXXXX', TMPDIR => 1);
  close $fh;
  my $pid = fork();
  die "no fork: $!" unless defined $pid;
  if (0 == $pid) {
    serve($api, $other);
    # Windows forks a thread, where _exit ends the whole test process.
    $^O eq 'MSWin32' ? exit(0) : POSIX::_exit(0);
  }
  close $_ for $api, $other;
  $CHILD = $pid;
  return \%BASES;
}

# A request of the test's own, outside the SDK, to the API's listener.
sub knock {
  my ($path) = @_;
  my $sock = IO::Socket::INET->new(PeerAddr => '127.0.0.1', PeerPort => $APIPORT, Timeout => 20)
    or die "no listener: $!";
  print {$sock} "GET $path HTTP/1.0\r\nHost: test\r\n\r\n";
  local $/;
  my $answer = <$sock>;
  close $sock;
  return;
}

# Every request the listeners have recorded, up to a request of the test's own.
sub sync {
  listeners();
  knock('/sync');
  open my $in, '<', $LOGPATH or die "no record: $!";
  seek $in, $READ, 0;
  while (defined(my $line = <$in>)) {
    my $arrival = $JSON->decode($line);
    next if '/sync' eq $arrival->{url};
    push @SIGNATURES, $arrival->{headers}{'x-hmac'}
      if 'api' eq $arrival->{where} && defined $arrival->{headers}{'x-hmac'};
    push @ARRIVALS, $arrival;
  }
  $READ = tell $in;
  close $in;
  return;
}

sub clear {
  sync();
  @ARRIVALS = ();
  return;
}

sub at {
  my ($where) = @_;
  sync();
  return grep { $where eq $_->{where} } @ARRIVALS;
}

sub count {
  my @at = at($_[0]);
  return scalar @at;
}

sub path_of {
  my ($arrival) = @_;
  return ($arrival->{url} =~ /\A([^?]*)/)[0];
}

sub tokens {
  return scalar grep { '/token' eq path_of($_) } at('api');
}

# Every canary a request to another origin must not carry, wherever it hides.
sub leaked {
  my ($arrival) = @_;
  my $headers = $arrival->{headers};
  my $text = join "\n", $arrival->{url}, $arrival->{body}, map { "$_: $headers->{$_}" } sort keys %$headers;
  return ((grep { 0 <= index($text, $_) } $KEY, $BEARER, $REFRESH, $BOUGHT, $OPT, $COOKIE, $HSECRET,
    @SIGNATURES), (grep { exists $headers->{$_} } @CREDENTIAL_NAMES));
}


# A client as its constructor leaves it, signing with an hmac scheme of the
# test's own, its features' wrappers made again over the base transport, or
# over send where one is given. Features are named in the order they wrap.
sub stack {
  my ($features, %o) = @_;
  my $bases = listeners();
  my %fmap;
  for my $entry (@$features) {
    my ($name, $fopts) = @$entry;
    my $why = without($name);
    return (undef, $why) if defined $why;
    $fmap{$name} = { active => 1, %{ $fopts || {} } };
  }
  my $client = ProjectNameSDK->new(ProjectNameTestRunner::at_path({
    base => $bases->{api}, apikey => $KEY, secret => $HSECRET,
    headers => { 'x-opt' => $OPT, cookie => "sid=$COOKIE" },
    auth => { prefix => 'Bearer' }, feature => \%fmap,
    %{ $o{over} || {} },
  }));
  my $utility = $client->get_utility;
  $utility->{fetcher} = $o{send} // $ProjectNameUtilities::REGISTRY{fetcher};
  my $root = $client->get_root_ctx;
  my @table = @{ $root->{optable} };
  $table[ $ProjectNameOption::DERIVED{scheme}{slot} ] = $HMAC_SCHEME;
  my $rootctx = $utility->{make_context}->({ client => $client, utility => $utility, optable => \@table },
    $root);
  for my $entry (@$features) {
    $_->init($rootctx, $fmap{ $entry->[0] }) for grep { $entry->[0] eq $_->get_name } @{ $client->{features} };
  }
  $utility->{fetcher} = $o{wrap}->($utility->{fetcher}) if $o{wrap};
  return ({ client => $client, utility => $utility, rootctx => $rootctx }, undef);
}

sub ctx {
  my ($s, $point) = @_;
  return $s->{utility}{make_context}->({ point => $point }, $s->{rootctx});
}

sub signed_count {
  my ($s) = @_;
  return ($s->{client}{_hmac} || {})->{signed};
}

# What the pipeline gives an API request before the transport.
sub api_headers {
  return { authorization => "Bearer $BEARER", 'x-api-key' => $KEY, 'x-opt' => $OPT,
    cookie => "sid=$COOKIE" };
}

sub stated_headers {
  return { 'content-type' => 'application/octet-stream', range => 'bytes=0-9' };
}

sub declaring {
  my ($server) = @_;
  return { servers => [{ url => "$server/api/2.0" }] };
}

sub bare {
  my ($s, $path, $spec, $point) = @_;
  return ProjectNameUtilities::bare_request(ctx($s, $point), listeners()->{declared} . $path, $spec);
}

sub fetch {
  my ($s, $path, $point) = @_;
  return $s->{utility}{fetcher}->(ctx($s, $point), listeners()->{api} . $path,
    { method => 'GET', headers => api_headers() });
}

sub answered {
  my ($label, $res, $err, $status) = @_;
  ok(!defined $err, "$label: answered") or diag("$err");
  is(ref $res eq 'HASH' ? $res->{status} : undef, $status, "$label: status");
  return;
}

sub refused {
  my ($label, $err, $msg, @values) = @_;
  ok(Scalar::Util::blessed($err) && $err->isa('ProjectNameError'), "$label: refused") or return;
  is($err->{code}, 'binary_link_refused', "$label: $err->{msg}");
  is($err->{msg}, $msg, $label);
  ok(-1 == index($err->{msg}, $_), "$label: names no value") for @values;
  return;
}

# A test-only wrapper that hands the transport other headers.
sub headed {
  my ($change) = @_;
  return sub {
    my ($inner) = @_;
    return sub {
      my ($fctx, $url, $fetchdef) = @_;
      return $inner->($fctx, $url, { %$fetchdef, headers => $change->($fetchdef->{headers}, $fetchdef) });
    };
  };
}

sub tied_with {
  my ($class, %entries) = @_;
  tie my %headers, $class;
  %headers = %entries;
  return \%headers;
}


# Answers a lookup of a name its keys never yield.
package ProjectNameOriginTestLookup;
our @ISA = ('Tie::StdHash');
sub FETCH { 'authorization' eq $_[1] ? "Bearer $BEARER" : $_[0]->SUPER::FETCH($_[1]) }

package ProjectNameOriginTestBroken;
our @ISA = ('Tie::StdHash');
sub FIRSTKEY { die "Bearer $BEARER\n" }

package main;


my @WRAPPERS = (
  ['adds', sub { +{ %{ $_[0] }, 'x-added' => 'added-value' } }, 'x-added'],
  ['adds, spelled otherwise', sub { +{ %{ $_[0] }, 'X-Added' => 'added-value' } }, 'x-added'],
  ['adds in place', sub { $_[0]{'x-added'} = 'added-value'; $_[0] }, 'x-added'],
  ['changes', sub { +{ %{ $_[0] }, range => 'bytes=0-99999' } }, 'range'],
  ['changes, spelled otherwise', sub { +{ %{ $_[0] }, Range => 'bytes=0-99999' } }, 'range'],
  ['changes, as a number', sub { +{ %{ $_[0] }, range => 99999 } }, 'range'],
  ['removes', sub { my %h = %{ $_[0] }; delete $h{'content-type'}; \%h }, 'content-type'],
);

# The transport reads any hash: its keys, and the value each one fetches.
my @CARRIERS = (
  ['a blessed hash', sub { bless { %{ $_[0] }, authorization => "Bearer $BEARER" }, 'ProjectNameOriginTest' }],
  ['a tied hash', sub { tied_with('Tie::StdHash', %{ $_[0] }, authorization => "Bearer $BEARER") }],
);

my @UNREADABLE = (
  ['a string', sub { "authorization: Bearer $BEARER" }],
  ['a list of pairs', sub { ['authorization', "Bearer $BEARER"] }],
  ['code', sub { sub { "Bearer $BEARER" } }],
  ['a hash whose keys fail', sub { tied_with('ProjectNameOriginTestBroken', %{ $_[0] }) }],
);

my @STREAMS = (
  ['a handle on a string', sub { open my $fh, '<', \'STREAMED-BYTES' or die; $fh }],
  ['a pipe', sub {
    pipe(my $reader, my $writer) or die "no pipe: $!";
    print {$writer} 'STREAMED-BYTES';
    close $writer;
    $reader;
  }],
  ['a body read as it is sent', sub { ProjectNameBodyPlan->new(['STREAMED-', 'BYTES'])->open($_[0]) }],
);

my @FEATURES = (
  ['cache'],
  ['cost', { header => 'x-cost' }],
  ['hmac'],
  ['netsim'],
  ['proxy', { url => 'http://proxy.example.test:3128' }],
  ['ratelimit', { rate => 100 }],
  ['retry'],
  ['secrets', { exchange => { active => 1, statuses => [401, 403] } }],
  ['timeout', { ms => 5000 }],
);

sub signed {
  return (undef, "this SDK's config declares no auth, so its secrets feature buys no token")
    unless defined ProjectNameTestRunner::at_home($CONFIG->{options} || {})->{auth};
  return stack([['hmac'], ['secrets', { exchange => { active => 1,
    url => listeners()->{api} . '/token', statuses => [403], refresh => $REFRESH } }]]);
}


subtest 'names the base\'s origin, and no other' => sub {
  my ($s) = stack([], over => { base => 'https://api.example.test/v1' });
  skipped();
  clear();
  my $c = ctx($s);
  for my $url ('https://api.example.test/v2/x', 'https://API.example.test',
    'https://api.example.test:443/x', 'HTTPS://api.example.test/v1/a?b=c#d',
    'https://user:pw@api.example.test/x') {
    ok(ProjectNameUtilities::api_origin($c, $url), $url);
  }
  for my $url ('http://api.example.test/v1/x', 'https://api.example.test:8443/v1/x',
    'https://upload.example.test/v1/x', 'https://example.test/v1',
    'https://api.example.test.evil.test/v1', 'https://user:pw@api.example.test.evil.test/',
    'https://api.example.test\\@evil.test/', '//api.example.test/x', '/v1/x', 'v1/x', '',
    'not a url', 'file:///etc/passwd', 'http://[::1', 'https://api.example.test:99999/x',
    'https://api.example.test:x/', 42, [], undef) {
    ok(!ProjectNameUtilities::api_origin($c, $url), defined $url ? "$url" : 'undef');
  }
};

subtest 'names a server the point declares, for that point' => sub {
  my ($s) = stack([], over => { base => 'https://api.example.test' });
  skipped();
  my $point = { servers => [{ url => 'https://upload.example.test/api/2.0' },
    { url => 'https://{region}.example.test' }] };
  ok(ProjectNameUtilities::api_origin(ctx($s, $point), 'https://upload.example.test/x'));
  ok(!ProjectNameUtilities::api_origin(ctx($s, {}), 'https://upload.example.test/x'));
  ok(!ProjectNameUtilities::api_origin(ctx($s), 'https://upload.example.test/x'));
  ok(!ProjectNameUtilities::api_origin(ctx($s, $point), 'http://upload.example.test/x'));
  ok(!ProjectNameUtilities::api_origin(ctx($s, $point), 'https://{region}.example.test/x'));
};

subtest 'names an origin the link declares, for that link' => sub {
  my ($s) = stack([], over => { base => 'https://api.example.test' });
  skipped();
  my $c = ctx($s);
  my $link = { origins => ['https://files.example.test'] };
  ok(ProjectNameUtilities::api_origin($c, 'https://files.example.test/f/1', $link));
  ok(!ProjectNameUtilities::api_origin($c, 'https://files.example.test/f/1'));
  ok(!ProjectNameUtilities::api_origin($c, 'https://files.example.test/f/1', { origins => [] }));
  ok(!ProjectNameUtilities::api_origin($c, 'https://files.example.test:444/f/1', $link));
};

subtest 'names nothing without a base' => sub {
  my ($s) = stack([], over => { base => '' });
  skipped();
  ok(!ProjectNameUtilities::api_origin(ctx($s), listeners()->{api} . '/x'));
  ok(!ProjectNameUtilities::api_origin(ctx($s, { servers => [{ url => '/relative' }] }),
    listeners()->{api} . '/x'));
};

subtest 'signs and buys for the API itself' => sub {
  my ($s, $why) = signed();
  skipped($why);
  clear();
  my ($res, $err) = fetch($s, '/guarded');
  answered('guarded', $res, $err, 200);
  is(tokens(), 1);
  my @guarded = grep { '/guarded' eq path_of($_) } at('api');
  is(scalar @guarded, 2);
  ok(0 <= index(join(' ', $guarded[1]{url}, values %{ $guarded[1]{headers} }), $BOUGHT),
    'the second carries the bought token');
  for my $arrival (@guarded) {
    ok('' ne ($arrival->{headers}{'x-hmac'} // ''), 'the API was sent a signature');
    is($arrival->{headers}{'x-opt'}, $OPT);
  }
};

subtest 'sends another origin nothing of the client\'s' => sub {
  my ($s, $why) = signed();
  skipped($why);
  clear();
  fetch($s, '/guarded');
  is(tokens(), 1);
  my $signed = signed_count($s);
  clear();
  for my $call (['GET', '/denied', 403], ['PUT', '/denied', 403], ['GET', '/unauthorized', 401],
    ['HEAD', '/landed', 200]) {
    my ($method, $path, $status) = @$call;
    my $spec = { method => $method, headers => stated_headers() };
    $spec->{body} = 'BYTES' if 'PUT' eq $method;
    answered("$method $path", bare($s, $path, $spec), $status);
  }
  is(tokens(), 0, 'a refusal from another origin bought no token');
  is(signed_count($s), $signed, 'no request to another origin was signed');
  is(count('api'), 0);
  my @other = at('other');
  is(scalar @other, 4);
  for my $arrival (@other) {
    is_deeply([leaked($arrival)], [], "$arrival->{method} $arrival->{url}");
    is($arrival->{headers}{range}, 'bytes=0-9');
    is($arrival->{headers}{'content-type'}, 'application/octet-stream');
    isnt($arrival->{headers}{'user-agent'}, 'PROJECTUSERAGENT');
  }
};

subtest 'sends a credential the link states, and masks it from then on' => sub {
  my ($s, $why) = stack([['hmac']]);
  skipped($why);
  clear();
  my $c = ctx($s);
  ok(!$s->{utility}{clean_secret}->($c, 'x-note', "Token $STATED"), 'not a secret before');
  answered('stated', ProjectNameUtilities::bare_request($c, listeners()->{declared} . '/landed', {
    method => 'GET', headers => { authorization => "Token $STATED", 'x-amz-meta-note' => 'kept' } }), 200);
  my @other = at('other');
  is(scalar @other, 1);
  is($other[0]{headers}{authorization}, "Token $STATED");
  is($other[0]{headers}{'x-amz-meta-note'}, 'kept');
  ok(!exists $other[0]{headers}{'x-hmac'}, 'not signed');
  ok($s->{utility}{clean_secret}->($c, 'x-note', "Token $STATED"), 'a secret from then on');
  my $cleaned = $JSON->encode($s->{utility}{clean}->($c, { note => "the token is $STATED" }));
  ok(-1 == index($cleaned, $STATED), 'masked');
};

subtest 'follows another origin\'s redirects bare, and drops the stated credential leaving it' => sub {
  my ($s, $why) = stack([['hmac']]);
  skipped($why);
  clear();
  my $signed = signed_count($s);
  for my $path ('/hop-same', '/hop') {
    answered($path, bare($s, $path, { method => 'GET', headers => { authorization => "Token $STATED" } }), 200);
  }
  is(signed_count($s), $signed);
  my $bases = listeners();
  my @other = at('other');
  is_deeply([map { "$_->{origin}$_->{url} " . ($_->{headers}{authorization} // '-') } @other], [
    "$bases->{declared}/hop-same Token $STATED",
    "$bases->{declared}/landed Token $STATED",
    "$bases->{declared}/hop Token $STATED",
    "$bases->{otherhost}/landed -",
  ]);
  ok(!exists $_->{headers}{'x-hmac'}, "$_->{url}: not signed") for @other;
};

for my $under (['alone', []], ['under hmac', [['hmac']]]) {
  for my $wrapper (@WRAPPERS) {
    my ($label, $change, $name) = @$wrapper;
    subtest "refuses a bare request a wrapper $label, $under->[0]" => sub {
      my ($s, $why) = stack($under->[1], wrap => headed($change));
      skipped($why);
      clear();
      for my $method (qw(GET HEAD PUT)) {
        my $spec = { method => $method, headers => stated_headers() };
        $spec->{body} = 'BYTES' if 'PUT' eq $method;
        my (undef, $err) = bare($s, '/landed', $spec);
        refused("$label $method", $err, $CHANGED . $name, 'added-value', '99999');
      }
      is(count('other'), 0, "$label: no refused request was sent");
      answered("$label: an API request", fetch($s, '/ok'), 200);
      is(count('api'), 1);
    };
  }
}

subtest 'refuses a wrapper that edits the record a bare request was built with' => sub {
  my ($s) = stack([], wrap => headed(sub {
    my ($headers, $fetchdef) = @_;
    $fetchdef->{bare}{authorization} = "Bearer $BEARER" if ProjectNameUtilities::is_bare($fetchdef);
    return { %$headers, authorization => "Bearer $BEARER" };
  }));
  skipped();
  clear();
  ok(!eval { bare($s, '/landed', { method => 'GET', headers => stated_headers() }); 1 },
    'the record cannot be edited');
  like($@, qr/disallowed key 'authorization'/);
  is(count('other'), 0, 'nothing was sent');
};

for my $carrier (@CARRIERS) {
  my ($label, $carry) = @$carrier;
  subtest "refuses a credential added in $label" => sub {
    my ($s, $why) = stack([], wrap => headed($carry));
    skipped($why);
    clear();
    my (undef, $err) = bare($s, '/landed', { method => 'GET', headers => stated_headers() });
    refused($label, $err, $CHANGED . 'authorization', $BEARER);
    is(count('other'), 0, 'no refused request was sent');
  };
}

subtest 'sends the record, not a name only a lookup answers' => sub {
  my ($s) = stack([], wrap => headed(sub { tied_with('ProjectNameOriginTestLookup', %{ $_[0] }) }));
  skipped();
  clear();
  answered('lookup', bare($s, '/landed', { method => 'GET', headers => stated_headers() }), 200);
  my @other = at('other');
  is(scalar @other, 1);
  is_deeply([leaked($other[0])], []);
};

subtest 'sends the record, not a value the transport skips' => sub {
  my ($s) = stack([], wrap => headed(sub { +{ %{ $_[0] }, authorization => ["Bearer $BEARER"] } }));
  skipped();
  clear();
  answered('skipped value', bare($s, '/landed', { method => 'GET', headers => stated_headers() }), 200);
  my @other = at('other');
  is(scalar @other, 1);
  is_deeply([leaked($other[0])], []);
};

for my $unreadable (@UNREADABLE) {
  my ($label, $carry) = @$unreadable;
  subtest "refuses headers that cannot be read: $label" => sub {
    my ($s, $why) = stack([], wrap => headed($carry));
    skipped($why);
    clear();
    my (undef, $err) = bare($s, '/landed', { method => 'GET', headers => stated_headers() });
    refused($label, $err, $UNREAD, $BEARER);
    is(count('other'), 0, 'no refused request was sent');
  };
}

for my $stream (@STREAMS) {
  my ($label, $body) = @$stream;
  subtest "sends a stream body bare: $label" => sub {
    my ($s, $why) = stack([]);
    skipped($why);
    clear();
    my $c = ctx($s);
    answered($label, ProjectNameUtilities::bare_request($c, listeners()->{declared} . '/landed', {
      method => 'PUT', headers => { 'content-type' => 'application/octet-stream' }, body => $body->($c) }),
      200);
    my @other = at('other');
    is(scalar @other, 1);
    is($other[0]{body}, 'STREAMED-BYTES');
  };
}

for my $entry (@FEATURES) {
  my ($name, $fopts) = @$entry;
  subtest "passes a bare request through $name" => sub {
    my @sent;
    my $recorder = sub {
      my ($fctx, $url, $fetchdef) = @_;
      push @sent, $fetchdef;
      return ({ status => 403, statusText => 'Forbidden', headers => { 'content-type' => 'application/json' },
        json => sub { {} }, body => '{}' }, undef);
    };
    my $opts = 'secrets' eq $name
      ? { exchange => { %{ $fopts->{exchange} }, url => listeners()->{api} . '/token' } } : $fopts;
    my ($s, $why) = stack([[$name, $opts]], send => $recorder);
    skipped($why);
    clear();
    answered($name, bare($s, '/denied', { method => 'GET', headers => stated_headers() }), 403);
    is(scalar @sent, 1, "$name: sent once");
    is_deeply({ %{ $sent[0]{headers} || {} } }, stated_headers(), "$name: the headers as built");
    ok(ProjectNameUtilities::is_bare($sent[0]), "$name: still bare");
    is($sent[0]{credentials}, 'omit');
    is(tokens(), 0);
  };
}

subtest 'keeps the credential on a redirect to a server the point declares' => sub {
  my ($s) = stack([]);
  skipped();
  clear();
  answered('/up', fetch($s, '/up', declaring(listeners()->{declared})), 200);
  my @landed = at('other');
  is(scalar @landed, 1);
  is($landed[0]{origin}, listeners()->{declared});
  my $api = api_headers();
  is($landed[0]{headers}{$_}, $api->{$_}, $_) for sort keys %$api;
};

for my $case (['another host than the declared server', '/up-other', sub { declaring(listeners()->{declared}) }],
  ['a point that declares none', '/up', sub { {} }], ['no point', '/up', sub { undef }]) {
  my ($label, $path, $point) = @$case;
  subtest "drops the credential on a redirect to $label" => sub {
    my ($s) = stack([]);
    skipped();
    clear();
    answered($path, fetch($s, $path, $point->()), 200);
    my @landed = at('other');
    is(scalar @landed, 1);
    ok(!exists $landed[0]{headers}{$_}, "$path: $_") for qw(authorization x-api-key cookie);
    is($landed[0]{headers}{'x-opt'}, $OPT);
  };
}

# A declared server named by another host than the base's.
for my $case (['to the declared host', '/up-other', 1], ['to the base host', '/up', 0]) {
  my ($label, $path, $kept) = @$case;
  subtest "judges a redirect by its host: $label" => sub {
    my ($s) = stack([]);
    skipped();
    clear();
    answered($path, fetch($s, $path, declaring(listeners()->{otherhost})), 200);
    my @landed = at('other');
    is(scalar @landed, 1);
    is(exists $landed[0]{headers}{$_} ? 1 : 0, $kept, "$path: $_") for qw(authorization x-api-key cookie);
  };
}

subtest 'signs no hop once the chain has left its first origin' => sub {
  my ($s, $why) = stack([['hmac']]);
  skipped($why);
  clear();
  answered('/up', fetch($s, '/up', declaring(listeners()->{declared})), 200);
  is(signed_count($s), 1);
  my @api = at('api');
  my @other = at('other');
  ok('' ne ($api[0]{headers}{'x-hmac'} // ''), 'the API was sent a signature');
  is($other[0]{headers}{'x-hmac'}, $api[0]{headers}{'x-hmac'});
};

sub stop {
  return unless defined $CHILD && $$ == $PARENT;
  eval { knock('/stop'); 1 };
  waitpid($CHILD, 0);
  undef $CHILD;
  unlink $LOGPATH;
  return;
}

END {
  local $?;
  stop();
}

stop();
print STDERR "origin: ran $RAN case(s)\n";
done_testing();
