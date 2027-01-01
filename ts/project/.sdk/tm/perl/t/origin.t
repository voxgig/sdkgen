#!perl
# ProjectName SDK origin test
#
# The API's credential goes to its own origins, and a request to any other is
# built bare and sent bare. Two listeners record every request they are sent;
# 127.0.0.1 and localhost differ as hosts, so as origins.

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
my $REFRESHED = 'REFRESHED-canary-t9q1z4';
my $OPT = 'OPTION-canary-o5h3j7';
my $COOKIE = 'COOKIE-canary-c2m8l6';
my $HSECRET = 'HMAC-secret-s6v4p9';
my $STATED = 'STATED-canary-l1k5m3';
my $CAPSIG = 'CAPSIG-p9o8i7u6y5';
my $CAPKEY = 'CAPKEY-q1w2e3/20261230/eu-west-1/s3/request';
my $CAPTOKEN = 'captok-7';

# As a store signs a download, plain values beside the secret ones.
my $SIGNED_LINK = '/file?X-Amz-Algorithm=HMAC-SHA256'
  . '&X-Amz-Credential=CAPKEY-q1w2e3%2F20261230%2Feu-west-1%2Fs3%2Frequest&X-Amz-Expires=3600'
  . "&X-Amz-SignedHeaders=host&X-Amz-Security-Token=$CAPTOKEN&X-Amz-Signature=$CAPSIG"
  . '&response-content-type=application%2Foctet-stream'
  . '&response-content-disposition=attachment%3B%20filename%3Dtalk.wav';

my @CREDENTIAL_NAMES = qw(authorization cookie x-api-key x-hmac);
my $CHANGED = 'a request to another origin had its headers changed after it was built: ';
my $UNREAD = 'a request to another origin carries headers that cannot be read';

