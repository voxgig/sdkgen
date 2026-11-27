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

use ProjectNameSDK;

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
  plan skip_all => "this project's test.json has no `feature` section - "
    . 'recompile the corpus (create-sdkgen .sdk/test/feature/) to run these cases';
}
ok(defined $CORPUS->{feature}, 'the corpus carries a feature section');


# A scripted transport built from a case's `res` list. Responses are consumed
# in order and the last one repeats, so a case that does not care how many
# attempts happen need only declare one.
#
# Returns the shape the real fetcher returns: a (response, err) PAIR, with the
# parsed body behind a `json` coderef and `body` as the raw string. A script
# that only set `body` would look like an empty result, which reads as a
# feature defect rather than a mis-shaped script.
sub scripted_fetcher {
  my ($res) = @_;
  my $n = -1;
  return sub {
    my ($ctx, $fullurl, $fetchdef) = @_;
    $n++;
    my $spec = {};
    if (ref $res eq 'ARRAY' && @$res) {
      my $i = $n >= scalar(@$res) ? scalar(@$res) - 1 : $n;
      $spec = $res->[$i] || {};
    }

    if (($spec->{throw} || 0) eq '1' || (defined $spec->{throw} && $spec->{throw})) {
      return (undef, 'scripted transport failure');
    }

    my $status = defined $spec->{status} ? int($spec->{status}) : 200;
    my $body = defined $spec->{body} ? $spec->{body} : {};

    return ({
      'status'     => $status,
      'statusText' => ($status < 400 ? 'OK' : 'ERR'),
      'headers'    => { %{ $spec->{headers} || {} } },
      'json'       => sub { $body },
      'body'       => Voxgig::Struct::stringify($body),
    }, undef);
  };
}


