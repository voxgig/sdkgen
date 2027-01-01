#!perl
# ProjectName SDK binary feature: upload sessions that a link opens
#
# What the shared cases cannot say: streams and files on a disk, sockets that are cut or
# stall, what HTTP::Tiny adds, a call given up on, a call inside another, several
# endpoints, and what a client or the mock holds of an upload.

use strict;
use warnings;
use Test::More;
use FindBin;
use Cwd ();
use Digest::SHA ();
use Scalar::Util ();

BEGIN { require(Cwd::abs_path("$FindBin::Bin/link_support.pm")) }

package ProjectNameBinaryFarSession;

use Test::More;

BEGIN {
  no strict 'refs';
  *$_ = \&{"ProjectNameBinaryFar::$_"}
    for qw(bare counted drained featured grown has header_time hooked huge_sources left outliving refused showing
      signature sizes_of soon sources wrapped);
}

my ($TRUE, $JSON, $CONFIG, $BLOCK, $HUGE) = ($ProjectNameBinarySupport::TRUE, $ProjectNameBinarySupport::JSON,
  $ProjectNameBinarySupport::CONFIG, $ProjectNameBinaryFar::BLOCK, $ProjectNameBinaryFar::HUGE);

my ($SIZE, $STEP) = (700000, 327680);
# Its blocks differ, so bytes that stand in another's place show.
my $FILE = substr join('', map { substr($BLOCK, $_) . substr($BLOCK, 0, $_) } 0 .. 10), 0, $SIZE;
my %STEPS = (session => { chunk => $STEP });

my %PLUGIN = (google => 'session-google', graph => 'session-graph', ietf => 'session-rufh', tus => 'session-tus');
my %GRAIN = (google => 262144, graph => 327680, ietf => 1, tus => 1);
my %VENDOR = (google => 1, graph => 1);
my @SENT = qw(accept-encoding content-length content-type content-range tus-resumable upload-complete
  upload-draft-interop-version upload-offset);


# A storage that speaks as the vendor of a dialect does, to the links of a world.
package ProjectNameBinaryFarVendor;

BEGIN { *signature = \&ProjectNameBinaryFar::signature }

sub new {
  my ($class, $world, $dialect) = @_;
  my $self = bless { s => $world, dialect => $dialect }, $class;
  $self->expects($FILE);
  $self->does;
  return $self;
}

# The file that is to come, or the text that a larger one repeats.
sub expects {
  my ($self, $text) = @_;
  @$self{qw(text round)} = ($text . substr($text, 0, 65536), length $text);
  return;
}

# What the far end is to do from here on: how much it keeps of its nth append, and what
# answers that in the session's place, where it says that it does.
sub does {
  my ($self, $keeps, $breaks) = @_;
  $self->{s}->holds(sub { $self->_answer($_[1], $keeps, $breaks) });
  return;
}

# The same, with no session of before.
sub afresh {
  my ($self, @does) = @_;
  $self->{s}->clear('held');
  return $self->does(@does);
}

# The session of the nth link.
sub nth {
  my ($self, $number) = @_;
  return _of($self->{s}->state, '/files/take?sig=' . signature($number));
}

# Of its file it has `at` bytes, in the appends that it `took`, and `odd` pieces that are
# not what stands there.
sub _of {
  my ($state, $url) = @_;
  return $state->{held}{$url} //= { at => 0, odd => 0, took => [], gone => 0 };
}

# The slot's handle in a client, whose writes go by the link alone.
sub opened {
  my ($self, $client) = @_;
  my (undef, $h) = $self->{s}->on($client, $self->_slot);
  return $h;
}

# The same, of the record that a token names.
sub again {
  my ($self, $client, $token) = @_;
  my ($accessor, $slot) = @{ $self->{s}{ref} }{qw(accessor slot)};
  my $ent = $client->$accessor();
  $ent->match_set($token->{match});
  return ProjectNameBinaryHandle->new($ent, { $slot => $self->_slot }, $slot);
}

