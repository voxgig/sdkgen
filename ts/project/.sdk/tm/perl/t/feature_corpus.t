#!perl
# ProjectName SDK feature corpus test
#
# Feature behaviour, driven by the SHARED corpus.
#
# The same route t/primary_utility.t takes for the utilities: language-neutral
# cases in .sdk/test/test.json, executed against THIS generated SDK. The
# feature is the ordinary package, built by the generated config, installed by
# the generated constructor, and driven by a real entity operation. Not a
# miniature of the pipeline, which can only be as right as the miniature.
#
# Everything in a case is data. The one piece perl writes for itself is
# turning scripted responses into a fetcher, through the documented
# `utility.fetcher` override.

use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Cwd ();
use Scalar::Util ();
use Time::HiRes ();
use JSON::PP ();

use ProjectNameSDK;
require(Cwd::abs_path("$FindBin::Bin/runner.pm"));

my $OPTION = ProjectNameSchema::option();

my $TEST_JSON = Cwd::abs_path("$FindBin::Bin/../SDKREL/.sdk/test/test.json");

unless (defined $TEST_JSON && -e $TEST_JSON) {
  plan skip_all => 'test.json corpus not found';
}

# Features with a corpus section are read from the corpus itself (see the
# loop below), so a project-authored section - a custom feature added under
# .sdk/test/feature/ - runs without editing this file. An SDK generated
# without a listed feature still skips, not fails.

# The standard operation names, in the order the runner prefers them.
my @FEATURE_CORPUS_OPS = qw(load list create update patch remove);

my $DIRECT = { key => 'direct', accessor => '', entity => '', op => 'direct' };

my $CORPUS = do {
  open my $fh, '<', $TEST_JSON or die "cannot read $TEST_JSON: $!";
  local $/;
  my $raw = <$fh>;
  close $fh;
  Voxgig::Struct::parse_json($raw);
};

# A corpus with no `feature` section is a SKIP, not a failure. Each
# project carries its OWN materialised copy of .sdk/test/test.json, so a
# project scaffolded before the section existed legitimately has no cases
# to run - and a hard assertion here turned that into a red suite in every
# SDK on the fleet, for a corpus the project had simply not re-pulled yet.
# The strict check belongs where the corpus is CONTROLLED: sdkgen's own
# end-to-end lane supplies one and requires the cases to actually run.
unless (defined $CORPUS->{feature}) {
  plan skip_all => "this project's test.json has no `feature` section - re-scaffold the "
    . 'project with the current create-sdkgen to add it';
}
ok(defined $CORPUS->{feature}, 'the corpus carries a feature section');


# A scripted transport built from a case's `res` list. Responses are consumed
# in order and the last one repeats, so a case that does not care how many
# attempts happen need only declare one.
#
# Returns the shape the real fetcher returns: a (response, err) PAIR, with the
# parsed body behind a `json` coderef and `body` as the raw string. A script
# that only set `body` would look like an empty result, which reads as a
# feature defect rather than a mis-shaped script. Each URL it is sent is kept
# in `$sent`, the time it was sent in `$at`, and its method, headers and body
# in `$got`; a `cut` response is one whose body stops before its end.
sub scripted_fetcher {
  my ($res, $sent, $at, $got) = @_;
  $sent ||= [];
  $at ||= [];
  $got ||= [];
  my $n = -1;
  return sub {
    my ($ctx, $fullurl, $fetchdef) = @_;
    $n++;
    push @$sent, $fullurl;
    my $def = ref $fetchdef eq 'HASH' ? $fetchdef : {};
    push @$got, { 'method' => $def->{method}, 'headers' => { %{ $def->{headers} || {} } },
      'body' => $def->{body} };
    push @$at, Time::HiRes::time() * 1000;
    my $spec = {};
    if (ref $res eq 'ARRAY' && @$res) {
      my $i = $n >= scalar(@$res) ? scalar(@$res) - 1 : $n;
      $spec = $res->[$i] || {};
    }

    # A delay answers that many ms later: this transport cannot be stopped.
    Time::HiRes::sleep($spec->{delay} / 1000) if defined $spec->{delay};

    if (($spec->{throw} || 0) eq '1' || (defined $spec->{throw} && $spec->{throw})) {
      return (undef, 'scripted transport failure');
    }

    my $status = defined $spec->{status} ? int($spec->{status}) : 200;
    my $body = defined $spec->{body} ? $spec->{body} : {};

    if ($spec->{cut}) {
      my $raw = Voxgig::Struct::jsonify($body, { indent => 0 });
      return ({
        'status'     => $status,
        'statusText' => ($status < 400 ? 'OK' : 'ERR'),
        'headers'    => { %{ $spec->{headers} || {} } },
        'json'       => sub { undef },
        'body'       => substr($raw, 0, int(length($raw) / 2)),
        'unreadable' => 1,
      }, undef);
    }

    return ({
      'status'     => $status,
      'statusText' => ($status < 400 ? 'OK' : 'ERR'),
      'headers'    => { %{ $spec->{headers} || {} } },
      'json'       => sub { $body },
      'body'       => Voxgig::Struct::jsonify($body, { indent => 0 }),
    }, undef);
  };
}


# Where this SDK sets an option a case names, and a value at a path: the
# runner's, which construction and the other suites share.
sub path_of { return ProjectNameTestRunner::path_of(@_) }

sub place { return ProjectNameTestRunner::place(@_) }


# A case names an option by its id, or a path it was set at, and may give it
# in an earlier form (D36): each is placed where this SDK sets it, before
# tokens are read, so a token stays as the case wrote it.
sub translated {
  my ($kase) = @_;
  my %given = %{ $kase->{options} || {} };
  delete $given{feature};
  $given{feature} = $kase->{feature} if defined $kase->{feature};
  my $options = ProjectNameTestRunner::translated(\%given);
  my @keys = split /\./, path_of('feature');
  my $last = pop @keys;
  my $holder = $options;
  $holder = Voxgig::Struct::ismap($holder) ? $holder->{$_} : undef for @keys;
  my $feature = Voxgig::Struct::ismap($holder) ? delete $holder->{$last} : undef;
  return { %$kase, 'options' => $options, 'feature' => $feature };
}