# Build a client the way a caller would.
#
# The plain constructor, not the test-mode one: the `test` feature is
# transport: 'base' and REPLACES the transport, so a client in test mode
# would shadow the script. The `test` OPTION installs no transport: it says
# the client is not live, so a required server variable becomes test-<name>.
sub build_client {
  my ($kase) = @_;
  my $opts = {
    'test' => { 'active' => 1 },
    'utility' => { 'fetcher' => scripted_fetcher($kase->{res}) },
  };
  $opts->{feature} = $kase->{feature} if defined $kase->{feature};
  return ProjectNameSDK->new($opts);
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

  # SAFE OPS FIRST - see the ts harness for the reasoning: the cache stores
  # only successful GETs, so an SDK whose first usable op is a `create`
  # (POST) can never satisfy "a hit served from cache costs nothing".
  my %safe = (list => 0, load => 1);
  return sort {
    ($safe{ $a->{op} } // 2) <=> ($safe{ $b->{op} } // 2)
      || $a->{key} cmp $b->{key}
  } @out;
}


sub invoke {
  my ($client, $op, $ctrl, $action) = @_;
  my $acc = $op->{accessor};
  my $fn  = $op->{op};
  my $ent = $client->$acc();
  return $ent->$fn(defined $action ? { '$action' => $action } : {}, $ctrl);
}


# Pick operations by DRIVING them: an op is usable when it completes against a
# plain 200 with no feature active. Declared operations are not all callable
# with no arguments, and a case failing for that reason would read as a
# feature defect.
sub usable_ops {
  my ($want) = @_;
  my @picked;
  for my $cand (candidates(build_client({}))) {
    my $ok = eval { invoke(build_client({}), $cand, {}); 1 };
    next unless $ok;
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


# Whether the SDK built the feature at all. The activity record is the
# wrong probe: most features create theirs on first use, so an idle client
# has none and every section but the eager ones read as inert.
sub present {
  my ($client, $name) = @_;
  return scalar grep { ref $_ && ($_->{name} // '') eq $name }
    @{ $client->{features} || [] };
}

sub record {
  my ($client, $name) = @_;
  return $client->{"_$name"};
}

# The first feature a case composes that this SDK does not generate, probed
# as a section's own feature is. Such a case is skipped rather than failed.
sub missing_feature {
  my ($kase, $have) = @_;
  my $spec = $kase->{feature};
  my @names = ref $spec eq 'ARRAY' ? map { ref $_ eq 'HASH' ? $_->{name} : undef } @$spec
    : ref $spec eq 'HASH' ? sort keys %$spec
    : ();
  for my $name (@names) {
    next unless defined $name && !ref $name;
    $have->{$name} //=
      present(build_client({ feature => [ { name => $name, active => 1 } ] }), $name) ? 1 : 0;
    return $name unless $have->{$name};
  }
  return undef;
}


# A binary slot the corpus can drive: the first read slot, by entity then
# slot name, whose entity can also write one. `#SLOT1` names it, and `#MEDIA`
# is the media type its read declares.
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
    my %writes = map { $slot_of->($_) => 1 }
      grep { $binary->($_->{body}) } map { $points->($_) } qw(update patch create);
    my ($read) = grep { $writes{ $slot_of->($_) } }
      sort { $slot_of->($a) cmp $slot_of->($b) } @reads;
    next unless defined $read;
    my %params;
    for my $part (@{ $read->{parts} || [] }) {
      $params{$1} = 'p1' if defined $part && "$part" =~ /\A\{(.+)\}\z/;
    }
    return { accessor => $accessor{$entity}, slot => $slot_of->($read),
      media => '' . ($read->{response}{media} // ''), params => \%params };
  }
  return undef;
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
  my $opts = {
    %{ $kase->{options} || {} },
    'test' => { 'active' => 1 },
    'utility' => { 'fetcher' => bytes_fetcher($kase->{res} || [ { status => 200, body => '' } ], \@sent) },
  };
  $opts->{feature} = $kase->{feature} if defined $kase->{feature};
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
    my $kase = resolve($raw, { '#SLOT1' => $ref->{slot}, '#MEDIA' => $ref->{media} });
    my $label = $kase->{name} || '';
    $ran++;
    my $done = eval { run_binary_case($kase, $ref); 1 };
    fail("$label: $@") unless $done;
  }
  diag(sprintf('feature.binary: ran %d of %d case(s) against slot "%s"',
    $ran, scalar(@$cases), $ref->{slot}));
  ok($ran > 0, 'at least one feature.binary case ran');
  return;
}


my @ops = usable_ops(2);

# At least one operation, or every case would skip and this file would report
# green having run nothing.
ok(scalar(@ops) > 0,
  'this SDK has an operation the corpus can drive') or do {
  done_testing();
  exit 0;
};

my %have;

for my $name (sort keys %{ $CORPUS->{feature} || {} }) {
  my $section = ($CORPUS->{feature} || {})->{$name};
  next unless defined $section;

  my $cases = (($section->{basic} || {})->{set}) || [];
  ok(scalar(@$cases) > 0,
    "corpus section feature.$name has cases (an emptied fixture must fail loudly)")
    or next;

  # Probed by ACTIVATING it: the feature defaults to inactive, so an idle
  # client never builds it and its absence says nothing.
  my $probe = build_client({ feature => [ { name => $name, active => 1 } ] });
  unless (present($probe, $name)) {
    # The one line every runner prints for an inert section.
    diag("feature.$name: inert (this SDK does not generate the feature)");
    next;
  }

  if ('binary' eq $name) {
    run_binary_section($cases);
    next;
  }

  my %by_key = map { $_->{key} => $_ } @ops;

  my $ran = 0;
  for my $raw (@$cases) {
    my $need = tokens_used($raw);
    if ($need > scalar(@ops)) {
      diag(sprintf('skip "%s": needs %d operations, this SDK offers %d',
        $raw->{name} // '', $need, scalar(@ops)));
      next;
    }

    my $missing = missing_feature($raw, \%have);
    if (defined $missing) {
      diag(sprintf('skip "%s": needs the %s feature, which this SDK does not generate',
        $raw->{name} // '', $missing));
      next;
    }

    my %tokens;
    for my $i (0 .. $need - 1) {
      $tokens{ '#OP' . ($i + 1) } = $ops[$i]{key};
    }
    my $kase = resolve($raw, \%tokens);
    my $label = $kase->{name} || '';
    $ran++;

    # Every failing case is reported, not only the first.
    my $done = eval {
      my $client = build_client($kase);

      for my $step (@{ $kase->{op} || [] }) {
        my $op = $by_key{ $step->{op} };
        ok(defined $op, "$label: operation $step->{op} is known") or next;
        my $ctrl = $step->{ctrl} || {};
        my $wanterr = $step->{err};

        my $ok = eval { invoke($client, $op, $ctrl, $step->{action}); 1 };
        my $err = $@;

        if (!defined $wanterr) {
          ok($ok, "$label: $step->{op} succeeded")
            or diag("failed unexpectedly: $err");
          next;
        }

        ok(!$ok, "$label: $step->{op} failed as expected") or next;

        if (!ref $wanterr) {
          # The CODE, not the message: make_error prefixes and humanises the
          # text, so matching it would pass on any error mentioning the word.
          my $code = (Scalar::Util::blessed($err) && $err->can('code'))
            ? $err->code : undef;
          is($code, $wanterr, "$label: error code");
        }
      }

      subset(record($client, $name), $kase->{out}, "$label: _$name");
      1;
    };
    fail("$label: $@") unless $done;
  }

  # Say how many ran. A partial run is legitimate (an SDK with one operation
  # skips the cases needing two) but it should be visible rather than
  # inferred from a green tick.
  diag(sprintf('feature.%s: ran %d of %d case(s) against %d operation(s)',
    $name, $ran, scalar(@$cases), scalar(@ops)));
  ok($ran > 0, "at least one feature.$name case ran");
}

done_testing();