sub _slot {
  my ($self) = @_;
  my ($entity, $slot, $op, $action, $way) = @{ $self->{s}{ref} }{qw(entity slot op action way)};
  my ($direct) = ProjectNameBinarySupport::direct_ops($entity, $slot, $way);
  return { action => $slot, link => { $way => { op => $op, action => $action // '', session => [$self->{dialect}] } },
    ($direct ? ($way => $direct, max => 1) : ()) };
}

sub _answer {
  my ($self, $got, $keeps, $breaks) = @_;
  my $held = _of($self->{s}{state}, $got->{path});
  if ('DELETE' eq $got->{method} || $held->{gone}) {
    $got->read;
    return $got->say($held->{gone}++ ? 404 : 204);
  }
  my ($start, $whole) = ($got->{headers}{'content-range'} // '') =~ m{\Abytes ([0-9]+)-[0-9]+/([0-9]+)\z};
  $start = $got->{headers}{'upload-offset'} if 'PATCH' eq $got->{method};
  if (!defined $start || $start != $held->{at}) {
    $got->read;
    return defined $start ? $got->say(409) : $self->_tell($got, $held, 0, 200);
  }
  my $number = 1 + @{ $held->{took} };
  my $ends = $self->_take($got, $held, $keeps ? $keeps->($number) : undef)
    && '?1' eq ($got->{headers}{'upload-complete'} // '');
  return 1 if $breaks && $breaks->($number, $got);
  return $self->_tell($got, $held, $ends || $held->{at} == ($whole // -1), 202);
}

# Adds as much of an append as is kept, and says whether that is all of it. One whose
# client goes before its end adds nothing.
sub _take {
  my ($self, $got, $held, $most) = @_;
  my ($count, $odd) = (0, 0);
  $got->each_piece(sub {
    my ($piece) = @_;
    $odd++ if $piece ne substr $self->{text}, ($held->{at} + $count) % $self->{round}, length $piece;
    $count += length $piece;
  }, $most);
  $held->{at} += $count;
  $held->{odd} += $odd;
  push @{ $held->{took} }, $count;
  return $count == $got->{length};
}

sub _tell {
  my ($self, $got, $held, $done, $status) = @_;
  my ($dialect, $at) = ($self->{dialect}, $held->{at});
  my $json = { 'content-type' => 'application/json' };
  return $got->say(201, $json, '{"id":"far-1","name":"take.bin"}') if $done && $VENDOR{$dialect};
  return $got->say($status, $json, qq({"nextExpectedRanges":["$at-"]})) if 'graph' eq $dialect;
  return $got->say(308, $at ? { range => 'bytes=0-' . ($at - 1) } : {}) if 'google' eq $dialect;
  return $got->say(204, { 'tus-resumable' => '1.0.0', 'upload-offset' => $at,
    (defined $self->{size} ? ('upload-length' => $self->{size}) : ()),
    ('ietf' eq $dialect ? ('upload-complete' => $done ? '?1' : '?0') : ()) });
}


package ProjectNameBinaryFarSession;

# The session of the nth link holds the file whole, each byte of it once.
sub whole {
  my ($far, $number) = @_;
  my $held = $far->nth($number // 1);
  is_deeply([@$held{qw(at odd)}], [$SIZE, 0], 'the session holds the file') or diag("@{ $held->{took} }");
  return $held->{took};
}

# A token as a program keeps it.
sub kept { return $JSON->decode($JSON->encode($_[0])) }

# An upload that is given up on as its session has taken an append, and its token.
sub halved {
  my ($far, $h, $opts) = @_;
  my $signal = $far->{s}->signal;
  $far->does(undef, sub { $far->{s}->stop; 0 });
  soon(sub { refused(request_aborted => sub { $h->put($FILE, $opts, { signal => $signal }) }) });
  $far->does;
  return kept($h->token);
}

my @CASES;

# A case can need plugins, and be about some dialects alone.
sub add {
  my ($name, $run, %is) = @_;
  push @CASES, { name => $name, run => $run, needs => $is{needs} || [], of => $is{of} || [sort keys %PLUGIN] };
  return;
}

add('each thing that holds a file goes in appends of a stated length, and nothing of the client\'s with it', sub {
  my ($dir, $far) = @_;
  my $s = $far->{s};
  my $client = $s->client({%STEPS});
  for my $source (sources($client, $dir, $FILE)) {
    my ($what, $make, undef, $length) = @$source;
    $far->afresh;
    my $h = $far->opened($client);
    if (!defined $length) {
      refused(binary_source_refused => sub { $h->put($make->()) });
      # Only a dialect that can learn the size from the session asks for a link.
      is_deeply($s->counts, $VENDOR{ $far->{dialect} } ? [0, 0] : [$s->asks, 1], "$what of no size");
      next;
    }
    is(Scalar::Util::refaddr($h->put($make->())), Scalar::Util::refaddr($h->{entity}), "$what: it answers the entity");
    is(scalar @{ whole($far) }, 3, "$what goes in three");
    my $told = $VENDOR{ $far->{dialect} } ? { id => 'far-1', name => 'take.bin' } : undef;
    is_deeply([@{ $h->info }{qw(size answer)}, $h->token], [$SIZE, $told, undef], "$what: what the handle holds");
    for my $got (@{ $s->took }) {
      bare($got, @SENT);
      ok(defined $got->{length} || $got->{method} =~ /\A(?:GET|HEAD)\z/, "$what: a $got->{method} states its length");
    }
  }
});

add('a file of 64 MB goes in constant memory, and no more at once than its dialect takes', sub {
  my ($dir, $far) = @_;
  my $client = $far->{s}->client({ session => { chunk => 2 * $HUGE } });
  $far->expects($BLOCK);
  for my $source (grep { 'a stream' ne $_->[0] } huge_sources($client, $dir)) {
    my ($what, $make) = @$source;
    $far->afresh;
    my $h = $far->opened($client);
    my $file = $make->();
    my $grew = grown(sub { $h->put($file, undef, { progress => $_[0] }) });
    my $held = $far->nth(1);
    is_deeply([@$held{qw(took odd)}], ['graph' eq $far->{dialect} ? [62586880, 4521984] : [$HUGE], 0], "$what comes");
    cmp_ok($grew, '<', $ProjectNameBinaryFar::MOST, "$what: little of it is held");
  }
});

add('a stream of no size goes by the one that the option, its token or the session states', sub {
  my (undef, $far) = @_;
  my $client = $far->{s}->client({%STEPS});
  my $stream = sub { $client->binary->stream(ProjectNameBinaryFarStream->new($FILE)->handle) };
  $far->opened($client)->put($stream->(), { size => $SIZE });
  whole($far);
  $far->afresh;
  my $token = halved($far, $far->opened($client));
  $far->again($client, $token)->put($stream->(), { resume => $token });
  whole($far);
  return if $VENDOR{ $far->{dialect} };
  $far->{size} = $SIZE;
  $far->afresh;
  $far->opened($client)->put($stream->());
  whole($far);
}, needs => ['stream']);

add('a source that breaks ends the upload by its own error, and another goes on from there', sub {
  my (undef, $far) = @_;
  my $client = $far->{s}->client({%STEPS});
  my $from = ProjectNameBinaryFarStream->new($FILE, before => sub { die "the disk is gone\n" if 400000 < $_[0] });
  my $h = $far->opened($client);
  refused(binary_source_refused => sub { $h->put($client->binary->stream($from->handle, { size => $SIZE })) });
  ok($from->ended, 'the stream is let go');
  my $token = kept($h->token);
  my $grain = $GRAIN{ $far->{dialect} };
  is($token->{offset}, int($STEP / $grain) * $grain, 'the token has what the session took');
  my $sent = grep { $_->{length} } @{ $far->{s}->took };
  is($sent, 1 + @{ $far->nth(1)->{took} }, 'the append that it broke in came cut');
  $far->again($client, $token)->put($FILE, { resume => $token });
  whole($far);
}, needs => ['stream']);

add('a stream whose size the option states goes by the link where its operation takes less', sub {
  my (undef, $far) = @_;
  my $ref = $far->{s}{ref};
  my $link = { op => $ref->{op}, action => $ref->{action} // '', session => [$far->{dialect}] };
  my $slot = { action => $ref->{slot}, write => 'update', max => $SIZE - 1, link => { write => $link } };
  my $client = $far->{s}->client(\%STEPS);
  my (undef, $h) = $far->{s}->on($client, $slot);
  $h->put($client->binary->stream(ProjectNameBinaryFarStream->new($FILE)->handle), { size => $SIZE });
  whole($far);
}, needs => ['stream']);

add('a stream that declares no bytes goes as an empty file, and sends no append where it gives some', sub {
  my (undef, $far) = @_;
  my $client = $far->{s}->client({%STEPS});
  my $from = ProjectNameBinaryFarStream->new($FILE, size => 9);
  my $h = $far->opened($client);
  refused(binary_source_refused => sub { $h->put($client->binary->stream($from->handle, { size => 0 })) });
  is_deeply([$from->ended, $far->nth(1)->{at}], [1, 0], 'it is let go');
  cmp_ok(scalar @{ $far->{s}->took }, '<', 2, 'no append goes');
  return unless $far->{dialect} =~ /\A(?:ietf|tus)\z/;
  $h = $far->opened($client);
  $h->put($client->binary->stream(sub { undef }, { size => 0 }));
  is(scalar $h->token, undef, 'an empty one is done');
}, needs => ['stream']);

add('no stage of an upload shows what the link of its session states for itself', sub {
  my (undef, $far) = @_;
  my $s = $far->{s};
  return pass('the record holds the link') unless $s->asks;
  my $own = 'own-5Vd8Yq2mHj';
  $s->states(sub { +{ headers => { 'x-part' => $own } } });
  my $client = $s->client({%STEPS});
  my $shown = showing($client, $own);
  my $h = $far->opened($client);
  $h->put($FILE);
  my $took = $s->took;
  is_deeply([$shown, grep { $own ne ($_->{headers}{'x-part'} // '') } @$took], [[]], 'it goes, and is not shown');
  whole($far);
});

add('an upload that is over, or has failed, leaves neither its context nor its file', sub {
  my ($dir, $far) = @_;
  my $s = $far->{s};
  for my $fails (0, 1) {
    for my $of (grep { defined $_->[3] } sources($s->client, $dir, $FILE)) {
      my ($what, $make) = @$of;
      $far->afresh(undef, $fails ? sub { $_[1]->say(400) } : undef);
      my $client = $s->client({ session => { chunk => $STEP, attempts => 1 } });
      my $left = outliving($client, $make, sub {
        my ($file) = @_;
        my $h = $far->opened($client);
        # A stream gives the bytes of an append once.
        my $code = $of->[2] ? 'binary_link_failed' : 'binary_source_spent';
        $fails ? refused($code => sub { $h->put($file) }) : $h->put($file);
      });
      is($left, 0, $what . ($fails ? ' that fails' : ''));
    }
  }
});

add('a source that breaks says why, whatever the transport says', sub {
  my (undef, $far) = @_;
  my $client = $far->{s}->client({%STEPS}, {}, { system => { fetch => \&ProjectNameBinaryFar::wordless } });
  my $from = ProjectNameBinaryFarStream->new($FILE, before => sub { die "the disk is gone\n" if 100000 < $_[0] });
  my $h = $far->opened($client);
  refused(binary_source_refused => sub { $h->put($client->binary->stream($from->handle, { size => $SIZE })) },
    'failed while it was sent');
}, needs => ['stream']);

add('a stream is read once, so what an append loses of it another file has to bring', sub {
  my (undef, $far) = @_;
  my $client = $far->{s}->client({%STEPS});
  # Of the first append its answer is lost; of the second it says how much was taken.
  for my $loses ([0, sub { 1 }], [1000, undef]) {
    my ($offset, $breaks) = @$loses;
    $far->afresh(sub { 1000 }, $breaks);
    my $h = $far->opened($client);
    my $stream = $client->binary->stream(ProjectNameBinaryFarStream->new($FILE)->handle, { size => $SIZE });
    refused(binary_source_spent => sub { $h->put($stream) });
    $far->does;
    my $token = kept($h->token);
    is($token->{offset}, $offset, 'what its token says');
    $far->again($client, $token)->put($FILE, { resume => $token });
    whole($far);
  }
}, needs => ['stream']);

add('what an append is refused with is told of, in the far end\'s own words', sub {
  my (undef, $far) = @_;
  $far->afresh(sub { 0 }, sub { $_[1]->say(400, { 'content-type' => 'application/json' }, '{"error":"no such take"}') });
  my $h = $far->opened($far->{s}->client({ session => { chunk => $STEP, attempts => 1 } }));
  is(refused(binary_link_failed => sub { $h->put($FILE) }, 'no such take')->status, 400, 'with its status');
});

add('an offset of thousands of digits is none', sub {
  my (undef, $far) = @_;
  my ($many, $is) = ('9' x 5000, $far->{dialect});
  $far->does(undef, sub {
    return 1 == $_[0] && $_[1]->say({ google => 308, graph => 202 }->{$is} // 204,
      { 'upload-offset' => $many, range => "bytes=0-$many", 'tus-resumable' => '1.0.0', 'upload-complete' => '?0',
        'content-type' => 'application/json' }, 'graph' eq $is ? qq({"nextExpectedRanges":["$many-"]}) : '');
  });
  my $h = $far->opened($far->{s}->client({%STEPS}));
  # The session is asked for what it holds, or the call is refused: never an error of Perl's own.
  if (eval { $h->put($FILE); 1 }) { whole($far) }
  else { like(eval { $@->{code} } // "$@", qr/\Abinary_/, 'the refusal') }
});

add('an append that is refused until a date is made again then', sub {
  my (undef, $far) = @_;
  $far->does(undef, sub { 1 == $_[0] && $_[1]->say(503, { 'retry-after' => header_time(1) }) });
  my $h = $far->opened($far->{s}->client({ %STEPS, idle => 5000 }));
  soon(sub { $h->put($FILE) }, 3);
  whole($far);
});

add('a session that says it is complete before a byte of the call\'s went is refused', sub {
  my (undef, $far) = @_;
  $far->{s}->holds(sub {
    $_[1]->say(204, { 'upload-draft-interop-version' => '11', 'upload-offset' => 5, 'upload-complete' => '?1' });
  });
  my $h = $far->opened($far->{s}->client({%STEPS}));
  refused(binary_session_conflict => sub { $h->put($FILE) }, 'held a whole file');
  is(scalar $h->token, undef, 'and has no token');
}, of => ['ietf']);

add('an append whose answer is lost or late, or that is cut in two, goes on from what the session has', sub {
  my ($dir, $far) = @_;
  my $client = $far->{s}->client({ %STEPS, connect => 400, idle => 400 });
  for my $way (
    ['lost', undef, sub { 1 == $_[0] }],
    ['late', undef, sub { 1 == $_[0] && $_[1]->gone }],
    ['cut', sub { 1 == $_[0] ? 100000 : undef }, sub { 1 == $_[0] }],
  ) {
    my ($what, @does) = @$way;
    for my $source (grep { $_->[2] } sources($client, $dir, $FILE)) {
      $far->afresh(@does);
      $far->opened($client)->put($source->[1]->());
      cmp_ok(scalar @{ whole($far) }, '>=', 3, "$what of $source->[0]");
    }
  }
});

add('a call given up on ends, and leaves what it has to another client', sub {
  my (undef, $far) = @_;
  my $s = $far->{s};
  my $ends = ProjectNameBinarySupport::in_future(3600);
  $s->states(sub { +{ expires => $ends } });
  my $token = halved($far, $far->opened($s->client({%STEPS})));
  is_deeply([@$token{qw(size expires)}], [$SIZE, $ends], 'its token has the size, and when it ends');
  is_deeply([sort keys %$token], [qw(binary$ dialect entity expires match offset sha256 size slot url)], 'and no more');
  ok(0 <= index($token->{url}, signature(1)), 'but the link');
  # Taken up again, it still ends when its link said.
  $token = halved($far, $far->again($s->client({%STEPS}), $token), { resume => $token });
  is($token->{expires}, $ends, 'its end stays');
  my $next = $far->again($s->client({%STEPS}), $token);
  $next->put($FILE, { resume => $token });
  whole($far);
  is($next->token, undef, 'an upload that is done has none');

  # As it waits for a refusal's time to pass, and before it begins.
  my $signal = $s->signal;
  $far->afresh(sub { 0 }, sub {
    my (undef, $got) = @_;
    $got->read;
    $got->say(503, { 'retry-after' => '30' });
    return $s->stop;
  });
  my $h = $far->opened($s->client({%STEPS}));
  soon(sub { refused(request_aborted => sub { $h->put($FILE, undef, { signal => $signal }) }) });
  ok(defined $h->token, 'it can go on');
  $far->afresh;
  $h = $far->opened($s->client({%STEPS}));
  refused(request_aborted => sub { $h->put($FILE, undef, { signal => sub { 1 } }) });
  is_deeply($s->counts, [0, 0], 'one that is over before it begins asks for nothing');
});

add('the answers are let go, whatever a transport of the program\'s own leaves', sub {
  my (undef, $far) = @_;
  my $client = $far->{s}->client({ session => { chunk => $STEP, attempts => 1 } });
  my $bodies = left($client, $far->{s}{far});
  my $h = $far->opened($client);
  my $token;
  $h->put($FILE, undef, { progress => sub { $token //= $h->token } });
  $client->binary->abort($token);
  cmp_ok(scalar @$bodies, '>', 3, 'the session answers');
  is_deeply([grep { !$bodies->[$_]->ended } 0 .. $#$bodies], [], 'and no answer is held');
});

add('an answer is read no further than it has to be, and one that breaks is none the less an answer', sub {
  my (undef, $far) = @_;
  $far->does(undef, sub {
    my ($number, $got) = @_;
    return 0 unless 3 == $number;
    $got->head('tus' eq $far->{dialect} ? 200 : 201,
      { 'content-length' => 9, 'upload-offset' => $SIZE, 'upload-complete' => '?1' });
    $got->write('{}');
    return $got->gone;
  });
  my $h = $far->opened($far->{s}->client({ %STEPS, idle => 300 }));
  soon(sub { $h->put($FILE) });
  whole($far);
});

add('what an upload leaves on its call does not grow with its appends', sub {
  my (undef, $far) = @_;
  my %on = map { ($_ => { active => $TRUE }) } grep { featured($_) }
    qw(audit cache clienttrack cost debug idempotency metrics ratelimit retry telemetry timeout);
  $far->expects($BLOCK);
  my ($few, $many) = map {
    my @left;
    my $client = hooked($far->{s}->client({ session => { chunk => $_ } }, \%on), sub {
      my ($stage, $ctx) = @_;
      @left = sizes_of($ctx->{out}, 'out', {}) if 'PreDone' eq $stage;
    });
    $far->afresh;
    $far->opened($client)->put($BLOCK x 40);
    [scalar @{ $far->nth(1)->{took} }, \@left];
  } 4 * $STEP, $STEP;
  cmp_ok(2 * $few->[0], '<', $many->[0], 'the one has more appends than the other');
  is_deeply($many->[1], $few->[1], 'and leaves as much');
});

add('abort() ends the session, and takes its token from every slot that holds it', sub {
  my (undef, $far) = @_;
  my $client = $far->{s}->client({%STEPS});
  my $h = $far->opened($client);
  my $token = halved($far, $h);
  my $other = $far->again($client, $token);
  halved($far, $other, { resume => $token });
  $client->binary->abort($token);
  is_deeply([$far->nth(1)->{gone}, $h->token, $other->token], [1, undef, undef], 'nothing of it is left');
  bare($far->{s}->took->[-1], @SENT);
  # One of no slot is ended as direct() asks, where the client allows that.
  $client = $far->{s}->client({}, {}, { allow => { op => ['load'] } });
  my $raw = $client->direct({ path => '/thing' })->{err};
  my $err = ProjectNameBinarySupport::refused(sub { $client->binary->abort({ %$token, entity => 'link', slot => '' }) });
  is("$err", "$raw", 'another is refused in the words of direct()');
});

add('a client holds nothing of an upload that is done, or whose entity is gone', sub {
  my (undef, $far) = @_;
  my $client = $far->{s}->client({%STEPS});
  my $open = sub { my @held = values %{ $client->{_binary}{open} }; return [scalar @held, scalar grep { defined } @held] };
  my @held = map { $far->opened($client) } 0 .. 3;
  for my $i (0 .. 3) { $i % 2 ? $held[$i]->put($FILE) : halved($far, $held[$i]) }
  is(scalar(grep { defined $_->token } @held), 2, 'two can go on');
  is_deeply($open->(), [2, 2], 'and the client knows them');
  @held = ();
  is_deeply($open->(), [2, 0], 'an entity that goes takes its token with it');
  $far->opened($client)->put($FILE);
  is_deeply($open->(), [0, 0], 'and the next upload clears up');
});

# Each waits for its answers, so the one runs as the other is about to append.
add('uploads of one client at once go each by a session of its own, and their tokens can be read', sub {
  my (undef, $far) = @_;
  my ($one, $two, $appends, @tokens);
  my $client = wrapped($far->{s}->client({%STEPS}), sub {
    my ($inner, @call) = @_;
    if (($call[2]{transfer} || {})->{append} && 2 == ++$appends) {
      $two->put($FILE);
      @tokens = map { $_->token } $one, $two;
    }
    return $inner->(@call);
  });
  ($one, $two) = map { $far->opened($client) } 1, 2;
  $one->put($FILE);
  whole($far, $_) for 1, 2;
  ok(0 <= index($tokens[0]{url}, signature(1)), 'the one that waits holds its own') unless 'record' eq $far->{s}{ref}{kind};
  is($tokens[1], undef, 'and the one that is done none');
  ($one, $two) = ();
});

add('an upload is one run of the pipeline, and its progress is the file\'s', sub {
  my (undef, $far) = @_;
  my (@stages, @counts);
  my $h = $far->opened(hooked($far->{s}->client({%STEPS}), sub { push @stages, $_[0] }));
  @stages = ();
  $h->put($FILE, undef, { progress => sub { push @counts, $_[0]{count} } });
  is_deeply(\@stages, [qw(PrePoint PreSpec PreRequest PreResponse PreResult PreDone)], 'it is one run');
  is_deeply([sort { $a <=> $b } @counts], \@counts, 'its count goes up');
  is($counts[-1], $SIZE, 'to the whole');
});

add('an upload that goes on needs no route, and takes no other endpoint\'s session', sub {
  my (undef, $far) = @_;
  my $s = $far->{s};
  my $ref = $s->{ref};
  my $token = halved($far, $far->opened($s->client({%STEPS})));
  my $op = $CONFIG->{entity}{ $ref->{entity} }{op}{ $ref->{op} };
  my $points = $op->{points};
  my $select = $ref->{point}{select} || {};
  my $done = eval {
    $op->{points} = [map { { %{ $ref->{point} }, select => { %$select, exist => [@{ $select->{exist} || [] }, $_] } } }
      qw(quality bitrate)];
    $s->clear;
    refused(point_no_match => sub { $far->again($s->client({%STEPS}), $token)->put($FILE) }) if 'record' ne $ref->{kind};
    $far->again($s->client({%STEPS}), $token)->put($FILE, { resume => $token });
    is($s->counts->[0], 0, 'its session is known');
    whole($far);
    my ($other) = grep { $far->{dialect} ne $_ && has($PLUGIN{$_}) } sort keys %PLUGIN;
    if ('action' eq $ref->{kind} && defined $other) {
      $op->{points} = [$ref->{point}, { %{ $ref->{point} }, links => [{ %{ $s->{facts}[0] }, session => $other }],
        select => { %$select, '$action' => 'other' } }];
      $s->clear;
      refused(binary_resume_invalid => sub {
        $far->again($s->client, $token)->put($FILE, { resume => { %$token, dialect => $other } });
      });
      is_deeply($s->counts, [0, 0], 'nothing is sent');
    }
    1;
  };
  my $err = $@;
  $op->{points} = $points;
  die $err unless $done;
});

add('a request without a body states that length, once', sub {
  my (undef, $far) = @_;
  $far->does(undef, sub { $_[1]->say(500) });
  my $client = $far->{s}->client({ session => { chunk => $STEP, attempts => 1 } });
  my $h = $far->opened($client);
  is(ProjectNameBinarySupport::refused(sub { $h->put($FILE) })->status, 500, 'the append is refused');
  $client->binary->abort($h->token);
  is_deeply([map { [$_->{method}, $_->{length}, $_->{headers}{'transfer-encoding'}] } @{ $far->{s}->took }],
    [['PUT', 0, undef], ['PUT', 262144, undef], ['DELETE', 0, undef]], 'each states its own');
}, of => ['google']);

add('in test mode a file goes in a session of the mock\'s, and one that is ended is gone', sub {
  my (undef, $far) = @_;
  my $appends = 0;
  my $client = wrapped($far->{s}->offline, sub {
    my ($inner, @call) = @_;
    $appends++ if ($call[2]{transfer} || {})->{append};
    return $inner->(@call);
  });
  my $begun = sub {
    my $h = $far->opened($client);
    $appends = 0;
    refused(request_aborted => sub { $h->put($FILE, { chunk => $STEP }, { signal => sub { 1 < $appends } }) });
    return ($h, kept($h->token));
  };
  my ($h, $token) = $begun->();
  $h->put($FILE, { resume => $token });
  is($far->{s}->stored($client)->{etag}, '"' . substr(Digest::SHA::sha256_hex($FILE), 0, 32) . '"', 'the slot has it');
  is($appends, 3, 'it goes on with what is left');
  ($h, $token) = $begun->();
  $client->binary->abort($token);
  is(refused(binary_session_expired => sub { $h->put($FILE, { resume => $token }) })->status, 404, 'it is not there');
});

add('in test mode a session is one of the mock\'s own, and takes each byte once', sub {
  my (undef, $far) = @_;
  my ($first, $asks, $ends) = (sub { }, 0);
  my $client = wrapped($far->{s}->offline, sub {
    my ($inner, @call) = @_;
    $first->() if ($call[2]{transfer} || {})->{append} && 1 == ++$asks;
    return $inner->(@call);
  });
  my $h = $far->opened($client);
  my $put = sub {
    my ($url, $dialect) = @_;
    return $client->binary->link($url, { session => $dialect })->put($FILE, { chunk => $STEP });
  };
  my $url = $h->link('write')->{url};
  isnt($h->link('write')->{url}, $url, 'each link opens one of its own') if 'record' ne $far->{s}{ref}{kind};
  for my $other ('https://files.example.test/take', $url =~ s/\?.*//sr, $url =~ s{/p1/}{/p2/}r,
    $url =~ s/expires=/expires=9/r, $url =~ s/upload=/upload=9/r) {
    is(refused(binary_session_expired => sub { $put->($other, $far->{dialect}) })->status, 404, $other);
  }
  for my $other (grep { $far->{dialect} ne $_ && has($PLUGIN{$_}) } sort keys %PLUGIN) {
    refused(binary_session_expired => sub { $put->($url, $other) });
  }

  {
    my $clock = \&ProjectNameHelpers::now_ms;
    no warnings 'redefine';
    local *ProjectNameHelpers::now_ms = sub { 86_400_000 + $clock->() };
    is(refused(binary_session_expired => sub { $put->($url, $far->{dialect}) })->status, 404, 'a day later');
  }

  # The one has read that the session holds nothing as the other sends it all.
  $asks = 0;
  $first = sub { $ends = eval { $put->($url, $far->{dialect}); 1 } };
  eval { $put->($url, $far->{dialect}) };
  ok($ends, 'one that sends it all at once goes');
  is($far->{s}->stored($client)->{etag}, '"' . substr(Digest::SHA::sha256_hex($FILE), 0, 32) . '"', 'the slot has one file');
  refused('graph' eq $far->{dialect} ? 'binary_session_expired' : 'binary_session_conflict',
    sub { $put->($url, $far->{dialect}) });
  $first = undef;
});

add('in test mode a session\'s own answers are whole, whatever the network does to a file', sub {
  my (undef, $far) = @_;
  my $client = $far->{s}->offline({ body => { corrupt => { at => 1 } } });
  $far->opened($client)->put($FILE, { chunk => $STEP });
  is($far->{s}->stored($client)->{size}, $SIZE, 'the slot has the file');
});

# What a far end answers to a read of the offset, to an append, to the last one, to an
# offset of no size, and to a request to end it.
my %ANSWERS = (
  tus => [[200, { 'upload-offset' => '0', 'upload-length' => '10' }], [204, { 'upload-offset' => '5' }],
    [204, { 'upload-offset' => '10' }], [200, { 'upload-offset' => '0' }], [204, {}]],
  ietf => [[204, { 'upload-offset' => '0', 'upload-complete' => '?0', 'upload-length' => '10' }],
    [204, { 'upload-offset' => '5', 'upload-complete' => '?0' }], [200, { 'upload-offset' => '10', 'upload-complete' => '?1' }],
    [204, { 'upload-offset' => '0', 'upload-complete' => '?0' }], [204, {}]],
  google => [[308, {}], [308, { range => 'bytes=0-4' }], [200, {}, { id => 'r1' }], [308, {}], [499, {}]],
  graph => [[200, {}, { expirationDateTime => 'then', nextExpectedRanges => ['0-'] }],
    [202, {}, { expirationDateTime => 'then', nextExpectedRanges => ['5-'] }], [201, {}, { id => 'r1' }],
    [200, {}, { expirationDateTime => 'then', nextExpectedRanges => ['0-'] }], [204, {}]],
);
my %OWN = (tus => { 'tus-resumable' => '1.0.0' }, ietf => { 'upload-draft-interop-version' => '11' });

add('in test mode a session answers as its protocol has it', sub {
  my (undef, $far) = @_;
  my $dialect = $far->{dialect};
  my $answer = $far->{s}->client->{_binary}{plugins}{ $PLUGIN{$dialect} }{link}{far}{answer};
  my @said = map {
    my ($phase, $offset, $size) = @$_;
    my $got = $answer->({ phase => $phase, offset => $offset, size => $size,
      complete => (10 == ($offset // 0) ? 1 : 0), record => { id => 'r1' }, expires => 'then' });
    [$got->{status}, $got->{headers} || {}, grep { defined } $got->{json}];
  } [offset => 0, 10], [append => 5, 10], [append => 10, 10], [offset => 0, undef], [abandon => undef, 10];
  is_deeply(\@said, [map {
    my ($status, $headers, @json) = @$_;
    [$status, { %{ $OWN{$dialect} || {} }, %$headers }, @json];
  } @{ $ANSWERS{$dialect} }], 'each of its answers');
});

add('a token that no upload wrote is refused before a request goes', sub {
  my (undef, $far) = @_;
  my $s = $far->{s};
  my $client = $s->client({%STEPS});
  my $url = "$s->{far}/files/take?sig=" . signature(1);
  my $token = halved($far, $far->opened($client));
  $s->clear;
  my $many = '9' x 5000;
  for my $bad (['user name or a password', url => $url =~ s{//}{//:pw@}r],
    ['user name or a password', url => $url =~ s{//}{//me@}r], ['no SHA-256', sha256 => 7],
    map { my $name = $_; map { ['', $name => $_] } $many, 0 + $many } qw(offset size)) {
    my ($says, @is) = @$bad;
    refused(binary_resume_invalid => sub { $far->again($client, $token)->put($FILE, { resume => { %$token, @is } }) },
      $says);
  }
  my %own = ('binary$' => 'session', entity => 'link', slot => '', dialect => $far->{dialect}, url => $url,
    match => {}, size => $SIZE, offset => 0);
  refused(binary_resume_invalid => sub { $client->binary->abort({ %own, @$_ }) }, 'no slot')
    for [slot => 'take'], [dialect => 'zip'], [entity => 'no-such'];
  is_deeply($s->counts, [0, 0], 'nothing is sent');
  $client->binary->abort(\%own);
  is($far->nth(1)->{gone}, 1, 'one that could be is taken');
});

add('the JSON of an answer is read where a supplied fetch gives that alone', sub {
  my (undef, $far) = @_;
  my $fetch = sub {
    my ($url, $def) = @_;
    my ($res, $err) = $ProjectNameUtilities::DefaultHttpFetch->($url, $def);
    return ($res, $err) if !$res || 0 != index $url, $far->{s}{far};
    my $text = drained($res);
    return ({ (map { ($_ => $res->{$_}) } qw(status statusText headers)),
      json => sub { '' eq $text ? undef : $JSON->decode($text) } }, undef);
  };
  my $h = $far->opened($far->{s}->client({%STEPS}, {}, { system => { fetch => $fetch } }));
  $h->put($FILE);
  whole($far);
  is_deeply($h->info->{answer}, { id => 'far-1', name => 'take.bin' }, 'and told of');
}, of => [qw(google graph)]);

add('an answer that is no JSON tells of none, and is not worth a warning', sub {
  my (undef, $far) = @_;
  $far->does(undef, sub { 3 == $_[0] && $_[1]->say('graph' eq $far->{dialect} ? 200 : 201, {}, 'it is there') });
  my $h = $far->opened($far->{s}->client({%STEPS}));
  my @warned;
  local $SIG{__WARN__} = sub { push @warned, @_ };
  $h->put($FILE);
  whole($far);
  is_deeply([$h->info->{answer}, @warned], [undef], 'neither');
}, of => [qw(google graph)]);

add('a link of the caller\'s own opens a session, and its token names it', sub {
  my (undef, $far) = @_;
  my $s = $far->{s};
  my $url = "$s->{far}/files/take?sig=" . signature(1);
  my $by = sub { $s->client({%STEPS})->binary->link($url, { session => $far->{dialect} }) };
  my $token = halved($far, $by->());
  is($token->{url}, $url, 'the token has the link');
  my $next = $by->();
  is(Scalar::Util::refaddr($next->put($FILE, { resume => $token })), Scalar::Util::refaddr($next), 'it answers itself');
  whole($far);
  is_deeply([$s->counts->[0], $next->info->{size}], [0, $SIZE], 'by that session alone');
  refused(binary_link_refused => sub { $next->bytes });
});

sub modelled {
  my (undef, $far) = @_;
  $far->opened($far->{s}->client({%STEPS}))->put($FILE);
  whole($far);
  return;
}

sub unplugged {
  my (undef, $far) = @_;
  refused(binary_feature_inactive => sub { $far->opened($far->{s}->client)->put($FILE) }, $PLUGIN{ $far->{dialect} });
  return;
}

my @SLOTS = grep { 'write' eq $_->{way} } ProjectNameBinarySupport::link_slots(sort keys %PLUGIN);

# Each session that the model states, and the cases in each dialect: all on the first slot,
# of those that no operation writes itself before any other, and on another kind the first.
sub cases {
  my (@out, %kinds);
  for my $ref (@SLOTS) {
    push @out, map { [$ref, $_->{session}, 'a file goes by the link that the model itself states', undef, \&modelled] }
      grep { $ref->{slot} eq $_->{slot} && has($PLUGIN{ $_->{session} // '' } // '') } @{ $ref->{point}{links} };
  }
  my $direct = sub { return scalar(my @ops = ProjectNameBinarySupport::direct_ops(@{ $_[0] }{qw(entity slot way)})) };
  my @firsts = grep { !$kinds{ $_->{kind} }++ } sort { $direct->($a) <=> $direct->($b) } @SLOTS;
  for my $i (0 .. $#firsts) {
    for my $dialect (sort keys %PLUGIN) {
      my $more = { session => $dialect };
      if (!has($PLUGIN{$dialect})) {
        push @out, [$firsts[$i], $dialect, 'without its plugin a session is refused by that name', $more, \&unplugged];
        next;
      }
      push @out, map { [$firsts[$i], $dialect, $_->{name}, $more, $_->{run}] } grep {
        my $case = $_;
        (grep { $dialect eq $_ } @{ $case->{of} }) && !grep { !has($_) } @{ $case->{needs} };
      } $i ? $CASES[0] : @CASES;
    }
  }
  return @out;
}

my $LACKS = 'MSWin32' eq $^O ? 'this perl forks threads (Windows)'
  : !has('indirect') ? 'this SDK does not have the indirect plugin active'
  : @SLOTS ? undef : 'this SDK declares no slot that such a session writes';

counted('linked sessions', $LACKS, map {
  my ($ref, $dialect, $name, $more, $run) = @$_;
  ["$ref->{entity}.$ref->{op}:$ref->{slot} $dialect: $name", sub {
    my ($dir) = @_;
    return ProjectNameBinaryFarWorld->with($ref, $more,
      sub { $run->($dir, ProjectNameBinaryFarVendor->new($_[0], $dialect)) });
  }];
} cases());

done_testing();