# PayConex's format, signing into a header of its own.
my $HMAC_SCHEME = {
  name => 'hmac', kind => 'hmac',
  slot => { id => 'key.id', secret => 'key.secret' },
  credential => ['key.id', 'key.secret'],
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

# The scheme a refreshed token goes to, beside the one that signs.
my $BEARER_TOKEN = {
  name => 'bearer', kind => 'bearer',
  slot => { token => 'token' },
  credential => ['token'],
  auth => { in => 'header', name => 'Authorization', prefix => 'Bearer' },
};

my $FILES_SERVER = {
  url => 'https://eu.files.example.test/v1',
  template => 'https://{region}.files.example.test/{version}',
  variables => { region => 'eu', version => 'v1' },
};

my $CONFIG = ProjectNameConfig::shared_config();
my $JSON = JSON::PP->new->canonical->ascii;
my $RAN = 0;


# Both listeners in a child process, which records each request in a file
# before it answers, one request at a time: a request of the test's own is
# answered only once every request before it is recorded.
my $PARENT = $$;
my (%BASES, $CHILD, $LOGPATH, $APIPORT);
my $READ = 0;
my (@ARRIVALS, @SIGNATURES);
my %STATE = (guarded => 0, move => '');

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

sub unescaped {
  my ($text) = @_;
  $text =~ s/%([0-9A-Fa-f]{2})/chr(hex $1)/ge;
  return $text;
}

sub route {
  my ($where, $full, $headers) = @_;
  my ($path) = $full =~ /\A([^?]*)/;
  my %json = ('content-type' => 'application/json');
  my $holds = sub { scalar grep { 0 <= index($_, $_[0]) } $full, values %$headers };
  if ('api' eq $where) {
    return (200, \%json, $JSON->encode({ access_token => $REFRESHED })) if '/token' eq $path;
    if ('/guarded' eq $path) {
      # The token a client holds before its first call there is spent.
      $STATE{guarded}++;
      return 1 < $STATE{guarded} && $holds->($REFRESHED) ? (200, \%json, '{"ok":true}') : (403, \%json, '{}');
    }
    return (307, { location => "$BASES{declared}/landed" }, '') if '/up' eq $path;
    return (307, { location => "$BASES{otherhost}/landed" }, '') if '/up-other' eq $path;
    return (307, { location => "$BASES{otherhost}/back" }, '') if '/away-back' eq $path;
    return (302, { location => $BASES{otherhost} . $SIGNED_LINK }, '') if '/signed' eq $path;
    return (201, { %json, location => $BASES{otherhost} . $SIGNED_LINK }, '{"id":"c1"}')
      if '/created' eq $path;
    return (200, \%json, '{"ok":true}') if '/home' eq $path || '/ok' eq $path;
    return '' eq $STATE{move} ? (200, \%json, '{"ok":true}') : (307, { location => $STATE{move} }, '');
  }
  return (403, \%json, '{}') if '/denied' eq $path;
  return (401, \%json, '{}') if '/unauthorized' eq $path;
  return (302, { location => "$BASES{otherhost}/landed" }, '') if '/hop' eq $path;
  return (302, { location => '/landed' }, '') if '/hop-same' eq $path;
  return (307, { location => "$BASES{api}/home" }, '') if '/back' eq $path;
  return (200, { %json, 'x-cost' => '5' }, '{"id":"landed","title":"Landed"}');
}

# A request of the test's own, on a path no API has, steers the API's listener
# and is not recorded.
sub control {
  my ($full) = @_;
  return 0 unless $full =~ m{\A/~test/};
  %STATE = (guarded => 0, move => '') if '/~test/reset' eq $full;
  $STATE{move} = unescaped($1) if $full =~ m{\A/~test/move\?to=(.*)\z};
  return 1;
}

sub serve {
  my ($api, $other) = @_;
  $SIG{PIPE} = 'IGNORE';
  open my $log, '>>', $LOGPATH or return;
  $log->autoflush(1);
  my $select = IO::Select->new($api, $other);
  SERVE: while (my @ready = $select->can_read(300)) {
    for my $srv (@ready) {
      my $sock = $srv->accept or next;
      my $where = $srv == $api ? 'api' : 'other';
      my ($method, $full, $headers, $body) = request_of($sock);
      my $steered = 'api' eq $where && control($full);
      if ($steered && '/~test/stop' eq $full) {
        close $sock;
        last SERVE;
      }
      print {$log} $JSON->encode({ where => $where, origin => 'http://' . ($headers->{host} // ''),
        method => $method, url => $full, headers => $headers, body => $body }), "\n"
        unless $steered;
      my ($status, $out, $text) = $steered ? (200, {}, '') : route($where, $full, $headers);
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

sub bases { return listeners() }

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
  knock('/~test/sync');
  open my $in, '<', $LOGPATH or die "no record: $!";
  seek $in, $READ, 0;
  while (defined(my $line = <$in>)) {
    my $arrival = $JSON->decode($line);
    push @SIGNATURES, $arrival->{headers}{'x-hmac'}
      if 'api' eq $arrival->{where} && defined $arrival->{headers}{'x-hmac'};
    push @ARRIVALS, $arrival;
  }
  $READ = tell $in;
  close $in;
  return;
}

sub setup {
  sync();
  @ARRIVALS = ();
  knock('/~test/reset');
  return;
}

# Where the API sends any request no route of its own answers.
sub move {
  my ($url) = @_;
  (my $to = $url) =~ s/([^A-Za-z0-9._~-])/sprintf('%%%02X', ord $1)/ge;
  knock("/~test/move?to=$to");
  return;
}

sub all {
  sync();
  return @ARRIVALS;
}

sub reset_arrivals {
  sync();
  @ARRIVALS = ();
  return;
}

sub at {
  my ($where) = @_;
  return grep { $where eq $_->{where} } all();
}

sub path_of {
  my ($arrival) = @_;
  return ($arrival->{url} =~ /\A([^?]*)/)[0];
}

sub refreshed {
  return scalar grep { '/token' eq path_of($_) } at('api');
}

# Wherever the config places the credential: a header, the query or the cookie.
sub holds {
  my ($arrival, $value) = @_;
  return scalar grep { 0 <= index($_, $value) } $arrival->{url}, values %{ $arrival->{headers} };
}

# Every canary a request to another origin must not carry, wherever it hides.
sub leaked {
  my ($arrival) = @_;
  my $headers = $arrival->{headers};
  my $text = join "\n", $arrival->{url}, $arrival->{body}, map { "$_: $headers->{$_}" } sort keys %$headers;
  return ((grep { 0 <= index($text, $_) } $KEY, $BEARER, $REFRESH, $REFRESHED, $OPT, $COOKIE, $HSECRET,
    @SIGNATURES), (grep { exists $headers->{$_} } @CREDENTIAL_NAMES));
}

sub set_of {
  my (@schemes) = @_;
  return { name => join('+', map { $_->{name} } @schemes), scheme => \@schemes, option => [], credential => [] };
}

# A case that cannot run says why, so a run that skips everything cannot pass
# unseen, and a case that dies fails alone, so the cases after it still run.
sub case {
  my ($name, $code) = @_;
  subtest $name => sub {
    setup();
    my $ok = eval { $code->(); 1 };
    my $err = $@;
    die $err if !$ok && Scalar::Util::blessed($err) && $err->isa('Test::Builder::Exception');
    fail("the case died: $err") unless $ok;
    $RAN++;
  };
  return;
}

sub needs {
  my ($name) = @_;
  plan skip_all => "this SDK was generated without the $name feature"
    unless exists(($CONFIG->{feature} || {})->{$name});
  return;
}

sub feature {
  my ($s, $name) = @_;
  my ($made) = grep { $name eq $_->get_name } @{ $s->{client}{features} };
  die "no $name feature" unless defined $made;
  return $made;
}

sub signed_count { return (($_[0]{client}{_hmac} || {})->{signed}) // 0 }

sub attempts { return ((($_[0]{client}{_cost} || {})->{total} || {})->{attempts}) // 0 }

sub cost_source {
  my $last = ($_[0]{client}{_cost} || {})->{last};
  return ref $last eq 'HASH' ? $last->{source} : undef;
}

# A client as the generated constructor leaves it: the options table, the
# clean registry, the check of a bare request in front of the transport, and
# the features' wrappers over it, in the order given.
sub stack {
  my (%o) = @_;
  my $features = $o{features} || [];
  # The constructor is given each feature on; its options go to the init
  # below, as a project's model would give them.
  my %fmap;
  for my $entry (@$features) {
    needs($entry->[0]);
    $fmap{ $entry->[0] } = { active => Voxgig::Struct::JTRUE() };
  }
  # Auth is off where no feature supplies the credential, which this SDK may
  # require, and on in the table the features read.
  my $options = { base => bases()->{api}, headers => { 'x-opt' => $OPT, cookie => "origin-probe=$COOKIE" },
    feature => \%fmap, ($fmap{secrets} ? () : (auth => { active => Voxgig::Struct::JFALSE() })),
    %{ $o{options} || {} } };
  my $client = ProjectNameSDK->new(ProjectNameTestRunner::at_path(ProjectNameTestRunner::signed($options)));
  my $utility = $client->get_utility;
  $utility->{fetcher} = ProjectNameUtilities::bare_guard($o{base} // $ProjectNameUtilities::REGISTRY{fetcher});

  my $root = $client->get_root_ctx;
  my @table = @{ $root->{optable} };
  $table[ $ProjectNameOption::DERIVED{set}{slot} ] = $o{set} // set_of($HMAC_SCHEME);
  $table[ $ProjectNameOption::DERIVED{testmode}{slot} ] = $o{testmode} ? 1 : 0;
  $table[ $ProjectNameOption::OPTION{'auth.active'}{slot} ] = Voxgig::Struct::JTRUE();
  $table[ $ProjectNameOption::DERIVED{server}{slot} ] = {
    base => 1, variable => ProjectNameTestRunner::walk($options, 'server.variable') };
  $table[ $ProjectNameOption::OPTION{'key.id'}{slot} ] = $KEY;
  $table[ $ProjectNameOption::OPTION{'key.secret'}{slot} ] = $HSECRET;

  my $rootctx = $utility->{make_context}->({ client => $client, utility => $utility, optable => \@table },
    $root);
  $utility->{clean_add}->($rootctx, $_) for $KEY, $HSECRET, "origin-probe=$COOKIE";
  my $s = { client => $client, utility => $utility, rootctx => $rootctx };
  for my $entry (@$features) {
    my ($name, $fopts) = @$entry;
    feature($s, $name)->init($rootctx, { active => 1, %{ $fopts || {} } });
  }
  $utility->{fetcher} = $o{wrap}->($utility->{fetcher}) if $o{wrap};
  return $s;
}

sub ctx {
  my ($s, $point) = @_;
  return $s->{utility}{make_context}->({ point => $point }, $s->{rootctx});
}

# What the pipeline gives an API request before the transport.
sub api_headers {
  return { authorization => "Bearer $BEARER", 'x-api-key' => $KEY, 'x-opt' => $OPT,
    cookie => "origin-probe=$COOKIE" };
}

sub stated_headers {
  return { 'content-type' => 'application/octet-stream', range => 'bytes=0-9' };
}

sub response {
  my ($status, $headers) = @_;
  return { status => $status, statusText => 'X', headers => $headers || {}, json => sub { {} }, body => '{}' };
}

# An answer that prices itself, from no origin.
sub answer {
  return response(200, { 'content-type' => 'application/json', 'x-cost' => '5' });
}

sub skip_without_auth {
  my $options = ProjectNameTestRunner::at_home($CONFIG->{options} || {});
  plan skip_all => "this SDK's config declares no auth, so its secrets feature refreshes no token"
    unless defined((ref $options eq 'HASH' ? $options : {})->{auth});
  return;
}

sub refused {
  my ($label, $err, $word, @values) = @_;
  ok(Scalar::Util::blessed($err) && $err->isa('ProjectNameError'), "$label: refused") or return;
  is($err->{code}, 'binary_link_refused', "$label: $err->{msg}");
  ok(0 <= index($err->{msg}, $word), "$label: names $word");
  ok(-1 == index($err->{msg}, $_), "$label: names no value") for @values;
  return;
}

sub answered {
  my ($label, $res, $err, $status) = @_;
  ok(!defined $err, "$label: answered") or diag("$err");
  is(ref $res eq 'HASH' ? $res->{status} : undef, $status // 200, "$label: status");
  return;
}

sub fetched {
  my ($s, $path, $point) = @_;
  return $s->{utility}{fetcher}->(ctx($s, $point), bases()->{api} . $path,
    { method => 'GET', headers => api_headers() });
}

sub bare {
  my ($s, $path, $spec, $point) = @_;
  return ProjectNameUtilities::bare_request(ctx($s, $point), bases()->{declared} . $path, $spec);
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
  my %headers;
  tie %headers, $class;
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


# --- api_origin ---------------------------------------------------------------

case('the client\'s base origin, by scheme, host and port exactly', sub {
  my $c = ctx(stack(options => { base => 'https://api.example.test/v1' }));
  for my $url ('https://api.example.test/v2/x', 'https://API.example.test', 'https://api.example.test:443/x',
    'HTTPS://api.example.test/v1/a?b=c#d') {
    ok(ProjectNameUtilities::api_origin($c, $url), $url);
  }
  for my $url ('http://api.example.test/v1/x', 'https://api.example.test:8443/v1/x',
    'https://upload.example.test/v1/x', 'https://example.test/v1', 'https://api.example.test.evil.test/v1',
    'https://user:pw@api.example.test.evil.test/', '//api.example.test/x', '/v1/x', 'v1/x', '', 'not a url',
    'file:///etc/passwd', 'http://[::1', 'https://api.example.test:99999/x', 42, [], undef) {
    ok(!ProjectNameUtilities::api_origin($c, $url), defined $url ? (ref $url ? 'a list' : "'$url'") : 'undef');
  }
  # HTTP::Tiny, which sends the request, reads the host after the first @.
  ok(!ProjectNameUtilities::api_origin($c, 'https://api.example.test\\@evil.test/'),
    'a host after a backslash and an @');
});

case('a server the point declares, for that point only', sub {
  my $s = stack(options => { base => 'https://api.example.test' });
  my $point = { servers => [{ url => 'https://upload.example.test/api/2.0' },
    { url => 'https://{region}.example.test' }] };
  ok(ProjectNameUtilities::api_origin(ctx($s, $point), 'https://upload.example.test/x'));
  ok(!ProjectNameUtilities::api_origin(ctx($s, $_), 'https://upload.example.test/x'),
    'another point\'s server is not the API\'s') for (+{}, undef);
  ok(!ProjectNameUtilities::api_origin(ctx($s, $point), 'http://upload.example.test/x'));
  ok(!ProjectNameUtilities::api_origin(ctx($s, $point), 'https://{region}.example.test/x'),
    'a server still naming a variable names no origin');
});

case('an origin a link declares, for that link only', sub {
  my $c = ctx(stack(options => { base => 'https://api.example.test' }));
  my $link = { origins => ['https://files.example.test'] };
  ok(ProjectNameUtilities::api_origin($c, 'https://files.example.test/f/1', $link));
  ok(!ProjectNameUtilities::api_origin($c, 'https://files.example.test/f/1'));
  ok(!ProjectNameUtilities::api_origin($c, 'https://files.example.test/f/1', { origins => [] }));
  ok(!ProjectNameUtilities::api_origin($c, 'https://files.example.test:444/f/1', $link));
});

case('without a base, neither the base nor a relative server names an origin', sub {
  my $s = stack(options => { base => '' });
  ok(!ProjectNameUtilities::api_origin(ctx($s), bases()->{api} . '/x'), 'an empty base names no origin');
  ok(!ProjectNameUtilities::api_origin(ctx($s, { servers => [{ url => '/relative' }] }), bases()->{api} . '/x'),
    'a relative server names no origin');
});

case('without a base, the URL a direct() call was given names one', sub {
  my $c = ctx(stack(options => { base => '' }));
  $c->{out}{direct} = { path => bases()->{otherhost} . '/direct', query => {} };
  ok(ProjectNameUtilities::api_origin($c, bases()->{otherhost} . '/elsewhere'),
    'without a base, the URL direct() was given is the API\'s');
  ok(!ProjectNameUtilities::api_origin($c, bases()->{api} . '/elsewhere'));
  my $based = ctx(stack(options => { base => bases()->{api} }));
  $based->{out}{direct} = { path => bases()->{otherhost} . '/direct', query => {} };
  ok(!ProjectNameUtilities::api_origin($based, bases()->{otherhost} . '/elsewhere'),
    'with a base, the URL direct() was given is not the API\'s');
});

# --- a reference against the URL it was read at -------------------------------

case('a reference that names its host takes the scheme of its base alone', sub {
  for my $row (
    ['https://api.example.test:8443/a/b?c=1', '//files.example.test/x', 'https://files.example.test/x'],
    ['https://user:pw@api.example.test/a/b', '//files.example.test/x', 'https://files.example.test/x'],
    ['http://user:pw@api.example.test:8080/a', '//files.example.test:99/x', 'http://files.example.test:99/x'],
    ['https://api.example.test:8443/a/b?c=1', '/path', 'https://api.example.test:8443/path'],
    ['https://api.example.test:8443/a/b?c=1', '?q=1', 'https://api.example.test:8443/a/b?q=1'],
    ['https://api.example.test:8443/a/b?c=1', 'x/y', 'https://api.example.test:8443/a/x/y'],
    ['https://user:pw@api.example.test:8443/a', 'https://other.example.test/z', 'https://other.example.test/z'],
  ) {
    my ($base, $reference, $whole) = @$row;
    is(ProjectNameUtilities::resolve_location($base, $reference), $whole, "$reference at $base");
  }
});

case('a redirect that names its host alone goes there', sub {
  my @sent;
  my $fetch = sub {
    push @sent, $_[0];
    return (response(1 == @sent ? 302 : 200, { location => '//files.example.test/landed' }), undef);
  };
  my $from = 'https://user:pw@api.example.test:8443/x';
  answered('moved', ProjectNameUtilities::follow_redirects(ctx(stack()), $fetch, $from,
    { method => 'GET', headers => {} }));
  is_deeply(\@sent, [$from, 'https://files.example.test/landed']);
});

case('the tls trust holds there, and where a request that is not bare began', sub {
  my $s = stack(options => { base => 'https://api.example.test' });
  my ($api, $files, $moved) = ('https://api.example.test/x', 'https://files.example.test/f',
    'https://eu.example.test/x');
  my $bare = ProjectNameUtilities::mark_bare($files, { headers => {} });
  my $declared = { servers => [{ url => 'https://files.example.test' }] };
  for my $row (
    [$api, $api, {}, undef, 1], [$files, $api, {}, undef, 0],
    ['http://api.example.test/x', $api, {}, undef, 0],
    # A chain that comes back, and a server that the operation declares.
    [$api, $files, {}, undef, 1], [$files, $api, {}, $declared, 1],
    # A request that a feature sent elsewhere, credentials and all.
    [$moved, $moved, {}, undef, 1], [$files, $moved, {}, undef, 0],
    [$files, $files, $bare, undef, 0], [$api, $files, $bare, undef, 1],
  ) {
    my ($url, $first, $def, $point, $held) = @$row;
    is(ProjectNameUtilities::trust_holds(ctx($s, $point), $url, $first, $def), $held, "$url after $first");
  }
});


# --- a server a point declares, as the client reaches it ----------------------

sub server_url {
  my ($s, $server, $url, @missing) = @_;
  is_deeply(ProjectNameUtilities::server_url(ctx($s), $server), { url => $url, missing => \@missing },
    $JSON->encode($server));
  return;
}

sub variables {
  my ($variable, %over) = @_;
  return { server => { variable => $variable }, %over };
}

case('each variable takes the server option\'s value by its name, else its default', sub {
  server_url(stack(), $FILES_SERVER, 'https://eu.files.example.test/v1');
  my $given = stack(options => variables({ region => 'us', other => 'x' }));
  server_url($given, $FILES_SERVER, 'https://us.files.example.test/v1');
  # Without the template, only a variable the URL still names can be given.
  server_url($given, { url => $FILES_SERVER->{url}, variables => $FILES_SERVER->{variables} },
    'https://eu.files.example.test/v1');
});

case('a variable with neither is missing, and a stand-in in test mode', sub {
  my $open = { url => 'https://{tenant}.example.test', variables => {} };
  server_url(stack(), $open, 'https://{tenant}.example.test', 'tenant');
  server_url(stack(testmode => 1), $open, 'https://test-tenant.example.test');
});

case('a relative server resolves against the base', sub {
  my $s = stack(options => { base => 'https://api.example.test/v2/' });
  server_url($s, { url => '/upload' }, 'https://api.example.test/upload');
  server_url($s, { url => 'upload' }, 'https://api.example.test/v2/upload');
  server_url($s, { url => '/open?next=https://files.example.test/a' },
    'https://api.example.test/open?next=https://files.example.test/a');
  my $bare = stack(options => { base => 'https://api.example.test/v2' });
  server_url($bare, { url => '?version=2' }, 'https://api.example.test/v2?version=2');
});

case('a variable that opens the URL is its origin, given https:// where its value names no scheme', sub {
  my $lead = { url => 'https://files.example.test/files', template => '{origin}/files',
    variables => { origin => 'files.example.test' } };
  my $plain = stack();
  server_url($plain, $lead, 'https://files.example.test/files');
  server_url(stack(options => variables({ origin => 'http://localhost:9000' })), $lead,
    'http://localhost:9000/files');
  server_url(stack(options => variables({ host => 'eu.example.test:8443' }, base => 'https://api.example.test/v2/')),
    { url => '{host}/v1' }, 'https://eu.example.test:8443/v1');
  server_url(stack(options => variables({ host => '/up' }, base => 'https://api.example.test/v2/')),
    { url => '{host}/v1' }, 'https://api.example.test/up/v1');
  server_url($plain, { url => '{host}/v1' }, '{host}/v1', 'host');
});

case('a variable whose name apidef fills, such as one with a hyphen, is filled too', sub {
  my $box = { url => 'https://upload.box.test/api/2.0', template => 'https://{box-upload-server}/api/2.0',
    variables => { 'box-upload-server' => 'upload.box.test' } };
  my $plain = stack();
  server_url($plain, $box, 'https://upload.box.test/api/2.0');
  server_url(stack(options => variables({ 'box-upload-server' => 'eu.box.test' })), $box,
    'https://eu.box.test/api/2.0');
  server_url($plain, { url => 'https://{tenant-id}.example.test' }, 'https://{tenant-id}.example.test',
    'tenant-id');
});

case('a server is an origin of the API as filled, and none while a variable is missing', sub {
  my $given = stack(options => variables({ region => 'us' }, base => 'https://api.example.test'));
  my $point = { servers => [$FILES_SERVER] };
  ok(ProjectNameUtilities::api_origin(ctx($given, $point), 'https://us.files.example.test/f'));
  ok(!ProjectNameUtilities::api_origin(ctx($given, $point), 'https://eu.files.example.test/f'),
    'the server at its default is not the API\'s where the caller filled it');
  my $open = stack(options => { base => 'https://api.example.test' });
  ok(!ProjectNameUtilities::api_origin(ctx($open, { servers => [{ url => 'https://{tenant}.example.test' }] }),
    'https://acme.example.test/f'), 'a server with a variable missing names no origin');
});


# --- a bare request -----------------------------------------------------------

sub signed_stack {
  my (@statuses) = @_;
  skip_without_auth();
  return stack(features => [['hmac'], ['secrets', { exchange => { active => 1,
    url => bases()->{api} . '/token', statuses => (@statuses ? \@statuses : [403]), refresh => $REFRESH } }]],
    set => set_of($HMAC_SCHEME, $BEARER_TOKEN));
}

# The chain refreshes the scheme's first token as it resolves, at the first call.
sub resolved {
  my ($s) = @_;
  answered('resolve', fetched($s, '/ok'));
  reset_arrivals();
  return;
}

case('the API itself is sent every credential, and a 403 there refreshes a token', sub {
  my $s = signed_stack();
  resolved($s);
  answered('the API refused its own credential', fetched($s, '/guarded'));
  is(refreshed(), 1, 'tokens refreshed');
  my @guarded = grep { '/guarded' eq path_of($_) } at('api');
  is(scalar @guarded, 2);
  ok(holds($guarded[1], $REFRESHED), 'the refreshed token was sent again');
  for my $arrival (@guarded) {
    ok('' ne ($arrival->{headers}{'x-hmac'} // ''), 'the API was sent a signature');
    is($arrival->{headers}{'x-opt'}, $OPT);
  }
});

case('another origin is sent no credential, and its 403 refreshes nothing', sub {
  my $s = signed_stack();
  resolved($s);
  fetched($s, '/guarded');
  is(refreshed(), 1, 'tokens refreshed');
  my $count = signed_count($s);
  reset_arrivals();
  for my $call (['GET', '/denied', 403], ['PUT', '/denied', 403], ['GET', '/unauthorized', 401],
    ['HEAD', '/landed', 200]) {
    my ($method, $path, $status) = @$call;
    my $spec = { method => $method, headers => stated_headers() };
    $spec->{body} = 'BYTES' if 'PUT' eq $method;
    answered("$method $path", bare($s, $path, $spec), $status);
  }
  is(refreshed(), 0, 'a refusal from another origin refreshed no token');
  is(signed_count($s), $count, 'no request to another origin was signed');
  is(scalar(at('api')), 0);
  my @other = at('other');
  is(scalar @other, 4);
  for my $arrival (@other) {
    is_deeply([leaked($arrival)], [], "$arrival->{method} $arrival->{url}");
    is($arrival->{headers}{range}, 'bytes=0-9');
    is($arrival->{headers}{'content-type'}, 'application/octet-stream');
    isnt($arrival->{headers}{'user-agent'}, 'PROJECTUSERAGENT', 'not sent the SDK\'s user agent');
  }
});

case('a credential the link states is sent as stated, and masked for that call', sub {
  my $s = stack(features => [['hmac']]);
  my $c = ctx($s);
  ok(!$s->{utility}{clean_secret}->($c, 'x-note', "Token $STATED"),
    'the stated credential was not a secret before it was stated');
  answered('stated', ProjectNameUtilities::bare_request($c, bases()->{declared} . '/landed', {
    method => 'GET', headers => { authorization => "Token $STATED", 'x-amz-meta-note' => 'kept' } }));
  my @other = at('other');
  is(scalar @other, 1);
  is($other[0]{headers}{authorization}, "Token $STATED");
  is($other[0]{headers}{'x-amz-meta-note'}, 'kept');
  ok(!exists $other[0]{headers}{'x-hmac'}, 'not signed');
  ok($s->{utility}{clean_secret}->($c, 'x-note', "Token $STATED"), 'the stated credential is masked');
  ok(-1 == index($JSON->encode($s->{utility}{clean}->($c, { note => "the token is $STATED" })), $STATED),
    'cleaned');
  ok(!$s->{utility}{clean_secret}->(ctx($s), 'x-note', "Token $STATED"),
    'a later call does not mask what this one stated');
  is(scalar(grep { 0 <= index($_, $STATED) } @{ $s->{rootctx}{cleancfg}{values} }), 0,
    'the client did not keep the stated credential');
});

case('the URL an answer names elsewhere is masked for that call, and no plain word of it', sub {
  my $s = stack();
  my $clean = $s->{utility}{clean};
  my @kept = @{ $s->{rootctx}{cleancfg}{values} };
  my $seen = join ' ', 'CAPSIG', $CAPSIG, $CAPKEY, $CAPTOKEN, bases()->{otherhost} . $SIGNED_LINK;
  my $hidden = 'CAPSIG' . ' [redacted]' x 4;
  my $plain = 'host 3600 application/octet-stream attachment; filename=talk.wav';

  my $download = ctx($s);
  answered('signed', $s->{utility}{fetcher}->($download, bases()->{api} . '/signed', {
    method => 'GET', headers => api_headers(), transfer => { slot => 'file', direction => 'read' } }));
  is(scalar(at('other')), 1, 'the redirect was followed');
  is($clean->($download, $seen), $hidden, 'a download masks the URL it was sent to');
  is($clean->($download, $plain), $plain, 'and no plain word of it');

  # An answer that names a resource there, as the create of an upload session does.
  my $create = ctx($s, {});
  $create->{spec} = ProjectNameSpec->new({ base => bases()->{api}, path => 'created', method => 'POST' });
  my ($response, $err) = $s->{utility}{make_request}->($create);
  ok(!defined $err, 'created: answered') or diag("$err");
  is($response->{status}, 201, 'created: status');
  is($clean->($create, $seen), $hidden, 'a create masks the URL it was given');
  is($clean->($create, $plain), $plain, 'and no plain word of it');

  is_deeply($s->{rootctx}{cleancfg}{values}, \@kept, 'the client kept nothing of either');
  is($clean->(ctx($s), $seen), $seen, 'a later call shows all of it');
});

case('a bare request that is redirected is never signed, and its credential stays on its origin', sub {
  my $s = stack(features => [['hmac']]);
  my $count = signed_count($s);
  for my $path ('/hop-same', '/hop') {
    answered($path, bare($s, $path, { method => 'GET', headers => { authorization => "Token $STATED" } }));
  }
  is(signed_count($s), $count, 'no hop of a bare request was signed');
  my @other = at('other');
  is_deeply([map { "$_->{origin}$_->{url} " . ($_->{headers}{authorization} // '-') } @other], [
    bases()->{declared} . "/hop-same Token $STATED",
    bases()->{declared} . "/landed Token $STATED",
    bases()->{declared} . "/hop Token $STATED",
    bases()->{otherhost} . '/landed -',
  ]);
  ok(!exists $_->{headers}{'x-hmac'}, "$_->{url}: not signed") for @other;
});

my @WRAPPERS = (
  ['adds', sub { +{ %{ $_[0] }, 'x-added' => 'added-value' } }, 'x-added'],
  ['adds, spelled otherwise', sub { +{ %{ $_[0] }, 'X-Added' => 'added-value' } }, 'x-added'],
  ['adds, as a number,', sub { +{ %{ $_[0] }, 'x-added' => 99999 } }, 'x-added'],
  ['adds, as a list,', sub { +{ %{ $_[0] }, 'x-added' => ['added-value', 'b'] } }, 'x-added'],
  ['adds in place', sub { $_[0]{'x-added'} = 'added-value'; $_[0] }, 'x-added'],
  ['changes', sub { +{ %{ $_[0] }, range => 'bytes=0-99999' } }, 'range'],
  ['changes, spelled otherwise', sub { +{ %{ $_[0] }, Range => 'bytes=0-99999' } }, 'range'],
  ['changes, as a number', sub { +{ %{ $_[0] }, range => 99999 } }, 'range'],
  ['removes', sub { my %h = %{ $_[0] }; delete $h{'content-type'}; \%h }, 'content-type'],
);

for my $under (['alone', []], ['under hmac', [['hmac']]]) {
  for my $wrapper (@WRAPPERS) {
    my ($label, $change, $name) = @$wrapper;
    case("a wrapper that $label a header fails every bare request, $under->[0]", sub {
      my $s = stack(features => $under->[1], wrap => headed($change));
      for my $method (qw(GET HEAD PUT)) {
        my $spec = { method => $method, headers => stated_headers() };
        $spec->{body} = 'BYTES' if 'PUT' eq $method;
        my (undef, $err) = bare($s, '/landed', $spec);
        refused("$label $method", $err, $CHANGED . $name, 'added-value', '99999');
      }
      is(scalar(at('other')), 0, "$label: no refused request was sent");
      answered("$label: an API request", fetched($s, '/ok'));
      is(scalar(at('api')), 1);
    });
  }
}

case('a wrapper that moves a bare request to another URL or method fails it', sub {
  my $moved = sub {
    my ($inner) = @_;
    return sub { my ($fctx, $url, $fetchdef) = @_; $inner->($fctx, bases()->{otherhost} . '/moved', $fetchdef) };
  };
  my $posted = sub {
    my ($inner) = @_;
    return sub { my ($fctx, $url, $fetchdef) = @_; $inner->($fctx, $url, { %$fetchdef, method => 'POST' }) };
  };
  for my $wrap (['moves', $moved, 'URL'], ['posts', $posted, 'method']) {
    my ($label, $with, $word) = @$wrap;
    reset_arrivals();
    my (undef, $err) = bare(stack(wrap => $with), '/landed', { method => 'GET' });
    refused($label, $err, "had its $word changed");
    is(scalar(all()), 0, "$label: no refused request was sent");
  }
});

case('a wrapper that rebuilds a bare request without its mark leaves it bare', sub {
  my $rebuilt = sub {
    my ($inner) = @_;
    return sub {
      my ($fctx, $url, $fetchdef) = @_;
      $inner->($fctx, $url, { method => $fetchdef->{method}, headers => $fetchdef->{headers} });
    };
  };
  my $added = sub {
    my ($inner) = @_;
    return sub {
      my ($fctx, $url, $fetchdef) = @_;
      $inner->($fctx, $url, { method => $fetchdef->{method},
        headers => { %{ $fetchdef->{headers} }, authorization => "Bearer $BEARER" } });
    };
  };
  my $features = sub {
    [['hmac'], ['secrets', { exchange => { active => 1, url => bases()->{api} . '/token', statuses => [401, 403] } }]];
  };

  my $s = stack(features => $features->(), wrap => $rebuilt, set => set_of($HMAC_SCHEME, $BEARER_TOKEN));
  my $c = ctx($s);
  answered('rebuilt', ProjectNameUtilities::bare_request($c, bases()->{declared} . '/unauthorized',
    { method => 'GET', headers => { range => 'bytes=0-9' } }), 401);
  is(signed_count($s), 0, 'no request to another origin was signed');
  is(refreshed(), 0, 'a refusal from another origin refreshed no token');
  my @other = at('other');
  is(scalar @other, 1);
  is_deeply([leaked($other[0])], []);
  is($other[0]{headers}{range}, 'bytes=0-9');
  is_deeply($c->{out}{bare}, [], 'the call holds no request it sent');

  reset_arrivals();
  my $u = stack(features => $features->(), wrap => $added, set => set_of($HMAC_SCHEME, $BEARER_TOKEN));
  my (undef, $err) = bare($u, '/landed', { method => 'GET' });
  refused('added', $err, 'authorization', $BEARER);
  is(scalar(all()), 0, 'no refused request was sent');
});

case('a wrapper that rebuilds a bare request and moves it fails it', sub {
  for my $move (['adds a query', sub { "$_[0]?added=1" }], ['another host', sub { bases()->{otherhost} . '/moved' }]) {
    my ($label, $to) = @$move;
    for my $added ({}, { authorization => "Bearer $BEARER" }) {
      reset_arrivals();
      my $wrap = sub {
        my ($inner) = @_;
        return sub {
          my ($fctx, $url, $fetchdef) = @_;
          $inner->($fctx, $to->($url), { method => $fetchdef->{method},
            headers => { %{ $fetchdef->{headers} }, %$added } });
        };
      };
      my $s = stack(features => [['hmac'],
        ['secrets', { exchange => { active => 1, url => bases()->{api} . '/token', statuses => [401, 403] } }]],
        wrap => $wrap, set => set_of($HMAC_SCHEME, $BEARER_TOKEN));
      my (undef, $err) = bare($s, '/landed', { method => 'GET' });
      refused($label, $err, 'URL', $BEARER);
      is(signed_count($s), 0, "$label: no request to another origin was signed");
      is(scalar(all()), 0, "$label: no refused request was sent");
    }
  }
});

case('a request to the API beside a bare one of the same call is the API\'s', sub {
  my $wrap = sub {
    my ($inner) = @_;
    return sub {
      my ($fctx, $url, $fetchdef) = @_;
      answered('the API request beside it', $inner->($fctx, bases()->{api} . '/ok', { method => 'GET', headers => {} }));
      return $inner->($fctx, $url, $fetchdef);
    };
  };
  answered('bare', bare(stack(features => [['hmac']], wrap => $wrap), '/landed', { method => 'GET' }));
  is_deeply([map { $_->{where} . ' ' . $_->{url} . (exists $_->{headers}{'x-hmac'} ? ' signed' : '') } all()],
    ['api /ok signed', 'other /landed']);
});

case('cost, ratelimit and cache leave a bare request out of what they count', sub {
  my @sent;
  my $answer = sub {
    my ($fctx, $url, $fetchdef) = @_;
    push @sent, (exists $fetchdef->{bare} ? 'bare' : 'api') . " $url";
    return (answer(), undef);
  };
  my $s = stack(base => $answer, features => [['cost', { header => 'x-cost' }],
    ['ratelimit', { rate => 100, burst => 3 }], ['cache', { ttl => 10000 }]]);
  answered('bare', bare($s, '/file', { method => 'GET' })) for 1 .. 2;
  my $file = 'bare ' . bases()->{declared} . '/file';
  is_deeply([@sent], [$file, $file]);
  is(attempts($s), 0, 'cost counted no bare request');
  ok(!defined(($s->{client}{_cost} || {})->{last}), 'cost recorded no bare request');
  is(0 + feature($s, 'ratelimit')->{tokens}, 3, 'ratelimit spent no token on a bare request');
  is(scalar(keys %{ feature($s, 'cache')->{store} }), 0, 'cache stored no bare request\'s answer');

  answered('api', fetched($s, '/ok')) for 1 .. 2;
  is_deeply([@sent[2 .. $#sent]], ['api ' . bases()->{api} . '/ok']);
  is(attempts($s), 1);
  is(cost_source($s), 'header');
  ok(feature($s, 'ratelimit')->{tokens} < 3, 'ratelimit spent a token on an API request');
  is(scalar(keys %{ feature($s, 'cache')->{store} }), 1, 'cache stored an API answer');
});

case('a wrapper that spells a header the request carries another way fails it', sub {
  my $respelled = headed(sub { +{ %{ $_[0] }, Authorization => "Bearer $BEARER" } });
  my (undef, $err) = bare(stack(wrap => $respelled), '/landed',
    { method => 'GET', headers => { authorization => "Token $STATED" } });
  refused('respelled', $err, 'authorization', $BEARER, $STATED);
  is(scalar(at('other')), 0, 'no refused request was sent');
});

# The record a bare request was built with refuses every change, so a wrapper
# cannot make the record agree with what it changed.
case('a wrapper that edits the record a bare request was built with fails', sub {
  my $s = stack(wrap => headed(sub {
    my ($headers, $fetchdef) = @_;
    $fetchdef->{bare}{headers}{authorization} = "Bearer $BEARER" if ProjectNameUtilities::is_bare($fetchdef);
    return { %$headers, authorization => "Bearer $BEARER" };
  }));
  ok(!eval { bare($s, '/landed', { method => 'GET', headers => stated_headers() }); 1 },
    'the record cannot be edited');
  like($@, qr/cannot be changed/);
  is(scalar(all()), 0, 'nothing was sent');
});

# The transport reads any hash: its keys, and the value each one fetches.
my @CARRIERS = (
  ['a blessed hash', sub { bless { %{ $_[0] }, authorization => "Bearer $BEARER" }, 'ProjectNameOriginTest' }],
  ['a tied hash', sub { tied_with('Tie::StdHash', %{ $_[0] }, authorization => "Bearer $BEARER") }],
);

for my $carrier (@CARRIERS) {
  my ($label, $carry) = @$carrier;
  case("a wrapper that hands on headers the transport reads another way fails a bare request: $label", sub {
    my (undef, $err) = bare(stack(wrap => headed($carry)), '/landed',
      { method => 'GET', headers => stated_headers() });
    refused($label, $err, $CHANGED . 'authorization', $BEARER);
    is(scalar(at('other')), 0, 'no refused request was sent');
  });
}

for my $skipped (
  ['a name only a lookup answers', sub { tied_with('ProjectNameOriginTestLookup', %{ $_[0] }) }],
  ['a value the transport skips', sub { +{ %{ $_[0] }, authorization => undef } }],
) {
  my ($label, $carry) = @$skipped;
  case("a bare request is sent as recorded, not $label", sub {
    answered($label, bare(stack(wrap => headed($carry)), '/landed',
      { method => 'GET', headers => stated_headers() }));
    my @other = at('other');
    is(scalar @other, 1);
    is_deeply([leaked($other[0])], []);
  });
}

my @UNREADABLE = (
  ['a string', sub { "authorization: Bearer $BEARER" }],
  ['a list of pairs', sub { ['authorization', "Bearer $BEARER"] }],
  ['code', sub { sub { "Bearer $BEARER" } }],
  ['a hash whose keys fail', sub { tied_with('ProjectNameOriginTestBroken', %{ $_[0] }) }],
);

for my $unreadable (@UNREADABLE) {
  my ($label, $carry) = @$unreadable;
  case("a wrapper that hands on headers the transport cannot read fails a bare request: $label", sub {
    my (undef, $err) = bare(stack(wrap => headed($carry)), '/landed',
      { method => 'GET', headers => stated_headers() });
    refused($label, $err, $UNREAD, $BEARER);
    is(scalar(at('other')), 0, 'no refused request was sent');
  });
}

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

for my $stream (@STREAMS) {
  my ($label, $body) = @$stream;
  case("a stream body reaches another origin with its bytes: $label", sub {
    plan skip_all => 'this SDK has no body read as it is sent'
      if 'a body read as it is sent' eq $label && !ProjectNameBodyPlan->can('open');
    my $c = ctx(stack());
    answered($label, ProjectNameUtilities::bare_request($c, bases()->{declared} . '/landed', {
      method => 'PUT', headers => { 'content-type' => 'application/octet-stream' }, body => $body->($c) }));
    my @other = at('other');
    is(scalar @other, 1);
    is($other[0]{body}, 'STREAMED-BYTES');
  });
}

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

for my $entry (@FEATURES) {
  my ($name, $fopts) = @$entry;
  case("every feature that wraps the transport passes a bare request on untouched: $name", sub {
    my @sent;
    my $recorder = sub {
      my ($fctx, $url, $fetchdef) = @_;
      push @sent, $fetchdef;
      return (response(403, { 'content-type' => 'application/json' }), undef);
    };
    my $opts = 'secrets' eq $name
      ? { exchange => { %{ $fopts->{exchange} }, url => bases()->{api} . '/token' } } : $fopts;
    my $s = stack(features => [[$name, $opts]], base => $recorder);
    answered($name, bare($s, '/denied', { method => 'GET', headers => stated_headers() }), 403);
    is(scalar @sent, 1, "$name: sent once");
    is_deeply({ %{ $sent[0]{headers} || {} } }, stated_headers(), "$name: the headers as built");
    ok(ProjectNameUtilities::is_bare($sent[0]), "$name: still bare");
    is($sent[0]{credentials}, 'omit');
  });
}


# --- the redirect loop asks api_origin ----------------------------------------

sub declaring {
  my ($server) = @_;
  return { servers => [{ url => "$server/api/2.0" }] };
}

case('a hop to the server the point declares keeps the credential', sub {
  my $s = stack();
  answered('declared', $ProjectNameUtilities::REGISTRY{fetcher}->(ctx($s, declaring(bases()->{declared})),
    bases()->{api} . '/up', { method => 'GET', headers => api_headers() }));
  my @landed = at('other');
  is(scalar @landed, 1);
  is($landed[0]{origin}, bases()->{declared});
  my $api = api_headers();
  is($landed[0]{headers}{$_}, $api->{$_}, $_) for sort keys %$api;
});

for my $elsewhere (['another host than the declared server', '/up-other', 'declared'],
  ['a point that declares none', '/up', {}], ['no point', '/up', undef]) {
  my ($label, $path, $point) = @$elsewhere;
  case("the same path at another host, or from a point that declares no server, carries none: $label", sub {
    my $s = stack();
    my $at = defined $point && !ref $point ? declaring(bases()->{declared}) : $point;
    answered($path, $ProjectNameUtilities::REGISTRY{fetcher}->(ctx($s, $at), bases()->{api} . $path,
      { method => 'GET', headers => api_headers() }));
    my @landed = at('other');
    is(scalar @landed, 1);
    ok(!exists $landed[0]{headers}{$_}, "$path: carried no $_") for qw(authorization x-api-key cookie);
    is($landed[0]{headers}{'x-opt'}, $OPT);
  });
}

# A declared server named by another host than the base's.
for my $host (['to the declared host', '/up-other', 1], ['to the base host', '/up', 0]) {
  my ($label, $path, $kept) = @$host;
  case("a hop is judged by its host: $label", sub {
    my $s = stack();
    answered($path, fetched($s, $path, declaring(bases()->{otherhost})));
    my @landed = at('other');
    is(scalar @landed, 1);
    is(exists $landed[0]{headers}{$_} ? 1 : 0, $kept, "$path: $_") for qw(authorization x-api-key cookie);
  });
}

case('a hop to the declared server is signed again', sub {
  my $s = stack(features => [['hmac']]);
  answered('signed again', fetched($s, '/up', declaring(bases()->{declared})));
  is(signed_count($s), 2);
  my @api = at('api');
  my @other = at('other');
  is(scalar @api, 1);
  is(scalar @other, 1);
  my $first = $api[0]{headers}{'x-hmac'} // '';
  my $again = $other[0]{headers}{'x-hmac'} // '';
  ok('' ne $first, 'the API was sent a signature');
  ok('' ne $again, 'the declared server was sent a signature');
  isnt($first, $again, 'signed afresh');
});

case('once a chain leaves the API\'s origins, no later hop is signed, back on the API included', sub {
  my $s = stack(features => [['hmac']]);
  answered('left', fetched($s, '/away-back', declaring(bases()->{declared})));
  is(signed_count($s), 1);
  is_deeply([map { "$_->{where} $_->{url} " . (exists $_->{headers}{'x-hmac'} ? 'signed' : '-') } all()],
    ['api /away-back signed', 'other /back -', 'api /home -']);
});

for my $priced (['a declared server', '/up', 1, 'header'],
  ['another host than the declared server', '/up-other', 1, 'unit'],
  ['a point that declares none', '/up', 0, 'unit']) {
  my ($label, $path, $declares, $source) = @$priced;
  case("cost reads a price only from an answer on the API's origins: $label", sub {
    my $s = stack(features => [['cost', { header => 'x-cost', unit => 1 }]]);
    answered($path, fetched($s, $path, $declares ? declaring(bases()->{declared}) : {}));
    is(cost_source($s), $source);
  });
}

case('cost reads a price from an answer that names no origin, as one to a relative URL does', sub {
  my $answer = sub { (answer(), undef) };
  for my $base ('', bases()->{api}) {
    my $s = stack(base => $answer, options => { base => $base },
      features => [['cost', { header => 'x-cost', unit => 1 }]]);
    answered("'$base'", $s->{utility}{fetcher}->(ctx($s), '/planet/p01', { method => 'GET', headers => {} }));
    is(cost_source($s), 'header', "'$base'");
  }
});

case('behind the cache, cost still reads no price from an answer another origin gave', sub {
  my $s = stack(features => [['cache', { ttl => 10000 }], ['cost', { header => 'x-cost', unit => 1 }]]);
  for my $round (qw(stored replayed)) {
    my ($res, $err) = fetched($s, '/up-other', declaring(bases()->{declared}));
    answered($round, $res, $err);
    is(ref $res eq 'HASH' ? $res->{url} : undef, bases()->{otherhost} . '/landed', "$round: answered by");
    is(cost_source($s), 'unit', $round);
  }
  is(scalar(keys %{ feature($s, 'cache')->{store} }), 1);
});


# --- what a generated client sends to another origin --------------------------

# An entity accessor is a capitalised client method whose result answers get_name.
sub accessors {
  my ($client) = @_;
  my %found;
  my $pkg = ref $client;
  no strict 'refs';
  for my $sym (sort keys %{"${pkg}::"}) {
    next unless $sym =~ /^[A-Z]/ && defined &{"${pkg}::${sym}"};
    my $made = eval { $client->$sym(undef) };
    next unless Scalar::Util::blessed($made) && $made->can('get_name');
    my $name = eval { $made->get_name };
    $found{$name} = $sym if defined $name && '' ne $name;
  }
  return %found;
}

# The first entity, by name, whose load the config declares at one point with
# no path parameter, and that point; nothing where none. A plain load takes no
# action and gives no bytes.
sub load_point {
  my ($client) = @_;
  my $entities = $client->get_root_ctx->{config}{entity} || {};
  for my $name (sort keys %$entities) {
    my $points = ProjectNameTestRunner::walk($entities, "$name.op.load.points");
    next unless ref $points eq 'ARRAY' && 1 == @$points;
    next if ($points->[0]{select} || {})->{'$action'} || ($points->[0]{response} || {})->{binary};
    my @params = grep { defined $_ && !ref $_ && /\A\{/ } @{ $points->[0]{parts} || [] };
    return ($name, $points->[0]) unless @params;
  }
  return;
}

# A client of these options, its auth off unless they say otherwise, whose
# entity's load declares these servers, and the load itself, which answers the
# error it raised, if any.
sub entity {
  my ($options, $servers) = @_;
  my $client = ProjectNameSDK->new(ProjectNameTestRunner::at_path(
    { auth => { active => Voxgig::Struct::JFALSE() }, %$options }));
  my ($name, $point) = load_point($client);
  plan skip_all => 'this SDK has no entity whose load takes no path parameter' unless defined $name;
  if (defined $servers) {
    # The client reads the config its root context holds: a copy along the path.
    my $rootctx = $client->get_root_ctx;
    my $config = { %{ $rootctx->{config} } };
    my $entities = { %{ $config->{entity} } };
    my $made = { %{ $entities->{$name} } };
    my $ops = { %{ $made->{op} } };
    my $load = { %{ $ops->{load} } };
    $load->{points} = [{ %$point, servers => $servers }];
    $ops->{load} = $load;
    $made->{op} = $ops;
    $entities->{$name} = $made;
    $config->{entity} = $entities;
    $rootctx->{config} = $config;
  }
  my %found = accessors($client);
  my $run = sub {
    my $accessor = $found{$name};
    return "no accessor for $name" unless defined $accessor;
    return eval { $client->$accessor(undef)->load({}, undef); 1 } ? undef : ($@ || 'the load failed');
  };
  return ($client, $run);
}

# The options of a client holding a credential its scheme sends as given,
# where this SDK declares one; else its auth is off.
sub credentialed {
  my (%over) = @_;
  my $options = { headers => { 'x-opt' => $OPT, cookie => "origin-probe=$COOKIE" },
    auth => { active => Voxgig::Struct::JFALSE() } };
  my $keyed = 0;
  if (@{ $CONFIG->{sets} || [] }) {
    my $opts = ProjectNameTestRunner::keyed(ProjectNameTestRunner::credential($BEARER),
      ProjectNameTestRunner::RAW());
    if (defined $opts) {
      $options = { %$options, auth => { active => Voxgig::Struct::JTRUE() }, %$opts };
      $keyed = 1;
    }
  }
  return ({ %$options, %over }, $keyed);
}

# Whether this SDK's credential is itself a header named Cookie, which the API
# is then sent in place of the options'.
sub replaced {
  my $keyed = ProjectNameTestRunner::keyed(ProjectNameTestRunner::credential($BEARER),
    ProjectNameTestRunner::RAW());
  my $auth = (ProjectNameTestRunner::scheme_of($keyed) || {})->{auth} || {};
  return ($auth->{in} // '') !~ /\A(?:query|cookie)\z/ && 'cookie' eq lc($auth->{name} // '');
}

# The caller's own cookie, beside which the SDK may place its credential's.
sub cookie_held {
  my ($arrival) = @_;
  return 1 if replaced();
  return scalar grep { "origin-probe=$COOKIE" eq $_ } split /; /, $arrival->{headers}{cookie} // '';
}

sub skip_unkeyed {
  my ($keyed) = @_;
  plan skip_all => ProjectNameTestRunner::UNRAW() unless $keyed;
  return;
}

sub failed {
  my ($err) = @_;
  return defined $err ? "$err" : '';
}

case('direct() with an absolute URL and no base sends the credential to that origin', sub {
  my ($options, $keyed) = credentialed(base => '');
  skip_unkeyed($keyed);
  my $client = ProjectNameSDK->new(ProjectNameTestRunner::at_path($options));
  my $prepared = eval { $client->prepare({ path => bases()->{otherhost} . '/direct', method => 'GET' }) };
  # The URL join keeps a scheme's slashes only where the base has one.
  plan skip_all => 'direct() sends no absolute URL as given here: the URL join drops a slash of its scheme'
    unless bases()->{otherhost} . '/direct' eq ((ref $prepared eq 'HASH' ? $prepared->{url} : undef) // '');
  my $res = $client->direct({ path => bases()->{otherhost} . '/direct', method => 'GET' });
  ok($res->{ok}, 'answered') or diag($JSON->encode({ %$res, err => failed($res->{err}) }));
  my @got = at('other');
  is(scalar(at('api')), 0);
  is(scalar @got, 1);
  is($got[0]{origin}, bases()->{otherhost});
  ok(holds($got[0], $BEARER), 'sent with its credential');
  is($got[0]{headers}{'x-opt'}, $OPT);
  ok(cookie_held($got[0]), 'sent with the caller\'s cookie') or diag($got[0]{headers}{cookie} // 'none');
});

case('direct() with an absolute URL and a base stays on the base origin', sub {
  my ($options) = credentialed(base => bases()->{api});
  my $client = ProjectNameSDK->new(ProjectNameTestRunner::at_path($options));
  $client->direct({ path => bases()->{otherhost} . '/direct', method => 'GET' });
  is(scalar(at('other')), 0);
  is(scalar(at('api')), 1);
});

# Whether a redirect to another origin is followed: only a GET or a HEAD is, without a body.
sub hops {
  my ($arrival) = @_;
  return '' eq $arrival->{body} && $arrival->{method} =~ /\A(?:GET|HEAD)\z/;
}

# Where the SDK places its credential in a header, a redirect carries it.
sub header_held {
  my ($arrival) = @_;
  return scalar grep { 0 <= index($_, $BEARER) } values %{ $arrival->{headers} };
}

case('an operation redirected to its point\'s declared server carries the credential', sub {
  my ($options, $keyed) = credentialed(base => bases()->{api});
  skip_unkeyed($keyed);
  my (undef, $load) = entity($options, [{ url => bases()->{declared} }]);
  move(bases()->{declared} . '/landed');
  my $err = $load->();
  ok(!defined $err, 'loaded') or diag(failed($err));
  my @api = at('api');
  my @got = at('other');
  plan skip_all => 'this SDK places its credential outside the headers, where a redirect\'s Location replaces it'
    if 1 != @api || !header_held($api[0]);
  return is(scalar @got, 0, $JSON->encode([all()])) if !hops($api[0]);
  is(scalar @got, 1);
  is($got[0]{origin} . $got[0]{url}, bases()->{declared} . '/landed');
  ok(header_held($got[0]), 'carried to the declared server');
  ok(cookie_held($got[0]), 'sent with the caller\'s cookie') or diag($got[0]{headers}{cookie} // 'none');
  is($got[0]{headers}{'x-opt'}, $OPT);
});

case('an operation that declares a server goes to it, unless the caller gives a base', sub {
  my ($options, $keyed) = credentialed(%{ baseless() });
  my (undef, $control) = entity({ %$options, base => bases()->{api} });
  my $err = $control->();
  ok(!defined $err, 'the control loaded') or diag(failed($err));
  my $path = (at('api'))[0]{url};
  reset_arrivals();

  my (undef, $load) = entity($options, [{ url => bases()->{declared} }]);
  $err = $load->();
  ok(!defined $err, 'loaded') or diag(failed($err));
  my @got = at('other');
  is(scalar(at('api')), 0, 'sent to the declared server');
  is(scalar @got, 1);
  is($got[0]{origin} . $got[0]{url}, bases()->{declared} . $path);
  ok(holds($got[0], $BEARER), 'sent with its credential') if $keyed;

  reset_arrivals();
  (undef, $load) = entity({ %$options, base => bases()->{api} }, [{ url => bases()->{declared} }]);
  $err = $load->();
  ok(!defined $err, 'loaded with a base') or diag(failed($err));
  is(scalar(at('other')), 0, 'the caller\'s base won');
  is(scalar(at('api')), 1);
  is((at('api'))[0]{url}, $path);
});

# The server variables the API's own base names and leaves empty, each at test
# mode's value: a client that gives no base is refused where one is missing.
sub own_variables {
  my (%more) = @_;
  my $own = $CONFIG->{options} || {};
  my $base = ProjectNameTestRunner::walk($own, ProjectNameTestRunner::path_of('base'));
  my $held = ProjectNameTestRunner::walk($own, ProjectNameTestRunner::path_of('server.variable')) || {};
  my @names = (defined $base && !ref $base ? $base : '') =~ /\{([A-Za-z0-9_]+)\}/g;
  return { (map { ($_ => "test-$_") } grep { '' eq ($held->{$_} // '') } @names), %more };
}

# Options that give no base.
sub baseless {
  my $own = own_variables(@_);
  return %$own ? variables($own) : {};
}

# The method a load goes out by, and the path it adds to its server's own:
# none for a GraphQL one.
sub own_route {
  my (undef, $control) = entity({ base => bases()->{api} . '/control' });
  my $err = $control->();
  ok(!defined $err, 'the control loaded') or diag(failed($err));
  my ($arrival) = at('api');
  my ($route) = ($arrival->{url} // '') =~ m{\A/control(.*)\z}s;
  ok(defined $route, 'the control went below its own base') or diag($arrival->{url} // 'nowhere');
  reset_arrivals();
  return ($arrival->{method} // '', $route // '');
}

sub sent {
  return map { "$_->{method} $_->{origin}$_->{url}" } at('other');
}

sub required {
  my ($err, $name) = @_;
  ok(Scalar::Util::blessed($err) && $err->isa('ProjectNameError'), "refused for $name") or return;
  is($err->{code}, 'server_var_required', $err->{msg});
  ok(0 <= index($err->{msg}, "'$name'"), "names $name");
  ok(0 <= index($err->{msg}, $ProjectNameOption::OPTION{'server.variable'}{path}), 'names the option');
  return;
}

case('a server variable takes the server option, and a call fails where it has no value', sub {
  my ($method, $route) = own_route();

  my $servers = [{ url => bases()->{declared} . '/{ver}', variables => { ver => '' } }];
  my (undef, $load) = entity(baseless(ver => 'v9'), $servers);
  my $err = $load->();
  ok(!defined $err, 'loaded') or diag(failed($err));
  is_deeply([sent()], ["$method " . bases()->{declared} . "/v9$route"]);

  reset_arrivals();
  (undef, $load) = entity(baseless(), $servers);
  required($load->(), 'ver');
  is(scalar(all()), 0, 'no call without its server variable was sent');
});

case('the server variable option\'s own default fills a server, unless the caller sets the option', sub {
  my $entry = $ProjectNameOption::OPTION{'server.variable'};
  plan skip_all => 'this SDK has no server.variable option' unless ref $entry eq 'HASH' && $entry->{active};
  plan skip_all => 'this API\'s own base names a server variable, so a client that sets none is refused'
    if %{ own_variables() };
  my $had = exists $entry->{default};
  my $prior = $entry->{default};
  $entry->{default} = { zone => 'z1' };
  my $ok = eval {
    my ($method, $route) = own_route();
    my $at_zone = sub { ["$method " . bases()->{declared} . "/$_[0]$route"] };
    my $servers = [{ url => bases()->{declared} . '/{zone}', variables => { zone => '' } }];

    my (undef, $load) = entity({}, $servers);
    my $err = $load->();
    ok(!defined $err, 'loaded at the default') or diag(failed($err));
    is_deeply([sent()], $at_zone->('z1'));

    reset_arrivals();
    (undef, $load) = entity(baseless(zone => 'z2'), $servers);
    $err = $load->();
    ok(!defined $err, 'loaded at the caller\'s') or diag(failed($err));
    is_deeply([sent()], $at_zone->('z2'));

    reset_arrivals();
    (undef, $load) = entity(baseless(ver => 'v9'), $servers);
    required($load->(), 'zone');
    is(scalar(all()), 0, 'no call without its server variable was sent');
    1;
  };
  my $died = $@;
  if ($had) { $entry->{default} = $prior } else { delete $entry->{default} }
  die $died unless $ok;
});

case('the check of a request to another origin sits in front of a caller\'s transport and the mock', sub {
  my @mine;
  my $mine = sub {
    my ($fctx, $url, $fetchdef) = @_;
    push @mine, join ' ', $fetchdef->{credentials} // '-', $url, $JSON->encode({ %{ $fetchdef->{headers} } });
    return (response(200, { 'content-type' => 'application/json' }), undef);
  };
  my $built = sub {
    ProjectNameUtilities::mark_bare(bases()->{declared} . '/file',
      { method => 'GET', headers => { range => 'bytes=0-9' } });
  };
  my $supplied = ProjectNameSDK->new(ProjectNameTestRunner::at_path({ base => bases()->{api},
    auth => { active => Voxgig::Struct::JFALSE() }, utility => { fetcher => $mine } }));
  for my $client ($supplied, ProjectNameSDK->test) {
    my $utility = $client->get_utility;
    my $c = $utility->{make_context}->({ opname => 'direct' }, $client->get_root_ctx);
    my $added = $built->();
    $added->{headers}{authorization} = "Bearer $BEARER";
    for my $call ([bases()->{declared} . '/file', $added], [bases()->{otherhost} . '/file', $built->()]) {
      my (undef, $err) = $utility->{fetcher}->($c, @$call);
      refused($call->[0], $err, '', $BEARER);
    }
  }
  is(scalar @mine, 0);
  my $utility = $supplied->get_utility;
  my $c = $utility->{make_context}->({ opname => 'direct' }, $supplied->get_root_ctx);
  answered('guarded', $utility->{fetcher}->($c, bases()->{declared} . '/file', $built->()));
  is_deeply([@mine], ['omit ' . bases()->{declared} . '/file {"range":"bytes=0-9"}']);
});

for my $from (['from a declared server', 1], ['from the base', 0]) {
  my ($label, $declares) = @$from;
  case("redirected elsewhere, or from a point that declares no server, it carries none but the headers option: $label",
    sub {
      my ($options) = credentialed(base => bases()->{api});
      my $servers;
      if ($declares) {
        $servers = [{ url => bases()->{declared} }];
        move(bases()->{otherhost} . '/landed');
      }
      else {
        move(bases()->{declared} . '/landed');
      }
      my (undef, $load) = entity($options, $servers);
      my $err = $load->();
      ok(!defined $err, 'loaded') or diag(failed($err));
      my @got = at('other');
      return is(scalar @got, 0, $JSON->encode([all()])) if !hops((at('api'))[0]);
      is(scalar @got, 1, $JSON->encode([all()]));
      ok(!exists $got[0]{headers}{$_}, "carried no $_") for qw(authorization cookie);
      ok(!holds($got[0], $BEARER), 'carried no credential');
      is($got[0]{headers}{'x-opt'}, $OPT);
    });
}


sub stop {
  return unless defined $CHILD && $$ == $PARENT;
  eval { knock('/~test/stop'); 1 };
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