# A case's features, and off where the case does not name it: the mock
# transport, so test mode answers from the case's script, and each feature the
# project starts for every client.
sub scripted {
  my ($opts, $feature) = @_;
  my $listed = !defined $feature || Voxgig::Struct::islist($feature);
  my %named = map { $_ => 1 } $listed
    ? map { Voxgig::Struct::ismap($_) ? ($_->{name} // '') : () } @{ $feature || [] } : keys %$feature;
  my $no = Voxgig::Struct::JFALSE();
  my %off;
  for my $name (sort keys %{ ProjectNameConfig::make_config()->{feature} || {} }) {
    next if $named{$name} || !('test' eq $name ? $listed : ProjectNameTestRunner::turned_on({}, $name));
    my $path = path_of("feature.$name.active");
    my $own = path_of('feature') . ".$name.";
    if (0 == index $path, $own) { place(\%off, "$name." . substr($path, length $own), $no) }
    else { place($opts, $path, $no) }
  }
  if (%off) {
    $feature = $listed ? [ @{ $feature || [] }, map { +{ 'name' => $_, %{ $off{$_} } } } sort keys %off ]
      : { %$feature, %off };
  }
  place($opts, path_of('feature'), $feature, 1) if defined $feature;
  return;
}


# Build a client the way a caller would, in test mode, so a required server
# variable becomes test-<name>.
sub build_client {
  my ($kase, $sent, $at, $got) = @_;
  # A case's `options` are client options beside its features: a credential,
  # a seam, even `test` itself. A key a token became is a dotted path.
  my $opts = {};
  place($opts, path_of('test.active'), Voxgig::Struct::JTRUE());
  my $given = {};
  place($given, $_, $kase->{options}{$_}) for sort keys %{ $kase->{options} || {} };
  extended($given);
  $opts = { %$opts, %$given };
  server_variables($opts);
  scripted($opts, $kase->{feature});
  place($opts, path_of('utility'),
    { 'fetcher' => scripted_fetcher($kase->{res}, $sent, $at, $got) }, 1);
  # Outside test mode each required option is set, but the one a refusal names.
  my ($left) = ($kase->{refused} // '') =~ /the (\S+) option is required/;
  return ProjectNameSDK->new(ProjectNameTestRunner::filled($opts, $left));
}


# A live client is refused without a server variable its base URL names and
# the API leaves empty, so each one a case leaves out takes test mode's value.
sub server_variables {
  my ($opts) = @_;
  my $at = sub {
    my ($node, $path) = @_;
    $node = Voxgig::Struct::ismap($node) ? $node->{$_} : undef for split /\./, $path;
    return $node;
  };
  my $unset = sub { !defined $_[0] || '' eq $_[0] };
  my $live = $at->($opts, path_of('test.active'));
  return unless defined $live && !$live;
  my $own = ProjectNameConfig::make_config()->{options} || {};
  my $base = $at->($opts, path_of('base')) // $at->($own, path_of('base'));
  for my $name ((defined $base && !ref $base ? $base : '') =~ /\{([A-Za-z0-9_]+)\}/g) {
    my $path = path_of('server.variable') . '.' . $name;
    place($opts, $path, 'test-' . $name)
      if $unset->($at->($opts, $path)) && $unset->($at->($own, $path));
  }
}


# Every operation this SDK declares, in a stable order.
#
# The corpus cannot name an entity - it is shared by SDKs with none in common
# - so the runner finds them here. An entity accessor is a capitalised client
# method whose result answers get_name.
sub candidates {
  my ($client) = @_;
  my %found;

  my $pkg = ref $client;
  no strict 'refs';
  for my $sym (sort keys %{"${pkg}::"}) {
    next unless $sym =~ /^[A-Z]/;
    next unless defined &{"${pkg}::${sym}"};
    my $ent = eval { $client->$sym() };
    next unless defined $ent && Scalar::Util::blessed($ent);
    next unless $ent->can('get_name');
    my $entname = eval { $ent->get_name };
    next unless defined $entname && length $entname;
    $found{$entname} = [$sym, $ent];
  }
  use strict 'refs';

  my @out;
  for my $entname (sort keys %found) {
    my ($accessor, $ent) = @{ $found{$entname} };
    for my $opname (@FEATURE_CORPUS_OPS) {
      next unless $ent->can($opname);
      push @out, {
        key      => "$entname.$opname",
        accessor => $accessor,
        op       => $opname,
      };
    }
  }

  my %safe = (list => 0, load => 1);
  return sort {
    ($safe{ $a->{op} } // 2) <=> ($safe{ $b->{op} } // 2)
      || $a->{key} cmp $b->{key}
  } @out;
}


sub invoke {
  my ($client, $op, $ctrl, $args) = @_;
  my $acc = $op->{accessor};
  my $fn  = $op->{op};
  my $ent = $client->$acc();
  return $ent->$fn({ %{ $args || {} } }, $ctrl);
}


# The method and the path of the request an operation sends against a plain 200
# with no feature active; neither where the call does not complete.
sub request_sent {
  my ($cand, $args) = @_;
  my (@sent, @got);
  return () unless eval { invoke(build_client({}, \@sent, undef, \@got), $cand, {}, $args); 1 };
  return () unless @got;
  my ($path) = $sent[0] =~ m{\A([^?#]*?)/*(?:[?#]|\z)};
  return ($got[0]{method}, $path);
}


# Whether a write to one path drops what a cache holds of another: the same
# path, one below it, or its parent.
sub drops {
  my ($write, $path) = @_;
  my ($parent) = $write =~ m{\A(.*)/};
  return $path eq $write || 0 == index($path, "$write/") || $path eq ($parent // '');
}


my %ITEM_ARGS = (id => 'corpus-item');

# A write of the read's entity (#ITEM) that completes when driven with
# %ITEM_ARGS. In a case with a cache, it drops the read.
sub usable_item {
  my ($read, $cached) = @_;
  for my $cand (candidates(build_client({}))) {
    next unless $cand->{accessor} eq $read->{accessor} && grep { $_ eq $cand->{op} } qw(update patch remove);
    my ($method, $path) = request_sent($cand, \%ITEM_ARGS);
    next unless defined $method && 'GET' ne $method;
    return $cand if !$cached || drops($path, $read->{path});
  }
  return undef;
}


sub in_each {
  my ($val, $lists) = @_;
  for my $list (@$lists) {
    return 0 unless grep { $_ eq $val } @$list;
  }
  return 1;
}


# Pick operations by DRIVING them. Declared operations are not all callable
# with no arguments, and a case failing for that reason would read as a
# feature defect. So would one driving an op that a feature of the case does
# not act on.
sub usable_ops {
  my ($want, $acts, $fits) = @_;
  my @picked;
  my $probe = build_client({});
  for my $cand (candidates($probe)) {
    next unless in_each($cand->{op}, $acts->{ops});
    next if $acts->{numbered} && !pages_by_number($probe, $cand);
    next if $acts->{whole} && !answers_whole($probe, $cand);
    my ($method, $path) = request_sent($cand);
    next unless defined $method && in_each($method, $acts->{methods});
    next if $fits && !$fits->($cand, $path);
    push @picked, $cand;
    last if scalar(@picked) >= $want;
  }
  return @picked;
}


# Replace #OPn throughout a case, keys included.
sub resolve {
  my ($node, $tokens) = @_;
  if (ref $node eq 'ARRAY') {
    return [ map { resolve($_, $tokens) } @$node ];
  }
  if (ref $node eq 'HASH') {
    my %out;
    for my $k (keys %$node) {
      $out{ resolve($k, $tokens) } = resolve($node->{$k}, $tokens);
    }
    return \%out;
  }
  if (!ref $node && defined $node) {
    my $out = $node;
    for my $tok (keys %$tokens) {
      my $q = quotemeta $tok;
      $out =~ s/$q/$tokens->{$tok}/g;
    }
    return $out;
  }
  return $node;
}


# A read and a write of one entity (#READ, #WRITE), a read being sent as a GET
# and a write as anything else. In a case with a cache, the write drops the read.
sub usable_pair {
  my ($cached) = @_;
  my @reads;
  for my $cand (candidates(build_client({}))) {
    my $reading = (grep { $_ eq $cand->{op} } qw(list load)) ? 1 : 0;
    my @own = grep { $_->{accessor} eq $cand->{accessor} } @reads;
    next unless $reading || (@own && grep { $_ eq $cand->{op} } qw(create update patch remove));
    my ($method, $path) = request_sent($cand);
    next unless defined $method && $reading == ('GET' eq $method ? 1 : 0);
    my $op = { %$cand, path => $path };
    if ($reading) {
      push @reads, $op;
      next;
    }
    my ($read) = grep { !$cached || drops($path, $_->{path}) } @own;
    return { read => $read, write => $op, item => usable_item($read, $cached) } if $read;
  }
  return undef;
}


# #OTHER: an operation of another entity, one that every feature of the case
# acts on. In a case with a cache, the write of the pair drops nothing of it.
sub usable_other {
  my ($pair, $acts, $cached) = @_;
  my ($other) = usable_ops(1, $acts, sub {
    my ($cand, $path) = @_;
    return $cand->{accessor} ne $pair->{read}{accessor}
      && !($cached && drops($pair->{write}{path}, $path));
  });
  return $other;
}


# An operation's endpoints, read from the client's config.
sub points_of {
  my ($client, $op) = @_;
  my ($entity, $opname) = split /\./, $op->{key}, 2;
  my $node = $client->{_rootctx}{config};
  for my $key ('entity', $entity, 'op', $opname, 'points') {
    $node = ref $node eq 'HASH' ? $node->{$key} : undef;
  }
  return ref $node eq 'ARRAY' ? @$node : ();
}

sub action_of {
  my ($point) = @_;
  my $select = ref $point eq 'HASH' && ref $point->{select} eq 'HASH' ? $point->{select} : {};
  return ($select->{'$action'}, ref $select->{exist} eq 'ARRAY' ? $select->{exist} : []);
}


# #ACTION and #ACTNAME: an operation with an action every endpoint carrying it
# needs a field for. An operation's only endpoint is taken without that check.
sub usable_action {
  my $probe = build_client({});
  for my $cand (candidates($probe)) {
    my @points = points_of($probe, $cand);
    next if 2 > @points;
    for my $point (@points) {
      my ($name) = action_of($point);
      next unless defined $name && !ref $name && length $name;
      my $every = !grep {
        my ($act, $exist) = action_of($_);
        defined $act && $act eq $name && !@$exist
      } @points;
      return [$cand, $name] if $every;
    }
  }
  return undef;
}


# #ALT and #ACCEPT: an operation whose one endpoint declares a response type
# beside its first, driven as usable_ops drives an op.
sub usable_alt {
  my $probe = build_client({});
  for my $cand (candidates($probe)) {
    my @points = points_of($probe, $cand);
    next unless 1 == scalar(@points);
    my $alts = ((ref $points[0]{response} eq 'HASH') ? $points[0]{response}{alternatives} : undef) || [];
    my $accept = ref $alts eq 'ARRAY' && @$alts && ref $alts->[0] eq 'HASH' ? $alts->[0]{media} : undef;
    next unless defined $accept && length $accept;
    next unless eval { invoke(build_client({}), $cand, {}); 1 };
    return [$cand, $accept];
  }
  return undef;
}


# Each option written #SINK or #FAILSINK becomes a coderef keeping what it is
# called with in `$sunk`; #FAILSINK then dies.
sub sinks {
  my ($node, $sunk) = @_;
  if (!ref $node && defined $node && ($node eq '#SINK' || $node eq '#FAILSINK')) {
    my $fail = $node eq '#FAILSINK';
    return sub {
      push @$sunk, $_[0];
      die "corpus sink failure\n" if $fail;
      return;
    };
  }
  return [ map { sinks($_, $sunk) } @$node ] if ref $node eq 'ARRAY';
  return { map { $_ => sinks($node->{$_}, $sunk) } keys %$node } if ref $node eq 'HASH';
  return $node;
}


# The cases of `paging` name the page and the cursor in their usual way and start
# at page 1. A model or a project can name them otherwise, so the options do.
sub from_page_one {
  my ($features) = @_;
  return $features unless ref $features eq 'ARRAY';
  my %usual = (start => 1, param => { page => 'page', cursor => 'cursor' });
  return [ map { ref $_ eq 'HASH' && 'paging' eq ($_->{name} // '') ? { %usual, %$_ } : $_ } @$features ];
}


# A `refused` case builds no client: construction fails, naming the text.
sub refusal {
  my ($kase, $label) = @_;
  my $built = eval {
    build_client({ feature => sinks($kase->{feature}, []), options => $kase->{options},
      refused => $kase->{refused} });
    1;
  };
  my $err = "$@";
  ok(!$built, "$label: the client is refused") or return;
  ok(index($err, $kase->{refused}) >= 0, "$label: the refusal names $kase->{refused}")
    or diag("refused with: $err");
  return;
}


# Read one operation through the entity's stream; how many it yields.
sub stream_items {
  my ($client, $op, $ctrl, $args) = @_;
  my $acc = $op->{accessor};
  my $next = $client->$acc()->stream($op->{op}, { %{ $args || {} } }, { ctrl => $ctrl });
  my $items = 0;
  $items++ while defined $next->();
  return $items;
}


# #HMAC: a declared scheme that signs, sent alone; where the case carries
# `format`, one that signs with exactly that compiled format.
sub signing_scheme {
  my ($client, $format) = @_;
  my $json = JSON::PP->new->canonical;
  my $config = $client->{_rootctx}{config};
  my %alone = map { (($_->{scheme}[0]{name} // '') => 1) }
    grep { 'HASH' eq ref $_ && 'ARRAY' eq ref $_->{scheme} && 1 == @{ $_->{scheme} } } @{ $config->{sets} || [] };
  my ($found) = grep {
    'hmac' eq ($_->{kind} // '')
      && ('ARRAY' ne ref $config->{sets} || $alone{ $_->{name} // '' })
      && (!defined $format || $json->encode($_->{hmac}) eq $json->encode($format))
  } @{ $config->{schemes} || [] };
  return $found;
}


# The other scheme tokens: the first declared scheme of the kind that a set
# sends alone, read from the sets, where a scheme that refreshes its token has its
# own kind.
my @KIND_TOKENS = (['#APIKEY', 'apikey'], ['#BEARER', 'bearer'], ['#BASIC', 'basic'],
  ['#CLIENT', 'client'], ['#REFRESH', 'refresh']);

my @SCHEME_TOKENS = ((map { $_->[0] } @KIND_TOKENS), '#HMAC');

sub sets_of {
  my ($client) = @_;
  my $sets = $client->{_rootctx}{config}{sets};
  return grep { Voxgig::Struct::ismap($_) } @{ 'ARRAY' eq ref $sets ? $sets : [] };
}

sub scheme_tokens {
  my ($client, $format) = @_;
  my @alone = map { $_->{scheme}[0] }
    grep { 'ARRAY' eq ref $_->{scheme} && 1 == @{ $_->{scheme} } } sets_of($client);
  my %tokens;
  for my $pair (@KIND_TOKENS) {
    my ($scheme) = grep { $pair->[1] eq ($_->{kind} // '') } @alone;
    $tokens{ $pair->[0] } = $scheme->{name} if $scheme;
  }
  my $signing = signing_scheme($client, $format);
  $tokens{'#HMAC'} = $signing->{name} if $signing;
  return \%tokens;
}


# Every scheme a set sends, once.
sub declared_schemes {
  my ($client) = @_;
  my %seen;
  return [ grep { !$seen{ $_->{name} // '' }++ }
    map { @{ 'ARRAY' eq ref $_->{scheme} ? $_->{scheme} : [] } } sets_of($client) ];
}


# A case's `credential` gives values by scheme token and slot, each set by the
# id of the option the slot binds; or names the first token whose scheme binds
# no option for a slot the case gives.
sub credential_options {
  my ($client, $credential, $tokens) = @_;
  my %options;
  my $schemes = declared_schemes($client);
  for my $tok (sort keys %{ Voxgig::Struct::ismap($credential) ? $credential : {} }) {
    my ($scheme) = grep { defined $tokens->{$tok} && $tokens->{$tok} eq ($_->{name} // '') } @$schemes;
    my $slots = $credential->{$tok};
    for my $slot (sort keys %{ Voxgig::Struct::ismap($slots) ? $slots : {} }) {
      my $id = $scheme && Voxgig::Struct::ismap($scheme->{slot}) ? $scheme->{slot}{$slot} : undef;
      return (\%options, $tok) unless defined $id && !ref $id;
      $options{$id} = $slots->{$slot};
    }
  }
  return (\%options, undef);
}


# A case with `required: true` runs only where a client made without its
# credential is refused: a set lists one, and no feature the model switches on
# supplies it later. With `required: false`, only where the sets list none.
sub required_lacking {
  my ($client, $kase) = @_;
  return undef unless Voxgig::Struct::is_jbool($kase->{required});
  my @sets = sets_of($client);
  my $listed = grep { 'ARRAY' eq ref $_->{credential} && @{ $_->{credential} } } @sets;
  my $supplied = grep { ProjectNameTestRunner::turned_on({}, $_) } qw(secrets station);
  if (${ $kase->{required} }) {
    return $listed && !$supplied ? undef : 'a credential the project requires';
  }
  return @sets && !$listed ? undef : 'a credential the project does not require';
}


sub unescaped {
  my ($text) = @_;
  $text = '' unless defined $text;
  $text =~ tr/+/ /;
  $text =~ s/%([0-9A-Fa-f]{2})/chr(hex($1))/ge;
  return $text;
}

sub header_of {
  my ($headers, $name) = @_;
  my ($key) = grep { lc($_) eq lc($name) } sort keys %{ Voxgig::Struct::ismap($headers) ? $headers : {} };
  return defined $key ? $headers->{$key} : undef;
}


# What a request carries where a scheme places its credential: a header,
# query parameter or cookie by name, or the header a signature goes in.
sub carried {
  my ($url, $headers, $scheme) = @_;
  my $signs = 'hmac' eq ($scheme->{kind} // '');
  my $auth = Voxgig::Struct::ismap($scheme->{auth}) ? $scheme->{auth} : {};
  my $where = $signs ? 'header' : ($auth->{in} // 'header');
  my $name = $signs ? ((Voxgig::Struct::ismap($scheme->{hmac}) ? $scheme->{hmac}{header} : undef) // '')
    : ($auth->{name} // 'Authorization');
  my @found;
  if ('query' eq $where) {
    my (undef, $query) = split /\?/, (($url // '') =~ s/#.*\z//sr), 2;
    for my $pair (split /&/, $query // '') {
      my ($k, $v) = map { unescaped($_) } split /=/, $pair, 2;
      push @found, $v if $k eq $name;
    }
  }
  elsif ('cookie' eq $where) {
    my $cookie = header_of($headers, 'cookie');
    @found = map { substr($_, length($name) + 1) } grep { 0 == index($_, "$name=") }
      map { s/\A\s+|\s+\z//gr } split /;/, (defined $cookie ? "$cookie" : '');
  }
  else {
    my $have = header_of($headers, $name);
    @found = ("$have") if defined $have;
  }
  my @held = grep { '' ne $_ } @found;
  return @held ? join(', ', @held) : undef;
}


sub formed {
  my ($scheme, $value) = @_;
  my $auth = Voxgig::Struct::ismap($scheme->{auth}) ? $scheme->{auth} : {};
  my $prefix = 'header' eq ($auth->{in} // 'header') && defined $auth->{prefix} && !ref $auth->{prefix}
    ? $auth->{prefix} : '';
  return '' eq $prefix ? $value : "$prefix $value";
}


# A body stated as a map is compared as the map the request's body encodes,
# by the content type it names.
sub decoded {
  my ($headers, $body) = @_;
  my $text = defined $body && !ref $body ? $body : '';
  my $type = header_of($headers, 'content-type');
  if (defined $type && "$type" =~ m{\Aapplication/x-www-form-urlencoded\b}i) {
    my %map;
    for my $pair (split /&/, $text) {
      my ($k, $v) = map { unescaped($_) } split /=/, $pair, 2;
      $map{$k} = $v;
    }
    return \%map;
  }
  my $parsed = eval { JSON::PP->new->decode($text) };
  return defined $parsed ? $parsed : $body;
}


# A token endpoint scripted as the case's own `res` scripts the API. A feature
# asks it through system.fetch, beneath the transport.
sub exchange_fetch {
  my ($res, $sent, $got) = @_;
  my $answer = scripted_fetcher($res || [{ 'status' => 200, 'body' => {} }], $sent, [], $got);
  return sub { my ($url, $fetchdef) = @_; return $answer->(undef, $url, $fetchdef) };
}


# An `extend` entry a case names becomes a feature of that name whose stages
# do nothing, as an instance a caller extends the client with.
sub extended {
  my ($given) = @_;
  my @keys = split /\./, path_of('extend');
  my $last = pop @keys;
  my $holder = $given;
  $holder = Voxgig::Struct::ismap($holder) ? $holder->{$_} : undef for @keys;
  return unless Voxgig::Struct::ismap($holder) && 'ARRAY' eq ref $holder->{$last};
  $holder->{$last} = [ map {
    my $entry = $_;
    if ('HASH' eq ref $entry && defined $entry->{name} && !ref $entry->{name}) {
      my $feature = ProjectNameBaseFeature->new;
      $feature->{version} = '0.0.0';
      $feature->{$_} = $entry->{$_} for keys %$entry;
      $feature;
    }
    else {
      $entry;
    }
  } @{ $holder->{$last} } ];
  return;
}


# Each request a case expects, in order: its path, its whole query, the
# headers it names, matched in any case and null where one must be absent,
# its body, and the credential each scheme it names places. A path is
# compared without its leading slash, which an SDK with no base omits.
sub check_sent {
  my ($sent, $got, $expect, $label, $schemes) = @_;
  $schemes ||= [];
  is(scalar(@$sent), scalar(@$expect), "$label: requests sent")
    or diag(join(' | ', @$sent));
  for my $i (0 .. $#$expect) {
    my $want = $expect->[$i];
    my ($path, $rawquery) = split /\?/, ($sent->[$i] // '') =~ s{\A(?:[a-z][a-z0-9+.-]*:)?//[^/?#]*}{}ir, 2;
    if (defined $want->{path}) {
      is($path =~ s{\A/+}{}r, $want->{path} =~ s{\A/+}{}r, "$label: request $i path");
    }
    if (defined $want->{query}) {
      my %query;
      for my $pair (split /&/, $rawquery // '') {
        my ($k, $v) = map { my $t = $_ // ''; $t =~ tr/+/ /; $t =~ s/%([0-9A-Fa-f]{2})/chr(hex($1))/ge; $t }
          split /=/, $pair, 2;
        $query{$k} = $v;
      }
      is_deeply(\%query, $want->{query}, "$label: request $i query");
    }
    for my $hname (sort keys %{ $want->{headers} || {} }) {
      my ($key) = grep { lc($_) eq lc($hname) } keys %{ $got->[$i]{headers} };
      my $value = $want->{headers}{$hname};
      is(defined $key ? $got->[$i]{headers}{$key} : undef,
        Voxgig::Struct::is_jnull($value) ? undef : $value, "$label: request $i header $hname");
    }
    if (defined $want->{body}) {
      if (ref $want->{body}) {
        is_deeply(decoded($got->[$i]{headers}, $got->[$i]{body}), $want->{body}, "$label: request $i body");
      }
      else {
        is($got->[$i]{body}, $want->{body}, "$label: request $i body");
      }
    }
    next unless exists $want->{credential};

    # null: no declared scheme's place carries anything.
    my $named = $want->{credential};
    my @each = !defined $named || Voxgig::Struct::is_jnull($named)
      ? map { [$_->{name}, undef] } @$schemes
      : map { [$_, $named->{$_}] } sort keys %$named;
    for my $pair (@each) {
      my ($sname, $value) = @$pair;
      my ($scheme) = grep { ($_->{name} // '') eq ($sname // '') } @$schemes;
      ok(defined $scheme, "$label: request $i names a declared scheme, " . ($sname // '')) or next;
      my $has = carried($sent->[$i], $got->[$i]{headers}, $scheme);
      if (Voxgig::Struct::is_jbool($value) && ${$value}) {
        ok(defined $has, "$label: request $i carries a credential for $sname");
      }
      else {
        is($has, !defined $value || Voxgig::Struct::is_jnull($value) ? undef : formed($scheme, "$value"),
          "$label: request $i credential for $sname");
      }
    }
  }
  return;
}


# One step: it may wait before its call, may add request headers for its
# call, may cancel its call `cancel` ms after it starts, and may pass `args`
# as the operation's first argument. A `stream` step reads the operation
# through stream, and `items` is how many it yields. The call must settle
# `within` ms of its start.
sub step_call {
  my ($client, $op, $step, $ctrl) = @_;
  Time::HiRes::sleep($step->{wait} / 1000) if defined $step->{wait};
  my $started = Time::HiRes::time();
  if (defined $step->{cancel}) {
    my $deadline = $started + $step->{cancel} / 1000;
    $ctrl = { %{ $ctrl || {} }, signal => sub { Time::HiRes::time() >= $deadline } };
  }
  my $ok = eval { step_once($client, $op, $step, $ctrl); 1 };
  my $err = $@;
  my $took = int((Time::HiRes::time() - $started) * 1000);
  die "$op->{key}: settled after $took ms, want within $step->{within} ms\n"
    if defined $step->{within} && $took > $step->{within};
  die $err unless $ok;
  return;
}

sub step_once {
  my ($client, $op, $step, $ctrl) = @_;
  # A `direct` step is a raw request, which fails unless it answers 2xx.
  if (Voxgig::Struct::ismap($step->{direct})) {
    my $res = $client->direct({ %{ $step->{direct} }, ctrl => $ctrl });
    die($res->{err} // 'direct: ' . ($res->{status} // '') . "\n") unless $res->{ok};
    return $res;
  }
  my $args = Voxgig::Struct::ismap($step->{args}) ? $step->{args} : {};
  if ($step->{stream}) {
    my $items = stream_items($client, $op, $ctrl, $args);
    is($items, $step->{items}, "$op->{key}: items streamed") if defined $step->{items};
    return $items;
  }
  # A step's headers are its call's own, passed through the control.
  $ctrl = { %{ $ctrl || {} },
    'headers' => { %{ ($ctrl || {})->{headers} || {} }, %{ $step->{headers} } } }
    if Voxgig::Struct::ismap($step->{headers});
  return invoke($client, $op, $ctrl, $args);
}


# The highest #OPn a case mentions.
sub tokens_used {
  my ($kase) = @_;
  my $json = Voxgig::Struct::stringify($kase);
  my $max = 0;
  while ($json =~ /#OP(\d+)/g) {
    $max = $1 if $1 > $max;
  }
  return $max;
}


sub member {
  my ($actual, $key) = @_;
  return (undef, 0) unless defined $actual;
  if (ref $actual eq 'HASH' || Scalar::Util::blessed($actual)) {
    return ($actual->{$key}, 1) if exists $actual->{$key};
  }
  return (undef, 0);
}


# A step with `together: N` is N calls. Perl runs one call at a time, so
# they go in turn; each call's error, or undef, is returned.
sub calls {
  my ($client, $op, $step, $ctrl) = @_;
  my @errs;
  for (1 .. ($step->{together} || 1)) {
    my $ok = eval { step_call($client, $op, $step, $ctrl); 1 };
    push @errs, $ok ? undef : ($@ || 'failed');
  }
  return @errs;
}


# The most requests seen in any window of `ms`.
sub busiest {
  my ($sent, $ms) = @_;
  my $most = 0;
  for my $from (@$sent) {
    my $n = grep { $from <= $_ && $_ < $from + $ms } @$sent;
    $most = $n if $n > $most;
  }
  return $most;
}


# Assert that `actual` contains `expect`, recursively. Cases assert only the
# fields they are about, so a full deep comparison would force every case to
# restate the whole record.
sub subset {
  my ($actual, $expect, $path) = @_;

  if (ref $expect eq 'HASH') {
    for my $k (sort keys %$expect) {
      my ($got, $found) = member($actual, $k);
      ok($found, "$path.$k exists") or next;
      subset($got, $expect->{$k}, "$path.$k");
    }
    return;
  }

  if (ref $expect eq 'ARRAY') {
    ok(ref $actual eq 'ARRAY' && scalar(@$actual) == scalar(@$expect),
      "$path has " . scalar(@$expect) . ' item(s)') or return;
    subset($actual->[$_], $expect->[$_], "$path\[$_\]") for 0 .. $#$expect;
    return;
  }

  # JSON true/false parse to a blessed Voxgig::Struct::Bool, and perl's own
  # booleans are a bare 1 or ''. Compare truth, not spelling: stringified,
  # those two are 'true' and '1' and would never match.
  if (Voxgig::Struct::is_jbool($expect)) {
    is(($actual ? 1 : 0), ($expect ? 1 : 0), "$path is $expect");
    return;
  }

  if (!ref $expect && defined $expect && Scalar::Util::looks_like_number($expect)) {
    ok(!ref $actual && defined $actual && Scalar::Util::looks_like_number($actual),
      "$path is a number") or return;
    # Money is float arithmetic; compare with a tolerance far below any amount
    # a case states.
    ok(abs($actual - $expect) < 1e-9, "$path == $expect (got "
      . (defined $actual ? $actual : 'undef') . ')');
    return;
  }

  is($actual, $expect, $path);
}


# #WAS and #NOW: a former path of one option alone, and the path that option
# is set at now; #RETIRED: an option that is retired; #REQUIRED: a required one
# that a test client, which is refused for none, starts without. Each is one a
# case's options can hold: none is in the feature or utility map, which its
# client is given whole.
sub option_tokens {
  my @whole = (path_of('feature'), path_of('utility'));
  my $held = sub { my ($path) = @_; !grep { $path eq $_ || 0 == index($path, "$_.") } @whole };
  my @entries = map { $OPTION->{$_} } sort keys %$OPTION;
  my $sole = sub {
    my ($path) = @_;
    $held->($path) && 1 == grep { my $e = $_; $e->{active} && grep { $_ eq $path } @{ $e->{was} || [] } } @entries;
  };
  my %tokens;
  my ($moved) = grep { $_->{active} && $held->($_->{path}) && grep { $sole->($_) } @{ $_->{was} || [] } } @entries;
  @tokens{ '#WAS', '#NOW' } = ((grep { $sole->($_) } @{ $moved->{was} })[0], $moved->{path}) if $moved;
  my ($retired) = grep { defined $_->{retired} && $held->($_->{path}) } @entries;
  $tokens{'#RETIRED'} = $retired->{path} if $retired;
  my $start = ProjectNameSDK->test->options;
  my ($required) = grep {
    $_->{active} && $_->{required} && !defined $_->{feature} && $held->($_->{path})
      && '' eq (ProjectNameTestRunner::walk($start, $_->{path}) // '')
  } @entries;
  $tokens{'#REQUIRED'} = $required->{path} if $required;
  return \%tokens;
}


# One case of any section: refused at construction, or its steps run against a
# client of its options, then what it expects of the requests, the sink and,
# for a feature section, the feature's own record.
sub run_case {
  my ($kase, $by_key, $label, $name) = @_;
  if (defined $kase->{refused}) {
    refusal($kase, $label);
    return;
  }

  my $sent = [];
  my @at;
  my $got = [];
  my $sunk = [];
  my $xsent = [];
  my $xgot = [];
  my $options = { %{ $kase->{options} || {} } };
  place($options, path_of('system.fetch'), exchange_fetch($kase->{exchange}{res}, $xsent, $xgot))
    if Voxgig::Struct::ismap($kase->{exchange});
  my $client = build_client({ %$kase, options => $options,
    feature => from_page_one(sinks($kase->{feature}, $sunk)) }, $sent, \@at, $got);
  my $schemes = declared_schemes($client);

  # A case-level ctrl is one control object every step shares.
  my $shared = $kase->{ctrl};
  for my $step (@{ $kase->{op} || [] }) {
    my $op = defined $step->{direct} ? $DIRECT : $by_key->{ $step->{op} // '' };
    ok(defined $op, "$label: operation " . ($step->{op} // '') . ' is known') or next;
    my $ctrl = $step->{ctrl} || $shared || {};
    my $wanterr = $step->{err};

    for my $err (calls($client, $op, $step, $ctrl)) {
      if (!defined $wanterr) {
        ok(!defined $err, "$label: $op->{key} succeeded")
          or diag("failed unexpectedly: $err");
        next;
      }

      ok(defined $err, "$label: $op->{key} failed as expected") or next;

      if (!ref $wanterr) {
        # The CODE, not the message: make_error prefixes and humanises the
        # text, so matching it would pass on any error mentioning the word.
        my $code = (Scalar::Util::blessed($err) && $err->can('code'))
          ? $err->code : undef;
        is($code, $wanterr, "$label: error code");
      }
    }
  }

  if (my $pace = $kase->{pace}) {
    my $most = busiest(\@at, $pace->{ms});
    ok($most <= $pace->{max},
      "$label: $most requests within $pace->{ms} ms, want at most $pace->{max}");
  }

  check_sent($sent, $got, $kase->{sent}, $label, $schemes) if defined $kase->{sent};
  check_sent($xsent, $xgot, $kase->{exchange}{sent}, "$label: exchange", $schemes)
    if Voxgig::Struct::ismap($kase->{exchange}) && defined $kase->{exchange}{sent};
  subset($sunk, $kase->{sink}, "$label: sink") if defined $kase->{sink};
  subset(record($client, $name), $kase->{out}, "$label: _$name") if defined $name;
  return;
}


# Whether this SDK was generated with the feature: a client switching on one
# it was not is refused at construction.
sub generated {
  my ($name) = @_;
  my $f = ProjectNameConfig::make_config()->{feature};
  return (ref $f eq 'HASH' && defined $f->{$name}) ? 1 : 0;
}

# What some features act on: a list for each `ops` option, which names
# operations, and for each `methods` option, which names request methods. The
# cases of `paging` script a list that is asked for by page number, and those
# of `streaming` an answer that is the list alone.
sub acts_on {
  my (@features) = @_;
  my $config = ProjectNameConfig::make_config()->{feature} || {};
  my %acts;
  for my $key ('ops', 'methods') {
    $acts{$key} = [ grep { ref $_ eq 'ARRAY' } map { (($config->{$_} || {})->{options} || {})->{$key} } @features ];
  }
  $acts{numbered} = (grep { 'paging' eq $_ } @features) && generated('paging') ? 1 : 0;
  $acts{whole} = (grep { 'streaming' eq $_ } @features) && generated('streaming') ? 1 : 0;
  return \%acts;
}

# Whether every endpoint of an operation is asked for by page number and keeps
# the parts of a page where the cases of `paging` script them.
sub pages_by_number {
  my ($client, $op) = @_;
  for my $point (points_of($client, $op)) {
    my $form = ($point->{transform} || {})->{page} || {};
    my %at = map { my $at = $form->{$_} // ''; $at =~ s/`//g; ($_ => $at) } qw(cursor next more);
    my %query = map { ($_->{name} // '' => 1, $_->{orig} // '' => 1) } @{ ($point->{args} || {})->{query} || [] };
    my %body = map { $_ => 1 } @{ $point->{fields} || [] };
    return 0 unless 'graphql' ne ($point->{kind} // '') && '' eq $at{cursor}
      && $at{next} =~ /\A(?:body\.next)?\z/ && $at{more} =~ /\A(?:body\.has_more)?\z/
      && !$body{page} && !$body{cursor} && ($query{page} || !$query{cursor});
  }
  return 1;
}

# Whether every endpoint of an operation answers with its records alone, and not
# under a field of the body, as many APIs and all of GraphQL do.
sub answers_whole {
  my ($client, $op) = @_;
  return !grep { (($_->{transform} || {})->{res} // '') !~ /\A(?:`body`)?\z/ } points_of($client, $op);
}

my %ACTING;

# What a case may drive as `#OP1` and `#OP2`: each of its features acts on them.
sub acting_ops {
  my (@features) = @_;
  my $acts = acts_on(@features);
  return @{ $ACTING{ Voxgig::Struct::stringify($acts) } ||= [ usable_ops(2, $acts) ] };
}

sub record {
  my ($client, $name) = @_;
  return $client->{"_$name"};
}

sub features_of {
  my ($kase) = @_;
  my $spec = $kase->{feature};
  my @names = ref $spec eq 'ARRAY' ? map { ref $_ eq 'HASH' ? $_->{name} : undef } @$spec
    : ref $spec eq 'HASH' ? sort keys %$spec
    : ();
  return grep { defined $_ && !ref $_ } @names;
}

# The first feature a case composes that this SDK neither generates nor is
# extended with by the case. Such a case is skipped rather than failed.
sub missing_feature {
  my ($kase, $have) = @_;
  my $extend = Voxgig::Struct::ismap($kase->{options}) ? $kase->{options}{extend} : undef;
  my %carried = map { 'HASH' eq ref $_ && defined $_->{name} && !ref $_->{name} ? ($_->{name} => 1) : () }
    @{ 'ARRAY' eq ref $extend ? $extend : [] };
  for my $name (features_of($kase)) {
    next if $carried{$name};
    $have->{$name} //= generated($name);
    return $name unless $have->{$name};
  }
  return undef;
}


sub given_options {
  my ($node, $prefix, $given) = @_;
  return unless Voxgig::Struct::ismap($node);
  for my $key (keys %$node) {
    $given->{"$prefix$key"} = 1;
    given_options($node->{$key}, "$prefix$key.", $given);
  }
  return;
}


# The first option a case sets that the model switched off: one retired, or a
# feature's own, which validation refuses. The case is skipped too. It may name
# the option by the key the feature's source reads.
sub missing_option {
  my ($kase) = @_;
  my %given;
  given_options($kase->{options}, '', \%given);
  given_options($kase->{feature}, 'feature.', \%given);
  given_options($_, "feature.$_->{name}.", \%given)
    for Voxgig::Struct::islist($kase->{feature}) ? @{ $kase->{feature} } : ();
  my ($id) = grep {
    my $entry = $OPTION->{$_};
    (defined $entry->{retired} || (defined $entry->{feature} && !$entry->{active}))
      && ($given{$_} || $given{ $entry->{path} }
        || (defined $entry->{key} && $given{"feature.$entry->{feature}.$entry->{key}"}))
  } sort keys %$OPTION;
  return $id;
}


# Every case of a section was skipped, each for the reason printed: this SDK
# lacks what they need, which is no failure of it.
sub inert {
  my ($section) = @_;
  diag("$section: inert (this SDK can drive none of its cases)");
  return;
}


# The slot the corpus drives: the first read slot, by entity then slot name,
# that its entity can also write, neither way needing an argument outside its
# path. `#SLOT1` names it, and `#MEDIA` is the media type its read declares.
sub slot_for {
  my ($client) = @_;
  my $entities = ProjectNameConfig::make_config()->{entity} || {};
  my %accessor;
  for my $op (candidates($client)) {
    my ($entity) = split /\./, $op->{key};
    $accessor{$entity} = $op->{accessor};
  }
  my $slot_of = sub {
    my ($pt) = @_;
    my $act = ref $pt->{select} eq 'HASH' ? $pt->{select}{'$action'} : undef;
    return defined $act ? "$act" : '';
  };
  my $binary = sub {
    my ($node) = @_;
    return ref $node eq 'HASH' && 'raw' eq ($node->{kind} // '') && $node->{binary} ? 1 : 0;
  };
  for my $entity (sort keys %$entities) {
    next unless defined $accessor{$entity};
    my $ops = $entities->{$entity}{op} || {};
    my $points = sub { my $op = $ops->{ $_[0] }; return @{ (ref $op eq 'HASH' ? $op->{points} : undef) || [] } };
    my @reads = grep { $binary->($_->{response}) } $points->('load');
    my @writes = grep { $binary->($_->{body}) } map { $points->($_) } qw(update patch create);
    my %slots = map { $slot_of->($_) => 1 } @reads;
    for my $slot (sort keys %slots) {
      my @read = grep { $slot eq $slot_of->($_) } @reads;
      my @write = grep { $slot eq $slot_of->($_) } @writes;
      my $params = path_params(@read, @write);
      next unless @write && defined $params;
      return { accessor => $accessor{$entity}, slot => $slot,
        media => '' . ($read[0]{response}{media} // ''), params => $params };
    }
  }
  return undef;
}


# A value for each parameter in the paths of some endpoints; undef where one of
# them needs an argument besides, which no case gives.
sub path_params {
  my %params;
  for my $pt (@_) {
    my %names = map { defined $_ && "$_" =~ /\A\{(.+)\}\z/ ? ($1 => 'p1') : () } @{ $pt->{parts} || [] };
    my $exist = ref $pt->{select} eq 'HASH' ? $pt->{select}{exist} : undef;
    return undef if grep { !exists $names{$_} } @{ $exist || [] };
    %params = (%params, %names);
  }
  return \%params;
}


# The text a case states as a string or as a repeat rule.
sub case_text {
  my ($body) = @_;
  return "$body" if defined $body && !ref $body;
  return ('' . $body->{repeat}) x int($body->{times} || 0)
    if ref $body eq 'HASH' && defined $body->{repeat};
  return '';
}


# A scripted transport for byte bodies: each answer's body is the case's text
# as bytes, a download's as the stream the transport answers it with, and
# every request is kept as it was sent.
sub bytes_fetcher {
  my ($res, $sent) = @_;
  my $n = -1;
  return sub {
    my ($ctx, $fullurl, $fetchdef) = @_;
    $n++;
    my %headers;
    my $fh = Voxgig::Struct::ismap($fetchdef->{headers}) ? $fetchdef->{headers} : {};
    $headers{ lc $_ } = '' . ($fh->{$_} // '') for keys %$fh;
    my $body = $fetchdef->{body};
    my $text = '';
    if (ref $body eq 'CODE') {
      while (defined(my $chunk = $body->())) { last unless length $chunk; $text .= $chunk }
    }
    elsif (ref $body eq 'GLOB' || (Scalar::Util::blessed($body) && $body->can('read'))) {
      local $/;
      my $in = $body;
      $text = <$in> // '';
    }
    elsif (defined $body) {
      $text = "$body";
    }
    utf8::decode($text) unless utf8::is_utf8($text);
    push @$sent, { headers => \%headers, body => $text };

    my $spec = $res->[$n < scalar(@$res) ? $n : scalar(@$res) - 1] || {};
    my %answer;
    my $sh = $spec->{headers} || {};
    $answer{ lc $_ } = '' . $sh->{$_} for keys %$sh;
    my $status = defined $spec->{status} ? int($spec->{status}) : 200;
    my $bytes = case_text($spec->{body});
    utf8::encode($bytes) if utf8::is_utf8($bytes);
    my $json = $bytes =~ /\S/ ? eval { Voxgig::Struct::parse_json($bytes) } : undef;
    my $reply = {
      'status' => $status,
      'statusText' => ($status < 400 ? 'OK' : 'ERR'),
      'headers' => \%answer,
      'json' => sub { $json },
    };
    my $transfer = $fetchdef->{transfer};
    if (ref $transfer eq 'HASH' && 'read' eq ($transfer->{direction} // '')
      && $status >= 200 && $status < 300) {
      my $left = $bytes;
      $reply->{stream} = sub { my $out = $left; $left = undef; return $out };
      $reply->{cancel} = sub { $left = undef };
    }
    else {
      $reply->{body} = $bytes;
    }
    return ($reply, undef);
  };
}


# A feature.binary case: one handle call on #SLOT1, and what it resolved to,
# what it refused with, what the handle records, and what was sent.
sub run_binary_case {
  my ($kase, $ref) = @_;
  my $label = $kase->{name} || '';
  my @sent;
  my $opts = {};
  place($opts, $_, $kase->{options}{$_}) for sort keys %{ $kase->{options} || {} };
  place($opts, path_of('test.active'), Voxgig::Struct::JTRUE());
  scripted($opts, $kase->{feature});
  place($opts, path_of('utility'), { 'fetcher' => bytes_fetcher($kase->{res}
    || [ { status => 200, body => '' } ], \@sent) }, 1);
  my $client = ProjectNameSDK->new($opts);
  my $acc = $ref->{accessor};
  my $ent = $client->$acc();
  $ent->data_set({ %{ $ref->{params} } });
  $ent->match_set({ %{ $ref->{params} } });
  my $handle = '' eq $ref->{slot} ? $ent->binary : $ent->binary($ref->{slot});
  my $call = $kase->{slot} || {};

  my $got;
  my $ok = eval {
    $got = 'put' eq ($call->{call} // '')
      ? $handle->put($call->{source}, $call->{opts}, $call->{ctrl})
      : $handle->bytes($call->{opts}, $call->{ctrl});
    1;
  };
  my $err = $ok ? undef : $@;

  my $out = $kase->{out} || {};
  if (!defined $out->{err}) {
    ok($ok, "$label: succeeded") or diag('failed unexpectedly: '
      . ((Scalar::Util::blessed($err) && $err->can('code')) ? $err->code . ' ' : '') . "$err");
  }
  else {
    ok(!$ok, "$label: failed as expected");
    if ("$out->{err}" =~ /\Astatus:(\d+)\z/) {
      my $want = $1;
      is((Scalar::Util::blessed($err) && $err->can('status')) ? $err->status : undef, $want,
        "$label: error status");
    }
    else {
      is((Scalar::Util::blessed($err) && $err->can('code')) ? $err->code : undef, $out->{err},
        "$label: error code");
    }
  }
  if (defined $out->{bytes}) {
    my $text = defined $got ? "$got" : '';
    utf8::decode($text) unless utf8::is_utf8($text);
    is($text, case_text($out->{bytes}), "$label: bytes");
  }
  subset($handle->info, $out->{info}, "$label: info") if defined $out->{info};
  if (defined $out->{sent} && !ref $out->{sent}) {
    is(scalar(@sent), $out->{sent}, "$label: requests sent");
  }
  elsif (defined $out->{sent}) {
    ok(scalar(@sent) > 0, "$label: something was sent")
      and subset($sent[-1], $out->{sent}, "$label: sent");
  }
  return;
}


# The binary section drives a slot's handle rather than an operation.
sub run_binary_section {
  my ($cases) = @_;
  my $ref = slot_for(build_client({}));
  unless (defined $ref) {
    diag('feature.binary: this SDK has no binary slot to drive');
    return;
  }
  my $ran = 0;
  for my $raw (@$cases) {
    my $off = missing_option($raw);
    if (defined $off) {
      diag(sprintf('skip "%s": needs the %s option, which this SDK does not have', $raw->{name} // '', $off));
      next;
    }
    my $kase = resolve(translated($raw), { '#SLOT1' => $ref->{slot}, '#MEDIA' => $ref->{media} });
    my $label = $kase->{name} || '';
    $ran++;
    my $done = eval { run_binary_case($kase, $ref); 1 };
    fail("$label: $@") unless $done;
  }
  return inert('feature.binary') unless $ran;
  diag(sprintf('feature.binary: ran %d of %d case(s) against slot "%s"',
    $ran, scalar(@$cases), $ref->{slot}));
  return;
}


my %pairs;
my $action = usable_action();
my $alt = usable_alt();

# With every operation needing an argument there is nothing to drive: skip and
# say so, as the clean test does, rather than fail.
SKIP: {
  skip('no declared operation completes against a plain 200 with no arguments (each needs a path '
    . 'parameter or a body); nothing for the corpus to drive', 1) unless acting_ops();
  pass('this SDK has an operation the corpus can drive');
}

my %have;

for my $name (sort keys %{ $CORPUS->{feature} || {} }) {
  my $section = ($CORPUS->{feature} || {})->{$name};
  next unless defined $section;

  my $cases = (($section->{basic} || {})->{set}) || [];
  ok(scalar(@$cases) > 0,
    "corpus section feature.$name has cases (an emptied fixture must fail loudly)")
    or next;

  unless (generated($name)) {
    # The one line every runner prints for an inert section.
    diag("feature.$name: inert (this SDK does not generate the feature)");
    next;
  }

  if ('binary' eq $name) {
    run_binary_section($cases);
    next;
  }

  my $acts = acts_on($name);
  my @acted_on = map { @$_ } @{ $acts->{ops} }, @{ $acts->{methods} };
  my @usable = acting_ops($name);
  if (@acted_on && !@usable) {
    diag(sprintf('feature.%s: inert (this SDK has no usable operation the feature acts on: %s%s%s)',
      $name, join(', ', @acted_on), $acts->{numbered} ? ', by page number' : '',
      $acts->{whole} ? ', answered with the records alone' : ''));
    next;
  }

  my %by_key = map { $_->{key} => $_ } map { $_ ? $_->[0] : () } $action, $alt;

  my $probe = build_client({});
  my $ran = 0;
  for my $raw (@$cases) {
    my $unmet = required_lacking($probe, $raw);
    if (defined $unmet) {
      diag(sprintf('skip "%s": needs %s, which this SDK does not have', $raw->{name} // '', $unmet));
      next;
    }
    my $need = tokens_used($raw);
    my @features = ($name, features_of($raw));
    my @acting = acting_ops(@features);
    $by_key{ $_->{key} } = $_ for @acting;
    if ($need > scalar(@acting)) {
      diag(sprintf('skip "%s": needs %d operation(s) its features act on, this SDK offers %d',
        $raw->{name} // '', $need, scalar(@acting)));
      next;
    }

    my $cached = (grep { 'cache' eq $_ } @features) ? 1 : 0;
    my ($pair, $item, $other);
    my @roles = Voxgig::Struct::stringify($raw) =~ /#(READ|WRITE|ITEM|OTHER)\b/g;
    if (@roles) {
      $pairs{$cached} = usable_pair($cached) unless exists $pairs{$cached};
      $pair = $pairs{$cached};
      unless ($pair) {
        diag(sprintf('skip "%s": needs a read and a write of one entity%s, this SDK offers none',
          $raw->{name} // '', $cached ? ' that drops it from a cache' : ''));
        next;
      }
      $item = $pair->{item};
      $other = usable_other($pair, acts_on(@features), $cached) if grep { 'OTHER' eq $_ } @roles;
      $by_key{ $_->{key} } = $_ for grep { $_ } values %$pair, $other;
    }
    my $schemes = scheme_tokens($probe, $raw->{format});
    my ($lacking) = grep {
      my ($tok, $found) = @$_;
      !$found && Voxgig::Struct::stringify($raw) =~ /\Q$tok\E\b/
    } (['#ITEM', $item], ['#OTHER', $other], ['#ACTION', $action], ['#ACTNAME', $action],
      ['#ALT', $alt], ['#ACCEPT', $alt], map { [$_, $schemes->{$_}] } @SCHEME_TOKENS);
    if ($lacking) {
      diag(sprintf('skip "%s": needs %s, which this SDK cannot drive', $raw->{name} // '', $lacking->[0]));
      next;
    }
    my ($credential, $unslotted) = credential_options($probe, $raw->{credential}, $schemes);
    if (defined $unslotted) {
      diag(sprintf('skip "%s": needs %s, which this SDK cannot drive', $raw->{name} // '', $unslotted));
      next;
    }
    my $given = { %$raw, 'options' => { %{ $raw->{options} || {} }, %$credential } };

    my $missing = missing_feature($given, \%have);
    if (defined $missing) {
      diag(sprintf('skip "%s": needs the %s feature, which this SDK does not generate',
        $raw->{name} // '', $missing));
      next;
    }
    my $off = missing_option($given);
    if (defined $off) {
      diag(sprintf('skip "%s": needs the %s option, which this SDK does not have', $raw->{name} // '', $off));
      next;
    }

    my %tokens;
    for my $i (0 .. $need - 1) {
      $tokens{ '#OP' . ($i + 1) } = $acting[$i]{key};
    }
    if ($pair) {
      $tokens{'#READ'} = $pair->{read}{key};
      $tokens{'#WRITE'} = $pair->{write}{key};
      $tokens{'#ITEM'} = $item->{key} if $item;
      $tokens{'#OTHER'} = $other->{key} if $other;
    }
    @tokens{ '#ACTION', '#ACTNAME' } = ($action->[0]{key}, $action->[1]) if $action;
    @tokens{ '#ALT', '#ACCEPT' } = ($alt->[0]{key}, $alt->[1]) if $alt;
    %tokens = (%tokens, %$schemes);
    my $kase = resolve(translated($given), \%tokens);
    my $label = $kase->{name} || '';
    $ran++;

    # Every failing case is reported, not only the first.
    my $done = eval { run_case($kase, \%by_key, $label, $name); 1 };
    fail("$label: $@") unless $done;
  }

  # A section whose every case composes a feature this SDK does not generate
  # is inert, as one naming such a feature is.
  my @absent = $ran ? () : map { missing_feature($_, \%have) } @$cases;
  if (@absent && !grep { !defined } @absent) {
    my %named = map { $_ => 1 } @absent;
    diag(sprintf('feature.%s: inert (every case needs a feature this SDK does not generate: %s)',
      $name, join(', ', sort keys %named)));
    next;
  }
  if (0 == $ran) {
    inert("feature.$name");
    next;
  }

  # Say how many ran. A partial run is legitimate (an SDK with one operation
  # skips the cases needing two) but it should be visible rather than
  # inferred from a green tick.
  diag(sprintf('feature.%s: ran %d of %d case(s) against %d operation(s)',
    $name, $ran, scalar(@$cases), scalar(@usable)));
}


SKIP: {
  skip("this project's test.json has no `option` section - re-scaffold the "
    . 'project with the current create-sdkgen to add it', 1) unless defined $CORPUS->{option};
  pass('the corpus carries an option section');
}

# A case needing an option this SDK does not have (#WAS, #RETIRED, #REQUIRED)
# skips by name, and a section whose every case does is inert.
for my $name (sort keys %{ $CORPUS->{option} || {} }) {
  my $cases = ((($CORPUS->{option}{$name} || {})->{basic} || {})->{set}) || [];
  ok(scalar(@$cases) > 0, "corpus section option.$name has cases") or next;

  my $options = option_tokens();
  my $probe = build_client({});
  my $ran = 0;
  my @lacking;
  for my $raw (@$cases) {
    my $text = Voxgig::Struct::stringify($raw);
    my $need = tokens_used($raw);
    my $unmet = required_lacking($probe, $raw);
    if (defined $unmet) {
      diag(sprintf('skip "%s": needs %s, which this SDK does not have', $raw->{name} // '', $unmet));
      next;
    }
    my ($absent) = grep { !defined $options->{$_} && $text =~ /\Q$_\E\b/ }
      ('#WAS', '#NOW', '#RETIRED', '#REQUIRED');
    if (defined $absent) {
      diag(sprintf('skip "%s": needs %s, which this SDK does not have', $raw->{name} // '', $absent));
      push @lacking, $absent;
      next;
    }
    my $schemes = scheme_tokens($probe, $raw->{format});
    my ($unschemed) = grep { !defined $schemes->{$_} && $text =~ /\Q$_\E\b/ } @SCHEME_TOKENS;
    my ($credential, $unslotted) = credential_options($probe, $raw->{credential}, $schemes);
    my $undriven = $unschemed // $unslotted;
    if (defined $undriven) {
      diag(sprintf('skip "%s": needs %s, which this SDK cannot drive', $raw->{name} // '', $undriven));
      next;
    }
    my $given = { %$raw, 'options' => { %{ $raw->{options} || {} }, %$credential } };
    my @acting = acting_ops(features_of($raw));
    if ($need > scalar(@acting)) {
      diag(sprintf('skip "%s": needs %d operation(s) its features act on, this SDK offers %d',
        $raw->{name} // '', $need, scalar(@acting)));
      next;
    }
    my $missing = missing_feature($given, \%have);
    if (defined $missing) {
      diag(sprintf('skip "%s": needs the %s feature, which this SDK does not generate',
        $raw->{name} // '', $missing));
      next;
    }
    my $off = missing_option($given);
    if (defined $off) {
      diag(sprintf('skip "%s": needs the %s option, which this SDK does not have', $raw->{name} // '', $off));
      next;
    }

    my %tokens = (%$options, %$schemes);
    $tokens{ '#OP' . ($_ + 1) } = $acting[$_]{key} for 0 .. $need - 1;
    my $kase = resolve(translated($given), \%tokens);
    my $label = $kase->{name} || '';
    $ran++;
    my $done = eval { run_case($kase, { map { $_->{key} => $_ } @acting }, $label); 1 };
    fail("$label: $@") unless $done;
  }

  if (0 == $ran && scalar(@lacking) == scalar(@$cases)) {
    my %named = map { $_ => 1 } @lacking;
    diag(sprintf('option.%s: inert (every case needs an option this SDK does not have: %s)',
      $name, join(', ', sort keys %named)));
    next;
  }
  if (0 == $ran) {
    inert("option.$name");
    next;
  }
  diag(sprintf('option.%s: ran %d of %d case(s)', $name, $ran, scalar(@$cases)));
}

done_testing();
