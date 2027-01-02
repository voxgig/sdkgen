#!perl
# ProjectName SDK binary feature: files that go by a link
#
# What the shared cases of a link cannot say: streams and files on a disk, real sockets,
# a call that is given up on, and hooks. One far end is the API, whose answers hand the
# links out; one on another host is the storage that they lead to.

use strict;
use warnings;
use Test::More;
use FindBin;
use Cwd ();
use Digest::SHA ();
use IO::Compress::Gzip ();
use Scalar::Util ();
use Time::HiRes ();

BEGIN { require(Cwd::abs_path("$FindBin::Bin/link_support.pm")) }

package ProjectNameBinaryFar;

our ($SIZE, $FILE, $ETAG, $BLOCK, $HUGE, $MOST);
my ($TRUE, $FALSE, $JSON, $CONFIG) = ($ProjectNameBinarySupport::TRUE, $ProjectNameBinarySupport::FALSE,
  $ProjectNameBinarySupport::JSON, $ProjectNameBinarySupport::CONFIG);

my %ALL = (read => [], write => [], own => []);

# A case needs plugins, or `:form`, `:end`, a feature, and `:again`: a link that is asked
# for again, as a record's cannot be.
sub add {
  my ($way, $name, $needs, $run) = @_;
  push @{ $ALL{$way} }, { name => $name, needs => $needs, run => $run };
  return;
}

my @RESUMES = qw(fs resume);
# The headers of a request that carries a file.
my @SENT = qw(accept-encoding content-length content-type transfer-encoding);

sub error_of { return ProjectNameBinarySupport::refused(@_) }

# Some members of a map, with none made in it.
sub of {
  my ($map, @names) = @_;
  return [map { $map ? scalar $map->{$_} : undef } @names];
}

# How many files a folder has, those among them whose names begin with a dot.
sub kept_in {
  my ($dir) = @_;
  opendir my $held, $dir or die "$dir: $!";
  return scalar grep { !/\A\.\.?\z/ } readdir $held;
}

# Reads the file in each way that this SDK has, and says how many those are.
sub readings {
  my ($far, $dir) = @_;
  my $whole = sub {
    my ($reader, $all) = ($_[0], '');
    while (defined(my $chunk = $reader->read)) { $all .= $chunk }
    return $all;
  };
  my @ways = (['bytes', sub { $far->bytes }]);
  push @ways, ['stream', sub { $whole->($far->stream) }], ['open', sub { $whole->($far->open) }],
    ['pipe', sub { my $all = ''; $far->pipe(sub { $all .= $_[0] }); $all }] if has('stream');
  push @ways, ['save', sub { $far->save("$dir/own.bin"); slurp("$dir/own.bin") }],
    ['saveInto', sub { $far->saveInto($dir); slurp("$dir/take.bin") }] if has('fs');
  for my $way (@ways) {
    my ($name, $read) = @$way;
    ok($FILE eq $read->(), "$name gives the file");
  }
  return scalar @ways;
}

# Saves the slot's file, by a client of its own, where the save is cut short.
sub saved {
  my ($s, $dir, $binary, $opts) = @_;
  my @seen;
  my (undef, $h) = $s->on($s->client($binary));
  $h->save("$dir/own.bin", { overwrite => 1, %{ $opts || {} } }, { progress => sub { push @seen, $_[0] } });
  ok($FILE eq slurp("$dir/own.bin"), 'the file is saved');
  is($seen[-1]{count}, $SIZE, 'all of it is told of');
  return [scalar @{ $s->asked }, $s->sigs, $seen[-1]{attempt}];
}

add(read => 'each way of reading gives the file, and nothing of the client goes with it', [], sub {
  my ($dir, $s) = @_;
  my ($ent, $h) = $s->on($s->client);
  my $held = $JSON->encode($ent->data_get);
  my $ways = readings($h, $dir);
  my $took = $s->took;
  is(scalar @$took, $ways, 'by a request for each');
  for my $got (@$took) {
    bare($got, 'accept-encoding');
    is($got->{headers}{'accept-encoding'}, 'identity', 'which asks for the bytes as they are');
  }
  # Only a load answers the entity's own record.
  is($held eq $JSON->encode($ent->data_get) ? 1 : 0, 'load' eq $s->{ref}{kind} ? 0 : 1, 'its entity holds its record');
  is_deeply(of($h->info, qw(size name)), [$SIZE, 'take.bin'], 'and the handle what the answer said');
});

add(read => 'a file of 64 MB is read in constant memory', [], sub {
  my ($dir, $s) = @_;
  $s->holds(sub {
    my (undef, $got) = @_;
    $got->head(200, { 'content-length' => $HUGE });
    $got->write($BLOCK) for 1 .. $HUGE / length $BLOCK;
    return 1;
  });
  my (undef, $h) = $s->on($s->client);
  my @ways;
  push @ways, ['pipe', sub { my ($hash, $moved) = @_; $h->pipe(sub { $hash->add($_[0]); $moved->() }) }] if has('stream');
  push @ways, ['save', sub {
    my ($hash, $moved) = @_;
    $h->save("$dir/huge.bin", undef, { progress => $moved });
    $hash->addfile("$dir/huge.bin", 'b');
  }] if has('fs');
  for my $way (@ways) {
    my ($name, $read) = @$way;
    my $hash = Digest::SHA->new(256);
    my $grew = grown(sub { $read->($hash, $_[0]) });
    is($hash->hexdigest, huge_sum(), "$name gives the file");
    cmp_ok($grew, '<', $MOST, "$name holds little of it");
  }
});

add(read => 'a file cut short, one that stalls, and no answer at all', [], sub {
  my (undef, $s) = @_;
  my (undef, $h) = $s->on($s->client({ idle => 100 }));
  $s->holds(sub { broken($_[1]) });
  refused(binary_truncated => sub { $h->bytes });
  $s->holds(sub { stalled($_[1]) || 1 });
  is(refused(timeout => sub { $h->bytes })->{timeout}{kind}, 'idle', 'for what it waited in vain');
  $s->states(sub { +{ url => 'http://localhost:1/files/take' } });
  (undef, $h) = $s->on($s->client);
  is(error_of(sub { $h->bytes })->status, -1, 'no answer has no status');
});

add(read => 'a save that breaks goes on by its link, from the bytes it has', \@RESUMES, sub {
  my ($dir, $s) = @_;
  $s->holds(sub { 1 == $_[0] && broken($_[1]) });
  is_deeply(saved($s, $dir), [$s->asks, '1,1', 2], 'by one link, in two attempts');
  my $again = $s->took->[1];
  bare($again, qw(accept-encoding range if-range));
  is_deeply(of($again->{headers}, qw(range if-range)), ['bytes=1000-69999', $ETAG], 'and asks for the rest alone');
});

add(read => 'one that breaks past the end of its link goes on by another', [@RESUMES, ':again'], sub {
  my ($dir, $s) = @_;
  # A lifetime counts from the answer: the first is over once it is used.
  $s->states(sub { +{ expires => 1 } });
  $s->holds(sub { 1 == $_[0] && broken($_[1]) });
  is_deeply(saved($s, $dir), [2, '1,2', 2], 'a link that is over is not used again');
  $s->clear;
  $s->states(undef);
  $s->holds(sub { 2 == $_[0] ? $_[1]->say(403) : 1 == $_[0] && broken($_[1]) });
  is_deeply(saved($s, $dir), [2, '1,1,2', 3], 'nor is one that is refused');
});

add(read => 'one whose next link is refused too asks no further, and keeps what it has', \@RESUMES, sub {
  my ($dir, $s) = @_;
  $s->holds(sub { 1 < $_[0] ? $_[1]->say(403) : broken($_[1]) });
  my $err = refused(binary_link_expired => sub { saved($s, $dir, {}, { keepPartial => 1 }) });
  is_deeply([$s->counts, $err->status], [[2 * $s->asks, 2 + $s->asks], 403], 'it asks each once');
  is($err->{resume}{offset}, 1000, 'its token says how much it has');
  is(kept_in($dir), 1, 'which is there');
});

add(read => "a kept part's token holds no link, and goes on in another client by a new one", \@RESUMES, sub {
  my ($dir, $s) = @_;
  $s->holds(sub { broken($_[1]) });
  my $err = refused(binary_truncated => sub { saved($s, $dir, { attempts => 1 }, { keepPartial => 1 }) });
  my $text = $JSON->encode($err->{resume});
  unlike($text, qr/sig|http/, 'no link is in it');
  $s->holds(undef);
  $s->clear;
  is(saved($s, $dir, {}, { resume => $JSON->decode($text) })->[0], $s->asks, 'a link is asked for');
  is_deeply([map { $_->{headers}{range} } @{ $s->took }], ['bytes=1000-69999'], 'and the rest by it');
});

add(read => 'a save that gives up the part that an earlier one kept takes its token along', \@RESUMES, sub {
  my ($dir, $s) = @_;
  $s->holds(sub { broken($_[1]) });
  my (undef, $h) = $s->on($s->client({ attempts => 1 }));
  refused(binary_truncated => sub { $h->save("$dir/own.bin", { keepPartial => 1 }) });
  my $token = $h->token;
  is_deeply([$token->{offset}, kept_in($dir)], [1000, 1], 'it keeps what came');
  refused(binary_truncated => sub { $h->save("$dir/own.bin", { resume => $token }) });
  is_deeply([scalar $h->token, kept_in($dir)], [undef, 0], 'and then neither');
});

add(read => 'a stream that is let go before its end closes its connection', ['stream'], sub {
  my (undef, $s) = @_;
  $s->holds(sub { push @{ $s->{state}{gone} }, stalled($_[1]); 1 });
  my (undef, $h) = $s->on($s->client);
  $h->stream->cancel;
  # One that nothing refers to any more is let go as well.
  $h->stream;
  is_deeply($s->state->{gone}, [1, 1], 'the far end sees it go');
});

add(read => "a redirect is followed with nothing of the client's, where hosts let it", [], sub {
  my (undef, $s) = @_;
  $s->holds(sub { 0 > index($_[1]{path}, '/back') && $_[1]->say(302, { location => "$s->{api}/files/back" }) });
  my (undef, $h) = $s->on($s->client);
  ok($FILE eq $h->bytes, 'it leads to the file');
  my $took = $s->took;
  is(scalar @$took, 2, 'by two requests');
  bare($took->[1], 'accept-encoding');
  my $other = $s->{far} =~ s/localhost/0.0.0.0/r;
  $s->holds(sub { $_[1]->say(302, { location => "$other/files/next" }) });
  refused(binary_redirect_refused => sub { $h->bytes });
});

# A request whose answer has not begun runs to its end, and the call goes no further.
add(read => 'a call given up on fails as soon as it can, and sends no more', [], sub {
  my (undef, $s) = @_;
  my $client = $s->client;
  my $read = sub {
    my ($where, $links, $files) = @_;
    my (undef, $h) = $s->on($client);
    $s->clear;
    my $signal = $s->signal;
    soon(sub { refused(request_aborted => sub { $h->bytes(undef, { signal => $signal }) }, undef) });
    is_deeply($s->counts, [$links, $files], "$where: nothing follows");
  };
  $s->holds(sub { broken($_[1]); $s->stop; push @{ $s->{state}{gone} }, $_[1]->gone });
  $read->('as the file comes', $s->asks, 1);
  is_deeply($s->state->{gone}, [1], 'its connection is closed');
  $s->holds(sub { $_[1]->say(202, { 'retry-after' => 15 }); $s->stop });
  $read->('in a wait for the file', $s->asks, 1);
  $s->holds(sub { $_[1]->read; $s->stop; 0 });
  $read->("before the file's answer", $s->asks, 1);
  return unless $s->asks;
  $s->holds(undef);
  $s->hands(sub { $_[1]->read; $s->stop; 0 });
  $read->('as its link is asked for', 1, 0);
});

add(read => 'a call that a hook gives up on sends no request for the file', [], sub {
  my (undef, $s) = @_;
  my (undef, $h) = $s->on(hooked($s->client, sub { $s->stop if 'PreResponse' eq $_[0] }));
  my $signal = $s->signal;
  $s->stop unless $s->asks;
  refused(request_aborted => sub { $h->bytes(undef, { signal => $signal }) });
  is(scalar @{ $s->took }, 0, 'the storage is not asked');
});

add(read => 'a call is one run of the pipeline, done after its file, and leaves nothing behind', [], sub {
  my (undef, $s) = @_;
  my (@stages, @left);
  my $client = hooked($s->client, sub {
    my ($stage, $ctx) = @_;
    push @stages, "$stage:" . @{ $s->took };
    for my $held ($ctx, $ctx->{transfer}) {
      push @left, $held;
      Scalar::Util::weaken($left[-1]);
    }
  });
  my (undef, $h) = $s->on($client);
  (@stages, @left) = ();
  $h->bytes;
  is_deeply(\@stages, [qw(PrePoint:0 PreSpec:0 PreRequest:0 PreResponse:0 PreResult:1 PreDone:1)], 'its stages');
  is_deeply([grep { defined } @left], [], 'its context and its transfer go with it');
});

add(read => 'a wrapper that adds a header to each request fails every leg', [], sub {
  my (undef, $s) = @_;
  my $client = $s->client;
  my (undef, $h) = $s->on($client);
  wrapped($client, sub {
    my ($inner, $ctx, $url, $def) = @_;
    return $inner->($ctx, $url, { %$def, headers => { %{ $def->{headers} || {} }, 'x-trace' => 't1' } });
  });
  refused(binary_link_refused => sub { $h->bytes });
  is(scalar @{ $s->took }, 0, 'the storage is not asked');
});

add(read => "the deadline of the timeout feature holds the request for a link, and not the file's", [':timeout'], sub {
  my (undef, $s) = @_;
  my $client = $s->client({}, { timeout => { active => $TRUE, ms => 300 } });
  $s->holds(sub { Time::HiRes::sleep(0.5); 0 });
  my (undef, $h) = $s->on($client);
  ok($FILE eq $h->bytes, 'the file takes as long as it takes');
  return unless $s->asks;
  $s->clear;
  $s->hands(sub { Time::HiRes::sleep(0.5); 0 });
  (undef, $h) = $s->on($client);
  refused(timeout => sub { $h->bytes });
  is(scalar @{ $s->took }, 0, 'a link that is late is not used');
});

# This SDK makes one call at a time, but what one calls back can make another.
add(read => 'a call made as the file of another comes takes a link of its own', [':again'], sub {
  my (undef, $s) = @_;
  my $client = $s->client;
  my ($one, $other) = map { ($s->on($client))[1] } 1, 2;
  my $inner;
  my $outer = $one->bytes(undef, { progress => sub { $inner //= $other->bytes } });
  ok($FILE eq $outer && $FILE eq $inner, 'each reads its file');
  is($s->sigs, '1,2', 'by its own link');
});

add(read => "what a wrapper of a program's own sends once its call is over is as bare", [], sub {
  my (undef, $s) = @_;
  my $late;
  my (undef, $h) = $s->on(wrapped($s->client, sub {
    my ($inner, $ctx, $url, $def) = @_;
    return $inner->($ctx, $url, $def) if 0 != index $url, $s->{far};
    $late = sub { $inner->($ctx, $url, $def) };
    return (undef, 'given up');
  }));
  like(error_of(sub { $h->bytes }), qr/given up/, 'the call is over');
  my ($res) = $late->();
  is($res->{status}, 200, 'and its request goes after it');
  $res->{cancel}->() if $res->{cancel};
  bare($s->took->[0], 'accept-encoding');
});

for my $way (qw(read write)) {
  add($way => 'a link asked for again goes under a key of its own', [':again', ':idempotency'], sub {
    my (undef, $s) = @_;
    $s->holds(sub { 1 == $_[0] && $_[1]->say(403) });
    my $keyed = 'GET' ne $s->{ref}{point}{method};
    for my $name (qw(idempotency-key x-once)) {
      my $client = $s->client({}, { idempotency => { active => $TRUE, header => $name } });
      for my $key (($keyed ? undef : ()), 'mine') {
        my (undef, $h) = $s->on($client);
        $s->clear;
        my $headers = { defined $key ? ($name => $key) : () };
        if ('write' eq $way) { $h->put($FILE, {}, { headers => $headers }) }
        else { ok($FILE eq $h->bytes(undef, { headers => $headers }), 'the second link gives the file') }
        my @sent = map { $_->{headers}{$name} // '' } @{ $s->asked };
        ok(2 == @sent && $sent[0] ne $sent[1] && !grep({ '' eq $_ || /,/ } @sent), "under @sent");
        is(ProjectNameBinarySupport::record($client, 'idempotency')->{last}, $sent[1], 'its record has the last') if $keyed;
        bare($_, qw(accept-encoding content-length content-type)) for @{ $s->took };
      }
    }
  });
}

add(read => 'a file that is not ready is waited for as long as it says, where nothing limits that', [], sub {
  my (undef, $s) = @_;
  $s->holds(sub {
    push @{ $s->{state}{came} }, Time::HiRes::time();
    return 1 == $_[0] && $_[1]->say(202, { 'retry-after' => 1 });
  });
  my (undef, $h) = $s->on($s->client({ idle => 0 }));
  ok($FILE eq $h->bytes, 'it comes then');
  my ($first, $second) = @{ $s->state->{came} };
  cmp_ok($second - $first, '>', 0.9, 'a second later');
});

add(read => 'a refusal that says when to ask again is no file that is not ready', [], sub {
  my (undef, $s) = @_;
  $s->holds(sub { $_[1]->read; $_[1]->say(503, { 'retry-after' => '0' }) });
  my (undef, $h) = $s->on($s->client);
  is(refused(binary_link_failed => sub { $h->bytes })->{status}, 503, 'its status');
  is_deeply($s->counts, [$s->asks, 1], 'it is asked once');
});

add(read => 'a file that is to be ready at a time is asked for again then', [], sub {
  my (undef, $s) = @_;
  $s->holds(sub { 1 == $_[0] && $_[1]->say(202, { 'retry-after' => header_time(1) }) });
  my (undef, $h) = $s->on($s->client);
  soon(sub { ok($FILE eq $h->bytes, 'it comes then') });
  is($s->sigs, '1,1', 'by the one link');
});

add(read => 'a file is asked for uncoded, unless the client leaves that to the storage', [], sub {
  my (undef, $s) = @_;
  for my $case ([undef, 'identity'], [$FALSE, undef]) {
    my ($asks, $coding) = @$case;
    my (undef, $h) = $s->on($s->client({ defined $asks ? (identity => $asks) : () }));
    $s->clear;
    ok($FILE eq $h->bytes, 'it gives the file');
    is_deeply([map { $_->{headers}{'accept-encoding'} } @{ $s->took }], [$coding], 'what it asks for');
  }
});

add(read => 'a link that a header states is asked for again in that header', [':again'], sub {
  my (undef, $s) = @_;
  $s->{facts}[0]{url} = 'header:x-take';
  $s->holds(sub { 1 == $_[0] && $_[1]->say(403) });
  ok($FILE eq ($s->on($s->client))[1]->bytes, 'it gives the file');
  is($s->sigs, '1,2', 'by another link');
});

add(read => 'each header that a link needs can have a place of its own in the answer', [], sub {
  my (undef, $s) = @_;
  $s->{facts}[0]{headers} = { 'X-Way' => 'link.method' };
  $s->states(sub { +{ method => 'GET' } });
  ok($FILE eq ($s->on($s->client))[1]->bytes, 'it gives the file');
  is($s->took->[0]{headers}{'x-way'}, 'GET', 'asked for with that header');
});

add(read => 'an operation that goes without a key is asked again without one', [':again'], sub {
  my (undef, $s) = @_;
  $s->holds(sub { 1 == $_[0] && $_[1]->say(403) });
  ok($FILE eq ($s->on($s->client))[1]->bytes, 'it gives the file');
  my ($first, $again) = map { [sort keys %{ $_->{headers} }] } @{ $s->asked };
  is_deeply($again, $first, 'with the headers that it had');
});

add(read => 'an answer that is a list hands out the link of its first record, and an empty one none', [':again'], sub {
  my (undef, $s) = @_;
  my ($client, $many) = ($s->client, 2);
  my $utility = $client->get_root_ctx->{utility};
  my $inner = $utility->{transform_response};
  $utility->{transform_response} = sub {
    my ($ctx) = @_;
    my $one = $inner->($ctx);
    return $ctx->{result}{resdata} = [($one) x $many];
  };
  my (undef, $h) = $s->on($client);
  ok($FILE eq $h->bytes, 'it gives the file of the first');
  $many = 0;
  refused(binary_link_missing => sub { $h->bytes });
});

add(read => 'an action is asked for its link, whatever its entity holds', [':again'], sub {
  my (undef, $s) = @_;
  my ($ent, $h) = $s->on($s->client);
  $ent->data_set({ %{ $ent->data_get },
    link => { href => "$s->{far}/files/take?sig=" . signature(9), until => '2999-01-01T00:00:00Z' } });
  ok($FILE eq $h->bytes, 'it gives the file');
  is_deeply($s->counts, ['load' eq $s->{ref}{kind} ? 0 : 1, 1], 'what loads the entity is not asked again');
});

add(read => 'an answer that is not read is let go, whatever the transport leaves open', [':again'], sub {
  my (undef, $s) = @_;
  my ($stop, $gives_up) = (0, 0);
  my $client = $s->client;
  my $bodies = left($client, $s->{far}, '', sub { $stop = $gives_up });
  my $long = 'x' x 200000;
  $s->holds(sub {
    1 == $_[0] ? $_[1]->say(202, { 'retry-after' => '0' }, $long) : 2 == $_[0] && $_[1]->say(403, {}, $long);
  });
  my (undef, $h) = $s->on($client);
  ok($FILE eq $h->bytes(undef, { signal => sub { $stop } }), 'it gives the file');
  is($s->sigs, '1,1,2', 'by a second link');
  $gives_up = 1;
  refused(request_aborted => sub { $h->bytes(undef, { signal => sub { $stop } }) });
  is_deeply([map { $_->ended } @$bodies], [(1) x 4], 'each answer is let go');
});

add(read => 'a digest in a form that is none counts as no digest', ['digest'], sub {
  my (undef, $s) = @_;
  $s->{facts}[0]{digest} = 'link.sum';
  for my $none ('z' x 64, '-' x 43, 'sha-256=:' . 'z' x 64 . ':') {
    $s->states(sub { +{ digest => $none } });
    ok($FILE eq ($s->on($s->client))[1]->bytes, "$none is none");
  }
  $s->states(sub { +{ digest => '0' x 64 } });
  refused(binary_digest_mismatch => sub { ($s->on($s->client))[1]->bytes });
});

add(read => "a link at the API is asked with the headers of the call and the client's own", [], sub {
  my (undef, $s) = @_;
  $s->states(sub { +{ url => '/files/take?sig=' . signature($_[0]) } });
  my (undef, $h) = $s->on($s->client);
  my $mine = { Accept => 'audio/wav', 'x-call' => 'c1' };
  ok($FILE eq $h->bytes(undef, { headers => $mine }), 'it gives the file');
  is_deeply($mine, { Accept => 'audio/wav', 'x-call' => 'c1' }, 'and changes nothing of what it is given');
  is_deeply(of($s->took->[0]{headers}, qw(accept x-call x-canary)), ['audio/wav', 'c1', $ProjectNameBinarySupport::CANARY],
    'as any call to the API');
});

# What a link states for itself is a secret of its call. An entity's record that holds the
# link is its program's own.
my $OWN = 'own-5Vd8Yq2mHj';

for my $way (qw(read write)) {
  add($way => 'no stage of a call shows what its link states for itself', [], sub {
    my (undef, $s) = @_;
    return pass('the record holds the link') unless $s->asks;
    $s->states(sub { +{ headers => { 'x-part' => $OWN } } });
    my ($client, $raw) = ($s->client, 0);
    my $shown = showing($client, $OWN);
    hooked($client, sub { $raw++ if 'PreResponse' eq $_[0] && 0 <= index $_[1]{response}{body}, $OWN });
    my $call = sub { my (undef, $h) = $s->on($client); 'read' eq $way ? $h->bytes : $h->put($FILE) };
    $call->();
    $s->holds(sub { $_[1]->read; $_[1]->say(500) });
    refused(binary_link_failed => $call);
    is_deeply([$shown, map { $_->{headers}{'x-part'} } @{ $s->took }], [[], $OWN, $OWN], 'it goes, and is not shown');
    is($raw, 2, 'though the answer that hands the link out has it');
  });

  add($way => 'another place that an answer at a link names is a secret of the whole call, as the link is', [':again'], sub {
    my (undef, $s) = @_;
    my $kept = signature('kept');
    $s->holds(sub { 1 == $_[0] && do { $_[1]->read; $_[1]->say(403, { location => "$s->{api}/files/$kept" }) } });
    my ($client, $said) = ($s->client);
    hooked($client, sub { $said = $client->get_utility->{clean}->($_[1], "at $s->{api}/files/$kept") if 'PreDone' eq $_[0] });
    my (undef, $h) = $s->on($client);
    'read' eq $way ? $h->bytes : $h->put($FILE);
    unlike($said, qr/\Q$kept/, 'it is hidden');
  });

  add($way => "the link to another slot's file, beside this one's, is not taken for it", [], sub {
    my (undef, $s) = @_;
    my ($point, $own) = ($s->{ref}{point}, $s->{facts});
    my $ok = eval {
      $point->{links} = [{ %{ $own->[0] }, slot => 'another', url => 'another.href' }, @$own];
      $s->clear;
      my (undef, $h) = $s->on($s->client);
      'read' eq $way ? $h->bytes : $h->put($FILE);
      1;
    };
    my $err = $@;
    $point->{links} = $own;
    die $err unless $ok;
    is_deeply([map { $_->{path} =~ s/\?.*//sr } @{ $s->took }], ['/files/take'], 'its own is asked');
  });

  add($way => 'a link relative to its answer is sought from where a redirect took the request', [], sub {
    my (undef, $s) = @_;
    # The transport follows a redirect of a GET alone.
    return pass('no GET answers the link') unless $s->asks && 'GET' eq $s->{ref}{point}{method};
    my $path = 'files/take?sig=' . signature(1);
    $s->states(sub { +{ url => $path } });
    $s->hands(sub { 1 == $_[0] && do { $_[1]->read; $_[1]->say(307, { location => '/record' }) } });
    my (undef, $h) = $s->on($s->client);
    'read' eq $way ? $h->bytes : $h->put($FILE);
    is_deeply([scalar @{ $s->asked }, map { $_->{path} } @{ $s->took }], [2, "/$path"], 'at the root');
  });

  add($way => "a call is counted once, by a link, as the slot's own operation", [':metrics', ':audit'], sub {
    my (undef, $s) = @_;
    my $ref = $s->{ref};
    my $client = $s->client({}, { metrics => { active => $TRUE }, audit => { active => $TRUE } });
    my ($op) = 'read' eq $way ? 'load' : ((grep { $_ eq $ref->{op} } qw(create update patch)), 'update');
    my (undef, $h) = $s->on($client);
    my ($metrics, $audit) = map { ProjectNameBinarySupport::record($client, $_) } qw(metrics audit);
    my $records = $audit->{records};
    my ($count, %before) = (scalar @$records, map { ($_ => 1) } keys %{ $metrics->{ops} });
    'read' eq $way ? $h->bytes : $h->put($FILE);
    my $key = "$ref->{entity}.$op" . ('' eq $ref->{slot} ? '' : ":$ref->{slot}");
    is_deeply([scalar @$records, grep { !$before{$_} } keys %{ $metrics->{ops} }], [$count + 1, $key], 'where');
    my %moved = (read => 0, written => 0, ('read' eq $way ? 'read' : 'written') => $SIZE);
    is_deeply(of($metrics->{ops}{$key}, qw(count ok bytes via)), [1, 1, \%moved, { link => 1 }], 'what');
    is_deeply(of($records->[-1], qw(entity op via bytes outcome status)),
      [$ref->{entity}, $op, 'link', $SIZE, 'ok', 200], 'its record');
  });

  add($way => 'a refusal is told of in its own words, in whatever coding they come', [], sub {
    my (undef, $s) = @_;
    my $words = 'The signature does not fit.';
    IO::Compress::Gzip::gzip(\$words, \my $coded);
    my $head = { 'content-type' => 'text/plain', 'content-encoding' => 'gzip' };
    # Text that is not coded as it says is told of by its status alone.
    for my $is ([$coded, $words], ['no gzip', '403']) {
      my ($sent, $says) = @$is;
      $s->holds(sub { $_[1]->read; $_[1]->say(403, $head, $sent) });
      my (undef, $h) = $s->on($s->client);
      refused(binary_link_expired => sub { 'read' eq $way ? $h->bytes : $h->put($FILE) }, $says);
    }
  });

  add($way => 'a call that is over, or has failed, leaves neither its context nor its file', [], sub {
    my ($dir, $s) = @_;
    my @reads = (['bytes()', sub { undef }, sub { $_[0]->bytes }]);
    push @reads, ['stream()', sub { undef }, sub { my $from = $_[0]->stream; 1 while defined $from->read }] if has('stream');
    for my $fails (0, 1) {
      $s->holds($fails ? sub { $_[1]->read; $_[1]->say(500) } : undef);
      for my $of ('read' eq $way ? @reads : sources($s->client, $dir)) {
        my ($what, $make, $reads) = @$of;
        my $client = $s->client;
        my $left = outliving($client, $make, sub {
          my ($file) = @_;
          my (undef, $h) = $s->on($client);
          my $call = sub { 'read' eq $way ? $reads->($h) : $h->put($file) };
          $fails ? refused(binary_link_failed => $call) : $call->();
        });
        is($left, 0, $what . ($fails ? ' that fails' : ''));
      }
    }
  });
}

add(write => 'a call for a link is filed as what writes the slot, or as what stands for it', [], sub {
  my (undef, $s) = @_;
  my ($ent) = $s->on($s->client);
  my @filed = map {
    my $slot = { write => $_->[0], link => { write => { op => $_->[1], action => 'x' } } };
    ProjectNameBinaryHandle->new($ent, { take => $slot }, 'take')->_linked('write')->{filed}
  } ['patch', 'update'], [undef, 'create'], [undef, 'load'];
  is_deeply(\@filed, [map { +{ op => $_, action => 'take' } } qw(patch create update)], 'the operation');
});

add(write => 'no stage of a call shows the form that its link states', [':form'], sub {
  my (undef, $s) = @_;
  return pass('the record holds the link') unless $s->asks;
  $s->states(sub { +{ fields => { part => $OWN } } });
  my $client = $s->client;
  my $shown = showing($client, $OWN);
  ($s->on($client))[1]->put($FILE);
  is_deeply([$shown, 0 <= index $s->took->[0]{body}, $OWN], [[], 1], 'it goes, and is not shown');
});

add(read => 'a link that states a host is asked under that of its URL', [], sub {
  my (undef, $s) = @_;
  $s->states(sub { +{ headers => { Host => 'other.example.test', 'x-ref' => 'r1' } } });
  my (undef, $h) = $s->on($s->client);
  ok($FILE eq $h->bytes, 'it gives the file');
  my $got = $s->took->[0];
  bare($got, qw(accept-encoding x-ref));
  is("http://$got->{headers}{host}", $s->{far}, 'from where it leads');
});

add(read => 'a refusal of the credential that a link states for itself refreshes no token', [':secrets'], sub {
  my (undef, $s) = @_;
  my $client = $s->client({}, { secrets => { active => $TRUE, exchange => {
    active => $TRUE, url => "$s->{api}/token", statuses => [401] } } }, { refresh => 'cred-w8Vz4Cs6' });
  $s->hands(sub {
    my (undef, $got) = @_;
    return 0 if '/token' ne $got->{path};
    $got->read;
    return $got->say(200, { 'content-type' => 'application/json' },
      $JSON->encode({ access_token => $ProjectNameBinarySupport::SECRETS[2] }));
  });
  # Where the client's own credential goes, a link's may as well, but not in a header that the client signs.
  $client->direct({ path => '/take' });
  my $ours = join '|', map { quotemeta } $ProjectNameBinarySupport::BASIC, @ProjectNameBinarySupport::SECRETS[0, 1];
  my %signed = map { (((ref $_->{hmac} ? $_->{hmac}{header} : undef) // '') => 1) } @{ $CONFIG->{schemes} || [] };
  my $sent = $s->asked->[0]{headers};
  my $headers = { map { ($_ => $sent->{$_} =~ s/$ours/cred-x9Kd2Lm5/gr) }
    grep { !$signed{$_} && $sent->{$_} =~ /$ours/ } keys %$sent };
  return pass('this client sends no credential in a header') unless %$headers;
  $s->states(sub { +{ url => "$s->{api}/files/take?sig=" . signature($_[0]), headers => $headers } });
  $s->holds(sub { $_[1]->say(401) });
  my (undef, $h) = $s->on($client);
  $s->clear;
  refused(binary_link_expired => sub { $h->bytes });
  is(scalar(grep { '/token' eq $_->{path} } @{ $s->asked }), 0, 'no token is asked for');
  my $took = $s->took;
  is(scalar @$took, 1 + $s->asks, 'a link is, where one can be');
  is_deeply([map { of($_->{headers}, sort keys %$headers) } @$took], [map { [map { $headers->{$_} } sort keys %$headers] } @$took],
    'each asked with its own');
});

add(read => "of an operation's endpoints, the one that states the link is asked", [':again'], sub {
  my (undef, $s) = @_;
  my $ref = $s->{ref};
  my $op = $CONFIG->{entity}{ $ref->{entity} }{op}{ $ref->{op} };
  my $points = $op->{points};
  my %other = %{ $ref->{point} };
  delete $other{links};
  $op->{points} = [\%other, $ref->{point}];
  my $got = eval { my (undef, $h) = $s->on($s->client); $h->bytes };
  my $err = $@;
  $op->{points} = $points;
  ok($FILE eq ($got // ''), 'it gives the file') or diag($err);
});

add(read => 'a proxy is sent its own header with a request at a link, and nothing else', [':proxy'], sub {
  my (undef, $s) = @_;
  # The option alone says which hosts a proxy is for.
  local @ENV{qw(no_proxy NO_PROXY)} = ('localhost', 'localhost');
  my (undef, $h) = $s->on($s->client({}, { proxy => { active => $TRUE, url => "http://puser:pw-e2Hc7Dv5\@$s->{hop}" } }));
  ok($FILE eq $h->bytes, 'it passes the file on');
  my $got = $s->took->[0];
  bare($got, qw(accept-encoding proxy-authorization));
  ok(defined $got->{headers}{'proxy-authorization'}, 'the proxy has its header');
});

# Perl makes a hash's member where a list takes its value.
add(read => 'a call adds nothing to what it is given, nor to the record and the config it reads', \@RESUMES, sub {
  my ($dir, $s) = @_;
  $s->holds(sub { 1 == $_[0] && broken($_[1]) });
  my ($ent, $h) = $s->on($s->client({ attempts => 1 }));
  my $fact = $s->{facts}[0];
  my %given = (opts => { keepPartial => 1 }, ctrl => { headers => {}, explain => undef }, match => $ent->match_get,
    fact => $fact, config => $CONFIG, slot => $CONFIG->{entity}{ $s->{ref}{entity} });
  my %was = map { ($_ => $JSON->encode($given{$_})) } keys %given;
  my $token = refused(binary_truncated => sub { $h->save("$dir/own.bin", @given{qw(opts ctrl)}) })->{resume};
  my $opts = $given{opts} = { resume => $token, overwrite => 1 };
  $was{opts} = $JSON->encode($opts);
  $h->save("$dir/own.bin", $opts, $given{ctrl});
  $given{match} = $ent->match_get;
  is($JSON->encode($given{$_}), $was{$_}, "its $_") for sort keys %given;
});

add(read => 'in test mode a cut falls in the file, not in the answer that its link came in, and it goes on', \@RESUMES, sub {
  my ($dir, $s) = @_;
  my @seen;
  my (undef, $h) = $s->on($s->offline({ body => { cut => { after => 1000 } } }));
  $h->save("$dir/own.bin", undef, { progress => sub { push @seen, $_[0]{attempt} } });
  ok($FILE eq slurp("$dir/own.bin"), 'the file is saved');
  is($seen[-1], 2, 'in two attempts');
});

add(read => 'in test mode the slot is read by a link to no real host, signed for it alone', [], sub {
  my (undef, $s) = @_;
  my $client = $s->offline;
  my (undef, $h) = $s->on($client);
  ok($FILE eq $h->bytes, 'it gives the file');
  my $link = $h->link('read');
  like($link->{url}, qr{\.invalid/}, 'its host is none');
  is_deeply([$link->{method}, exists $link->{expires} ? 1 : 0], ['GET', 1], 'it says how and how long');
  ok($FILE eq $client->binary->link($link->{url})->bytes, 'it can be read by');
  for my $pair (['/p1/', '/p2/'], ['expires=', 'expires=9']) {
    my ($was, $now) = @$pair;
    my $other = $client->binary->link($link->{url} =~ s/\Q$was\E/$now/r);
    is(refused(binary_link_expired => sub { $other->bytes })->status, 403, "but not with $now in it");
  }
  is_deeply($s->counts, [0, 0], 'nothing is sent');
});

add(read => 'in test mode a link ends as a real one does, and its end is worded as the model names it', [], sub {
  my (undef, $s) = @_;
  my $client = $s->offline;
  my ($accessor, $op, $point) = @{ $s->{ref} }{qw(accessor op point)};
  my (undef, $data) = ProjectNameBinarySupport::needs($point);
  for my $end (['link.until' => qr/\A\d{4}-\d\d-\d\dT/], ['link.expires_in' => qr/\A\d{1,9}\z/]) {
    my ($path, $form) = @$end;
    $s->{facts}[0]{expires} = $path;
    my $got = $client->$accessor()->$op({ %$data, id => 'p1' });
    my $record = ('ARRAY' eq ref $got ? $got->[0] : $got)->data_get;
    like($record->{link}{ $path =~ s/.*\.//r }, $form, $path);
  }
  $s->{facts}[0]{expires} = 'link.until';
  my (undef, $h) = $s->on($client);
  my $url = $h->link('read')->{url};
  my $clock = \&ProjectNameHelpers::now_ms;
  no warnings 'redefine';
  local *ProjectNameHelpers::now_ms = sub { 86_400_000 + $clock->() };
  is(refused(binary_link_expired => sub { $client->binary->link($url)->bytes })->status, 403, 'a day later it is over');
  return refused(binary_link_expired => sub { $h->bytes }) unless $s->asks;
  ok($FILE eq $h->bytes, 'and the slot is read by another');
});

add(read => 'in test mode a link comes in a header where the model names one', [], sub {
  my (undef, $s) = @_;
  return unless $s->asks;
  $s->{facts}[0]{url} = 'header:X-Take';
  my (undef, $h) = $s->on($s->offline);
  ok($FILE eq $h->bytes, 'it gives the file');
});

add(write => 'each thing that holds a file is sent as it is, with its length', [], sub {
  my ($dir, $s) = @_;
  my $client = $s->client;
  my ($ent, $h) = $s->on($client);
  for my $source (sources($client, $dir)) {
    my ($what, $make, undef, $length) = @$source;
    ok($ent == $h->put($make->()), "$what: it answers its entity");
    my $got = $s->took->[-1];
    is_deeply([$got->{method}, $got->{length}], ['PUT', $length], "$what: how it goes");
    ok($FILE eq $got->{body}, "$what: the file comes");
    bare($got, @SENT);
    is_deeply(of($h->info, qw(size etag status)), [$SIZE, $ETAG, 200], "$what: what the handle holds");
  }
  for my $text ("h\x{20ac}llo", '') {
    $h->put($text);
    utf8::encode(my $bytes = $text);
    my $got = $s->took->[-1];
    is_deeply([$got->{body}, $got->{length}], [$bytes, length $bytes], length($bytes) . ' bytes of text');
  }
});

add(write => 'a file of 64 MB is sent in constant memory', [], sub {
  my ($dir, $s) = @_;
  $s->holds(sub {
    my (undef, $got) = @_;
    my $hash = Digest::SHA->new(256);
    $got->each_piece(sub { $hash->add($_[0]) });
    $s->{state}{sum} = $hash->hexdigest;
    return $got->say;
  });
  my $client = $s->client;
  my (undef, $h) = $s->on($client);
  for my $huge (huge_sources($client, $dir)) {
    my ($what, $make) = @$huge;
    my $source = $make->();
    my $grew = grown(sub { $h->put($source, undef, { progress => $_[0] }) });
    is($s->state->{sum}, huge_sum(), "$what: the file comes");
    cmp_ok($grew, '<', $MOST, "$what: little of it is held");
  }
});

add(write => 'what is no file, or cannot be sent, is refused before a link is asked for', [], sub {
  my (undef, $s) = @_;
  my $client = $s->client;
  my (undef, $h) = $s->on($client);
  refused(binary_source_refused => sub { $h->put($_[0]) }) for undef, {}, [];
  refused(binary_link_refused => sub { $h->put($FILE, { digest => 'sha-256' }) });
  if (has('stream')) {
    my $spent = $client->binary->stream(ProjectNameBinaryFarStream->new($FILE)->handle);
    $spent->open($client->get_root_ctx);
    refused(binary_source_spent => sub { $h->put($spent) });
  }
  is_deeply($s->counts, [0, 0], 'nothing is sent');
});

add(write => 'a link that is refused is asked for again, with what can be sent again', [], sub {
  my ($dir, $s) = @_;
  my $client = $s->client;
  $s->holds(sub { return 0 if 1 != $_[0]; $_[1]->read; $_[1]->say(403) });
  for my $source (sources($client, $dir)) {
    my ($what, $make, $again) = @$source;
    my (undef, $h) = $s->on($client);
    $s->clear;
    my @seen;
    my $put = sub { $h->put($make->(), undef, { progress => sub { push @seen, $_[0] } }) };
    if (!$again || !$s->asks) {
      is(refused(binary_link_expired => $put)->status, 403, "$what: the refusal is final");
      is(scalar @{ $s->took }, 1, "$what: it goes once");
      next;
    }
    $put->();
    is($s->sigs, '1,2', "$what: it goes by another link");
    is(scalar(grep { $FILE ne $_->{body} } @{ $s->took }), 0, "$what: whole each time");
    is_deeply(of($seen[-1], qw(attempt count direction)), [2, $SIZE, 'write'], "$what: what is told of it");
  }
});

add(write => 'a source that fails, or is not as long as it says, ends the call by its own error', ['stream'], sub {
  my (undef, $s) = @_;
  my $client = $s->client;
  my (undef, $h) = $s->on($client);
  my $fails = ProjectNameBinaryFarStream->new(substr($FILE, 0, 9), before => sub { die "the disk is gone\n" if $_[0] });
  for my $case (['failed while it was sent', $fails, {}],
    ['gave 70000 of the 70009', ProjectNameBinaryFarStream->new($FILE), { size => $SIZE + 9 }],
    ['more', ProjectNameBinaryFarStream->new($FILE), { size => $SIZE - 9 }]) {
    my ($says, $from, $opts) = @$case;
    my $put = sub { $h->put($client->binary->stream($from->handle, $opts)) };
    is(refused(binary_source_refused => $put, $says)->status, -1, 'it is no answer of the far end');
    ok($from->ended, "$says: the stream is let go");
  }
  my $took = $s->took;
  is_deeply([scalar @$took, grep { defined $_->{body} } @$took], [3], 'the far end has no request whole');
});

add(write => 'a stream that declares no bytes and gives some is not sent to the link', ['stream'], sub {
  my (undef, $s) = @_;
  my $client = $s->client;
  my $from = ProjectNameBinaryFarStream->new($FILE, size => 9);
  my (undef, $h) = $s->on($client);
  refused(binary_source_refused => sub { $h->put($client->binary->stream($from->handle, { size => 0 })) });
  is_deeply([$from->ended, $s->took], [1, []], 'it is let go, and nothing is sent');
});

add(write => 'a file that holds no bytes is opened again for each leg, and goes only while it holds none',
  ['fs', ':again'], sub {
  my ($dir, $s) = @_;
  my ($client, $path) = ($s->client, "$dir/take.wav");
  spew($path, '');
  $s->holds(sub { return 0 if 1 != $_[0]; $_[1]->read; $_[1]->say(403) });
  ($s->on($client))[1]->put($client->binary->path($path));
  is_deeply([map { [@$_{qw(length body)}] } @{ $s->took }], [(['0', '']) x 2], 'it goes by another link');
  $s->clear;
  $s->holds(sub { $_[1]->read; spew($path, 'a take'); $_[1]->say(403) });
  my (undef, $h) = $s->on($client);
  refused(binary_source_refused => sub { $h->put($client->binary->path($path)) }, 'changed size');
  is(scalar @{ $s->took }, 1, 'one that has grown does not');
});

add(write => 'a source that fails says why, whatever the transport says', ['stream'], sub {
  my (undef, $s) = @_;
  my $client = $s->client({}, {}, { system => { fetch => \&wordless } });
  my $fails = ProjectNameBinaryFarStream->new($FILE, size => 1 << 20,
    before => sub { die "the disk is gone\n" if 200000 < $_[0] });
  my (undef, $h) = $s->on($client);
  refused(binary_source_refused => sub { $h->put($client->binary->stream($fails->handle)) }, 'failed while it was sent');
});

add(write => 'a bare stream that fails, or is given up on, as it is read sends nothing', [], sub {
  my (undef, $s) = @_;
  my (undef, $h) = $s->on($s->client);
  my $fails = ProjectNameBinaryFarStream->new($FILE, before => sub { die "the disk is gone\n" if $_[0] });
  is(error_of(sub { $h->put($fails->handle) }), "the disk is gone\n", 'its own error');
  my $reads = 0;
  my $from = ProjectNameBinaryFarStream->new($FILE, size => 1 << 20, before => sub { $reads++ });
  refused(request_aborted => sub { $h->put($from->handle, undef, { signal => sub { $reads } }) });
  is_deeply([$reads, $from->ended, $s->counts], [1, 1, [0, 0]], 'it is read no further, and let go');
});

add(write => 'the answer to a file is let go, whatever the transport leaves open', [], sub {
  my (undef, $s) = @_;
  my $client = $s->client;
  my $bodies = left($client, $s->{far});
  ($s->on($client))[1]->put($FILE);
  is_deeply([map { $_->ended } @$bodies], [1], 'the one answer is');
});

add(write => "a link at the API is asked for no type, and its own header stands for the client's of that name", [], sub {
  my (undef, $s) = @_;
  $s->{facts}[0]{media} = 'audio/x-take';
  $s->states(sub { +{ url => '/files/take?sig=' . signature($_[0]), headers => { 'x-tag' => 'link' } } });
  my $sent;
  my $fetch = sub {
    my ($url, $def) = @_;
    $sent = $def->{headers} if 0 <= index $url, '/files/';
    return $ProjectNameUtilities::DefaultHttpFetch->($url, $def);
  };
  my $client = $s->client({}, {}, { system => { fetch => $fetch }, headers => { 'X-Tag' => 'client' } });
  ($s->on($client))[1]->put($FILE);
  my $named = sub { my ($name) = @_; return [map { $sent->{$_} } grep { $name eq lc } sort keys %$sent] };
  is_deeply([map { $named->($_) } qw(x-tag content-type)], [['link'], ['audio/x-take']], 'its own headers');
  ok(!grep({ 'audio/x-take' eq $_ } @{ $named->('accept') }), 'and no type of an answer');
});

# Whether the answer of a storage that closes with the file half read arrives in any case:
# elsewhere the reset that follows can take it along (RFC 9112, 9.6).
my $HEARD = 'linux' eq $^O;

add(write => 'a storage that answers before it has the whole file is heard', [], sub {
  my (undef, $s) = @_;
  my $client = $s->client;
  my $put = sub {
    my ($status) = @_;
    my (undef, $h) = $s->on($client);
    $s->clear;
    $s->holds(sub { $_[1]->say($status, { 'content-type' => 'text/plain' }, 'too large') });
    my $out = eval { $h->put($FILE x 200) };
    return ($out, $@);
  };
  my ($out, $err) = $put->(413);
  if ($HEARD || -1 != $err->status) {
    is_deeply([$err->code, $err->status, $s->counts->[1]], ['binary_link_failed', 413, 1], 'the refusal');
    like("$err", qr/too large/, 'in its words');
  }
  ($out, $err) = $put->(200);
  ok($out || !$HEARD && -1 == $err->status, 'the success') or diag("$err");
});

add(write => 'a stream is let go at each end of its call', ['stream'], sub {
  my (undef, $s) = @_;
  my $client = $s->client;
  for my $end (['binary_link_refused', states => sub { +{ method => 'GET' } }],
    [$HEARD ? 'binary_link_failed' : undef, holds => sub { $_[1]->say(500) }],
    ['request_status', hands => sub { $_[1]->say(500) }],
    ['request_aborted', holds => sub { $s->stop; 0 }]) {
    my ($code, $who, $does) = @$end;
    next if 'hands' eq $who && !$s->asks;
    $s->$_(undef) for qw(states hands holds);
    $s->$who($does) if $s->asks || 'states' ne $who;
    my (undef, $h) = $s->on($client);
    $s->$who($does);
    my $signal = $s->signal;
    my $from = ProjectNameBinaryFarStream->new($FILE, size => 1 << 20);
    next if 'states' eq $who && !$s->asks;
    my $put = sub { $h->put($client->binary->stream($from->handle), undef, { signal => $signal }) };
    defined $code ? refused($code => $put) : error_of($put);
    ok($from->ended, "$who: the stream is let go");
  }
});

add(write => 'a far end that does not answer, and an answer that is lost, have no status', [], sub {
  my ($dir, $s) = @_;
  my $client = $s->client({ connect => 200, idle => 200 });
  for my $holds (sub { $_[1]->read; $_[1]->gone; 1 }, sub { $_[1]->read; 1 }) {
    for my $source (sources($client, $dir)) {
      my ($what, $make) = @$source;
      my (undef, $h) = $s->on($client);
      $s->clear;
      $s->holds($holds);
      is(error_of(sub { $h->put($make->()) })->status, -1, "$what: no status");
      is(scalar @{ $s->took }, 1, "$what: it goes once");
    }
  }
});

add(write => 'a call that is told not to throw answers its entity, and explains what ended it', [], sub {
  my (undef, $s) = @_;
  $s->holds(sub { $_[1]->read; $_[1]->say(500) });
  my ($ent, $h) = $s->on($s->client);
  my $explain = {};
  ok($ent == $h->put($FILE, undef, { throw => $FALSE, explain => $explain }), 'its entity');
  is($h->info, undef, 'nothing was sent');
  ok(defined $explain->{err}, 'what ended it is explained');
  is(index($JSON->encode($explain), signature(1)), -1, 'without its link');
});

add(write => 'a supplied fetch is given up on where nothing of its file moves, and only there', ['stream'], sub {
  my (undef, $s) = @_;
  my $takes;
  my $fetch = sub {
    my ($url, $def) = @_;
    return $ProjectNameUtilities::DefaultHttpFetch->($url, $def) if 0 != index $url, $s->{far};
    $takes->($def->{body});
    return ({ status => 200, headers => {}, body => '' }, undef);
  };
  my $put = sub {
    my ($client, $how) = @_;
    $takes = $how;
    my ($left, $piece) = (7, substr $FILE, 0, $SIZE / 7);
    my (undef, $h) = $s->on($client);
    return $h->put($client->binary->stream(sub { 0 <= --$left ? $piece : undef }, { size => $SIZE }));
  };
  my $client = $s->client({ connect => 400, idle => 400 }, {}, { system => { fetch => $fetch } });
  $put->($client, sub { my ($next) = @_; Time::HiRes::sleep(0.1) while defined $next->() });
  for my $end ([connect => sub { sleep 20 }], [idle => sub { $_[0]->(); sleep 20 }]) {
    my ($kind, $how) = @$end;
    is(soon(sub { refused(timeout => sub { $put->($client, $how) }) })->{timeout}{kind}, $kind, "in $kind");
  }
  $client = $s->client({ connect => 0, idle => 400 }, {}, { system => { fetch => $fetch } });
  $put->($client, sub { my ($next) = @_; Time::HiRes::sleep(0.6); while (defined $next->()) { } });
});

add(write => 'a file that the far end has took is there, whatever follows in its answer', [], sub {
  my (undef, $s) = @_;
  my (undef, $h) = $s->on($s->client({ idle => 5000 }));
  for my $follows (sub { $_[0]->write('x'); $_[0]->gone }, sub { $_[0]->write('x') }) {
    $s->holds(sub {
      my (undef, $got) = @_;
      $got->read;
      $got->head(200, { 'content-length' => 9, etag => $ETAG });
      $follows->($got);
      return 1;
    });
    soon(sub { $h->put($FILE) });
    is($h->info->{etag}, $ETAG, 'its tag is known');
  }
});

add(write => "a file's request is tried again only where that stores it once", [':retry'], sub {
  my ($dir, $s) = @_;
  $s->holds(sub { return 0 if 1 != $_[0]; $_[1]->read; $_[1]->say(503) });
  my $client = $s->client({}, { retry => { active => $TRUE, delay => { min => 1, max => 2 } } });
  for my $method (qw(PUT POST PATCH)) {
    $s->states(sub { +{ method => $method } });
    for my $source (sources($client, $dir)) {
      my ($what, $make, $again) = @$source;
      my (undef, $h) = $s->on($client);
      $s->clear;
      my $put = sub { $h->put($make->()) };
      my $twice = $again && 'PUT' eq $method;
      if ($twice) { $put->() }
      else { error_of($put) }
      my $took = $s->took;
      is(scalar @$took, $twice ? 2 : 1, "$method of $what: how often it goes");
      ok($FILE eq $took->[-1]{body}, "$method of $what: whole");
    }
  }
});

add(write => 'a stream that cannot go again is told of with what its request failed of', [qw(:retry stream)], sub {
  my (undef, $s) = @_;
  my $client = $s->client({}, { retry => { active => $TRUE, delay => { min => 1, max => 2 } } });
  $s->states(sub { +{ method => 'PUT' } });
  for my $why ('failed (status 503)', 'failed (Unexpected end') {
    $s->holds(sub { $_[1]->read; $_[1]->lose('answer') unless $why =~ /status/; $_[1]->say(503) });
    my (undef, $h) = $s->on($client);
    my $from = ProjectNameBinaryFarStream->new($FILE);
    my $cause = refused(binary_source_spent => sub { $h->put($client->binary->stream($from->handle)) }, $why)->cause;
    my $told = 'HASH' eq ref $cause ? "status $cause->{status})" : ref $cause ? $cause->msg : $cause;
    like("failed ($told", qr/\Q$why\E/, 'by its cause');
  }
});

add(write => "a redirect is followed with the file at the link's own origin, and no other way", [], sub {
  my (undef, $s) = @_;
  my $client = $s->client;
  for my $case ([307, '/files/next', 'PUT', 1], [308, '/files/next', 'POST', 1], [302, '/files/next', 'POST', 0],
    [301, '/files/next', 'POST', 0], [307, "$s->{api}/files/back", 'PUT', 0]) {
    my ($status, $to, $method, $followed) = @$case;
    $s->clear;
    $s->states(sub { +{ method => $method } });
    $s->holds(sub { return 0 if 1 != $_[0]; $_[1]->read; $_[1]->say($status, { location => $to }) });
    my (undef, $h) = $s->on($client);
    if ($followed) { $h->put($FILE) }
    else { refused(binary_redirect_refused => sub { $h->put($FILE) }) }
    my $took = $s->took;
    is(scalar @$took, $followed ? 2 : 1, "$status to $to");
    next unless $followed;
    is($took->[1]{method}, $method, 'as it was');
    ok($FILE eq $took->[1]{body}, 'with the file');
    bare($took->[1], @SENT);
  }
});

add(write => 'a link that states form fields takes the file after them, in a form, in their order', [':form'], sub {
  my ($dir, $s) = @_;
  $s->states(sub { +{ fields => Voxgig::Struct::jm(policy => 'cG9saWN5', key => 'take/1', acl => 7) } });
  my $client = $s->client;
  for my $source (sources($client, $dir)) {
    my ($what, $make, undef, $length) = @$source;
    my (undef, $h) = $s->on($client);
    my @seen;
    $h->put($make->(), undef, { progress => sub { push @seen, $_[0] } });
    my $got = $s->took->[-1];
    bare($got, @SENT);
    is_deeply([$got->{method}, $got->{length}], ['POST', defined $length ? length $got->{body} : undef], "$what: how it goes");
    my ($edge) = $got->{headers}{'content-type'} =~ /boundary="?([^"]+)/;
    my (undef, @parts) = split /--\Q$edge\E/, $got->{body}, -1;
    pop @parts;
    is_deeply([map {
      my ($head, $body) = split /\r\n\r\n/, $_, 2;
      $body =~ s/\r\n\z//;
      ($head =~ /name="([^"]*)"/)[0] . '=' . ($FILE eq $body ? 'the file' : $body);
    } @parts], ['policy=cG9saWN5', 'key=take/1', 'acl=7', 'file=the file'], "$what: what the form holds");
    is_deeply([$seen[-1]{count}, $h->info->{size}], [$SIZE, $SIZE], "$what: the file's own size");
  }
});

# A request whose file is on its way runs to its end, and the call goes no further.
add(write => 'a call given up on lets its source go, and ends nothing', [], sub {
  my ($dir, $s) = @_;
  my $client = $s->client;
  for my $source (sources($client, $dir)) {
    my ($what, $make) = @$source;
    $s->holds(sub { $_[1]->read; $s->stop; 0 });
    my (undef, $h) = $s->on($client);
    $s->clear;
    my $signal = $s->signal;
    soon(sub { refused(request_aborted => sub { $h->put($make->(), undef, { signal => $signal }) }) });
    is_deeply($s->counts, [$s->asks, 1], "$what: nothing follows");
  }
  return unless has('stream');
  $s->holds(undef);
  my (undef, $h) = $s->on($client);
  my $signal = $s->signal;
  my $pieces = 0;
  my $from = ProjectNameBinaryFarStream->new($FILE, size => 1 << 26, before => sub { $s->stop if 2 < ++$pieces });
  soon(sub { refused(request_aborted => sub { $h->put($client->binary->stream($from->handle), undef, { signal => $signal }) }) });
  ok($from->{closed}, 'a stream is let go');
  ok($pieces < 6, 'and read no further');
});

add(write => 'the operation that ends a write is a call of its own, once the file is there', [':end'], sub {
  my (undef, $s) = @_;
  my @steps;
  my $client = hooked($s->client, sub { push @steps, "$_[0]:" . @{ $s->took } if $_[0] =~ /\APre(?:Point|Done)\z/ });
  my ($ent, $h) = $s->on($client);
  @steps = ();
  ok($ent == $h->put($FILE, undef, { headers => { 'x-call' => 'c1' } }), 'it answers its entity');
  is_deeply(\@steps, [qw(PrePoint:0 PreDone:1 PrePoint:1 PreDone:1)], 'two calls');
  is($s->asked->[-1]{headers}{'x-call'}, 'c1', 'the headers of the call go with it');
  # Given up on as it is asked for, the file is there and the call is not done.
  (undef, $h) = $s->on($client);
  $s->clear;
  my $asks = $s->asks;
  $s->hands(sub { return 0 if $asks >= $_[0]; $_[1]->read; $s->stop; $_[1]->say });
  my $signal = $s->signal;
  refused(request_aborted => sub { $h->put($FILE, undef, { signal => $signal }) });
  is(scalar @{ $s->took }, 1, 'the file goes once');
});

add(write => 'in test mode what is put at a link is kept, and is none to read by', [], sub {
  my (undef, $s) = @_;
  my $client = $s->offline;
  my (undef, $h) = $s->on($client);
  $h->put(has('stream') ? ProjectNameBinaryFarStream->new('another take')->handle : 'another take');
  is($s->stored($client)->{size}, 12, 'the slot holds it');
  my $by = $client->binary->link($h->link('write')->{url});
  ok($by == $by->put('one more'), 'a link by itself takes another');
  is($s->stored($client)->{size}, 8, 'which the slot holds');
  refused(binary_link_expired => sub { $by->bytes });
});

add(write => 'in test mode a file in a form is kept without the form', [':form'], sub {
  my (undef, $s) = @_;
  my $client = $s->offline;
  my (undef, $h) = $s->on($client);
  my $link = $h->link('write');
  is_deeply([$link->{method}, exists $link->{fields}{key} ? 1 : 0], ['POST', 1], 'the link asks for a form');
  $h->put($client->binary->bytes('another take', { type => 'audio/x-take' }));
  is_deeply(of($s->stored($client), qw(size type)), [12, 'audio/x-take'], 'the slot holds the file');
  my $by = $client->binary->link($link->{url}, { method => 'POST',
    headers => { 'content-type' => 'multipart/form-data; boundary=x' } });
  is(error_of(sub { $by->put('--x--') })->status, 400, 'a form without a file is refused');
});

# What a link that does not fit the call, or one that is not there, is told of with.
for my $words ([read => 'read with GET', 'PUT', sub { $_[0]->bytes }],
  [write => 'written with PUT or POST or PATCH', 'GET', sub { $_[0]->put($FILE) }]) {
  my ($way, $moves, $method, $does) = @$words;
  add($way => 'a link for another method, and a call without one, are told of in words', [], sub {
    my (undef, $s) = @_;
    my $move = sub { $does->(($s->on($s->client))[1]) };
    $s->states(sub { +{ method => $method } });
    refused(binary_link_refused => $move, "it is for a $method, and a file is $moves.");
    $s->states(sub { +{ url => undef } });
    my ($verb) = split / /, $moves;
    my ($op, $action) = @{ $s->{ref} }{qw(op action)};
    refused(binary_link_missing => $move, "$verb by a link, and "
      . ($s->asks ? 'the answer to ' : 'the record that the entity has from ') . $op
      . (defined $action ? " ($action)" : '') . ' holds none at link.href.');
  });
}

# Every slot goes by the links that the model itself states.
sub modelled {
  my (undef, $s) = @_;
  my ($fact, $ref) = ($s->{facts}[0], $s->{ref});
  my (undef, $h) = $s->on($s->client);
  if ('read' eq $ref->{way}) { ok($FILE eq $h->bytes, 'it gives the file') }
  else { $h->put($FILE) }
  my $got = $s->took->[0];
  ok(0 <= index($got->{body}, $FILE), 'the file comes') if 'write' eq $ref->{way};
  is_deeply($s->counts, [$s->asks + ('write' eq $ref->{way} && $ref->{complete} ? 1 : 0), 1], 'by one link');
  bare($got, @SENT, map { lc } map { Voxgig::Struct::ismap($_) ? keys %$_ : () } $fact->{headers}, ($fact->{send} || {})->{headers});
  return;
}

# A file without a type has the one that the slot's own operation declares, by the link too.
sub typed {
  my (undef, $s) = @_;
  my $ref = $s->{ref};
  my ($way) = ProjectNameBinarySupport::direct_ways(@$ref{qw(entity slot)}, 'write');
  my $link = { op => $ref->{op}, action => $ref->{action} // '' };
  my (undef, $h) = $s->on($s->client, { action => $ref->{slot}, link => { write => $link }, write => $way->{op}, max => 1 });
  $h->put($FILE);
  my $media = $way->{media} // '';
  is($s->took->[0]{headers}{'content-type'}, '' eq $media || $media =~ /\*/ ? 'audio/other' : $media, 'its type');
  return;
}

add(own => 'each way of reading gives the file, and a printed link shows nothing', [], sub {
  my ($dir, $s, $url) = @_;
  my $by = $s->client->binary->link($url, { headers => { 'X-Ref' => 'r1' } });
  is_deeply([scalar $by->info, scalar $by->token], [undef, undef], 'it holds nothing yet');
  my $ways = readings($by, $dir);
  my $stem = signature('');
  unlike($_, qr/localhost|\Q$stem\E/, 'as it is printed') for "$by", $JSON->encode($by), $JSON->encode([$by]);
  is_deeply(of($by->info, qw(size name)), [$SIZE, 'take.bin'], 'it holds what the answer said');
  is_deeply($s->counts, [0, $ways], 'by a request for each');
  bare($_, qw(accept-encoding x-ref)) for @{ $s->took };
});

add(own => 'each thing that holds a file is sent as the link says, and it answers the link', [], sub {
  my ($dir, $s, $url) = @_;
  my $client = $s->client;
  for my $source (sources($client, $dir)) {
    my ($what, $make, undef, $length) = @$source;
    my $by = $client->binary->link($url, { method => 'post', type => 'audio/wav' });
    ok($by == $by->put($make->()), "$what: it answers the link");
    my $got = $s->took->[-1];
    my $type = 'typed bytes' eq $what ? 'audio/x-take' : 'audio/wav';
    is_deeply([$got->{method}, $got->{headers}{'content-type'}, $got->{length}], ['POST', $type, $length], "$what: how it goes");
    ok($FILE eq $got->{body}, "$what: the file comes");
    bare($got, @SENT);
    is_deeply(of($by->info, qw(size etag)), [$SIZE, $ETAG], "$what: what the link holds");
  }
});

add(own => 'a type, a method or an end that is empty is none', [], sub {
  my (undef, $s, $url) = @_;
  my $by = $s->client->binary->link($url, { type => '', method => '', expires => '' });
  ok($FILE eq $by->bytes, 'it gives the file');
  $by->put($FILE);
  is_deeply([map { [$_->{method}, $_->{headers}{'content-type'}] } @{ $s->took }],
    [['GET', undef], ['PUT', 'application/octet-stream']], 'and takes one');
});

add(own => "a file's request is tried again only where that stores it once", [':retry'], sub {
  my (undef, $s, $url) = @_;
  my $client = $s->client({}, { retry => { active => $TRUE, delay => { min => 1, max => 2 } } });
  for my $case ([PUT => 2], [POST => 1], [PATCH => 1]) {
    my ($method, $times) = @$case;
    $s->clear;
    $s->holds(sub { return 0 if 1 != $_[0]; $_[1]->read; $_[1]->say(503) });
    my $put = sub { $client->binary->link($url, { method => $method })->put($FILE) };
    if (2 == $times) { $put->() }
    else { error_of($put) }
    is(scalar @{ $s->took }, $times, "$method: how often it goes");
  }
});

add(own => 'a link leads to plain http only where that is this machine, from it, or is named', [], sub {
  my (undef, $s) = @_;
  my $refusal = sub {
    my ($from, $to, $opts) = @_;
    return ProjectNameUtilities::link_refusal($s->client({ hosts => [], %{ $opts || {} } })->get_root_ctx, $from, $to);
  };
  my ($api, $here) = qw(http://api.example.com/v1 http://localhost:1/v1);
  my $over = 'another origin is reached only over https';
  for my $case ([$over, $api, $here], [$over, $here, $api], [undef, $here, 'http://127.0.0.1:2/f'],
    [undef, $api, 'http://api.example.com/f']) {
    my ($why, $from, $to) = @$case;
    is($refusal->($from, $to), $why, "from $from to $to");
  }
  my $named = { hosts => ['files.example.com'] };
  is($refusal->($api, "http://$_.example.com/f", $named), undef, "$_ can be reached") for qw(files api);
  like($refusal->($api, 'https://other.example.com/f', $named), qr/hosts option/, 'another cannot');
  is($refusal->('https://api.example.com/v1', 'http://files.example.com/f', $named), 'it leaves https for http',
    'nor one without TLS from one with it');
});

add(own => 'an end is a time, in seconds, milliseconds or words, or a number of seconds from now', [], sub {
  my $of = \&ProjectNameBinaryLinkRequest::end_of;
  my $at = 1767263400000;
  is_deeply($of->($_), { at => $at, lasting => 0 }, $_)
    for $at, "$at", $at / 1000, '1767263400', '2026-01-01T10:30', '2026-01-01 10:30:00.000Z',
      '2026-01-01T12:30:00+02:00', '2026-01-01T12:30+0200', 'Thu, 01 Jan 2026 10:30:00 GMT';
  is($of->('2026-01-01')->{at}, 1767225600000, 'a day begins at its first hour');
  for my $lasts (60, '60', '0.5') {
    my $got = $of->($lasts);
    is($got->{lasting}, 1, "$lasts is a time to last");
    cmp_ok(abs($got->{at} - ProjectNameHelpers::now_ms() - 1000 * $lasts), '<', 500, 'from now');
  }
  is($of->($_), undef, 'none: ' . substr($_ // 'undef', 0, 20))
    for undef, '', 'soon', '10:30', '2026-13-01', '2026-W01', '9000000000000001', '9' x 5000, 0 + '9' x 5000;
});

add(own => 'what is no URL of a file, or is over, is refused before a request there', [], sub {
  my (undef, $s, $url) = @_;
  my $client = $s->client;
  for my $bad (['http://localhost:70000/files/take', 'not a URL'], ['file:///files/take', 'http'],
    ['http://localhost:' . '9' x 5000 . '/files/take', 'not a URL'],
    [$url =~ s{//}{//:pw\@}r, 'a user name or a password'], [$url =~ s{//}{//me\@}r, 'a user name']) {
    my ($to, $why) = @$bad;
    refused(binary_link_refused => sub { $client->binary->link($to)->bytes }, $why);
  }
  for my $over ('2020-01-01', '2020-01-01T10:30') {
    refused(binary_link_expired => sub { $client->binary->link($url, { expires => $over })->bytes });
  }
  is_deeply($s->counts, [0, 0], 'nothing is sent');
});

add(own => 'an end is read in each form that a far end writes a time in', [], sub {
  for my $case (['2026-08-31T10:00:00Z', '2026-08-31T10:00:00.000Z'],
    ['2026-08-31T10:00:00.25-05:30', '2026-08-31T15:30:00.250Z'],
    ['2026-12-31T23:59:59+02:00', '2026-12-31T21:59:59.000Z'], ['2000-02-29', '2000-02-29T00:00:00.000Z'],
    ['2100-03-01T00:00', '2100-03-01T00:00:00.000Z'], ['2026-08-31T24:00:00Z', '2026-09-01T00:00:00.000Z'],
    ['Mon, 31 Aug 2026 10:00:00 GMT', '2026-08-31T10:00:00.000Z'],
    ['Mon Aug 31 10:00:00 2026', '2026-08-31T10:00:00.000Z'], ['2026-13-01'], ['2026-00-10'], ['2026-08-00'],
    ['2026-08-31T25:00:00Z'], ['2026-08-31T10:60:00Z'], ['2026-08-31T10:00:61Z'], ['2026-08-31T24:00:01Z'],
    ['Mon, 31 Foo 2026 10:00:00 GMT'], ['soon']) {
    my ($text, $want) = @$case;
    my $ends = ProjectNameBinaryLinkRequest::end_of($text);
    is(scalar($ends && ProjectNameBinaryLinkRequest::iso_time($ends->{at})), $want, $text);
  }
});

add(own => 'what a supplied fetch gives that is no answer ends the call, and its refusal is told of in text alone', [], sub {
  my (undef, $s, $url) = @_;
  my @said;
  my $by = $s->client({}, {}, { system => { fetch => sub { @said } } })->binary->link($url);
  @said = (undef, undef);
  refused(request_no_response => sub { $by->bytes });
  @said = ('no answer', undef);
  refused(request_invalid_response => sub { $by->bytes });
  @said = (undef, 'the cable is out');
  like(error_of(sub { $by->bytes }), qr/the cable is out/, 'its own error is told of');
  for my $case (['image/png', 0], ['text/plain', 1]) {
    my ($type, $quoted) = @$case;
    my $let = 0;
    @said = ({ status => 500, headers => { 'content-type' => $type }, body => 'what it says', unreadable => 1,
      cancel => sub { $let = 1 } }, undef);
    my $err = refused(binary_link_failed => sub { $by->bytes });
    is_deeply([0 <= index("$err", 'what it says') ? 1 : 0, $let], [$quoted, 1], "a body of $type, let go");
  }
});

add(own => 'its URL is the one that a browser reads in the same text', [], sub {
  my (undef, $s) = @_;
  my $by = $s->offline->binary;
  $by->link("HTTPS://Files.example.test:443/a b/\N{U+E9}\\take?sig='\"\N{U+E9}")->put('a take');
  is($by->link('https://files.example.test/a%20b/%C3%A9/take?sig=%27%22%C3%A9')->bytes, 'a take', 'one text');
  $by->link('https://files.example.test?sig=1')->put('one');
  is($by->link('https://files.example.test/?sig=1')->bytes, 'one', 'one without a path');
  is(error_of(sub { $by->link('https://files.example.test:80/?sig=1')->bytes })->status, 404, 'another port');
});

add(own => 'what the client allows holds it as it holds direct()', [], sub {
  my (undef, $s, $url) = @_;
  for my $allow ({ op => ['load'] }, { method => ['PUT'] }) {
    my $client = $s->client({}, {}, { allow => $allow });
    my $raw = $client->direct({ path => '/thing' })->{err};
    my $err = error_of(sub { $client->binary->link($url)->bytes });
    # The refusal of an operation is words alone there.
    is($err->code, ref $raw ? $raw->code : 'direct_allow', join ' ', 'by', keys %$allow);
    ok("$err" =~ /\Q$raw\E\z/, 'in the words of the other') or diag("$err, $raw");
  }
  is_deeply($s->counts, [0, 0], 'nothing is sent');
});

add(own => 'at the API it carries what direct() sends, the credential of a provider too', [':secrets'], sub {
  my (undef, $s) = @_;
  my $schemes = $CONFIG->{schemes} || [];
  return pass('this SDK declares no credential') unless @$schemes;
  my $found = { lookup => sub { $ProjectNameBinarySupport::SECRETS[0] }, describe => sub { 'the case' } };
  my $client = $s->client({}, { secrets => { active => $TRUE, providers => [$found] } },
    { auth => { active => $TRUE } });
  $client->direct({ path => '/files/take' });
  ok($FILE eq $client->binary->link("$s->{api}/files/take")->bytes, 'it gives the file');
  # A signature is of its one request, and the two accept each its own answer.
  my $signer = lc((ref $schemes->[0]{hmac} ? $schemes->[0]{hmac}{header} : undef) // '');
  my ($raw, $own) = map {
    my %sent = %{ $_->{headers} };
    my $signed = exists $sent{$signer} ? 1 : 0;
    delete @sent{ $signer, qw(accept accept-encoding connection) };
    [$_->{path}, $signed, \%sent];
  } @{ $s->took };
  is_deeply($own, $raw, 'with the headers of the other');
});

add(own => 'one that is about to end is used to its end', \@RESUMES, sub {
  my ($dir, $s, $url) = @_;
  $s->holds(sub { 1 == $_[0] && broken($_[1]) });
  $s->client->binary->link($url, { expires => 1 })->save("$dir/own.bin");
  ok($FILE eq slurp("$dir/own.bin"), 'the file is saved');
  is($s->sigs, '1,1', 'by the one link');
});

add(own => 'its first refusal is final, and its error shows none of it', [], sub {
  my (undef, $s, $url) = @_;
  $s->holds(sub { $_[1]->say(403, { 'content-type' => 'text/plain' }, "gone: $_[1]{path}") });
  my $err = refused(binary_link_expired => sub { $s->client->binary->link($url)->bytes }, 'gone: ');
  is(scalar @{ $s->took }, 1, 'it is asked once');
  is(index(ProjectNameBinarySupport::quoted($err), signature(1)), -1, 'its signature is masked');
});

add(own => 'in test mode what is put at a URL is read there, and is in no slot', [], sub {
  my $client = ProjectNameSDK->test({}, ProjectNameTestRunner::at_path({ feature => { binary => { active => $TRUE } } }));
  my $by = sub { $client->binary->link('https://files.example.test/take?sig=' . signature(1)) };
  is(error_of(sub { $by->()->bytes })->status, 404, 'nothing is there');
  $by->()->put(substr $FILE, 0, 1000);
  ok(substr($FILE, 0, 1000) eq $by->()->bytes, 'what was put is');
  my ($mock) = grep { 'test' eq $_->{name} } @{ $client->{features} };
  is_deeply($mock->slots, {}, 'and no slot is there');
});

add(own => "a kept part's token names the link, and goes on by one signed anew", \@RESUMES, sub {
  my ($dir, $s, $url) = @_;
  $s->holds(sub { broken($_[1]) });
  my $client = $s->client({ attempts => 1 });
  my $by = $client->binary->link($url);
  my $err = refused(binary_truncated => sub { $by->save("$dir/own.bin", { keepPartial => 1 }) });
  my $token = $JSON->decode($JSON->encode($by->token));
  is($token->{url}, $url, 'it holds the link');
  is(index(ProjectNameBinarySupport::quoted($err), signature(1)), -1, 'which its error masks');
  # A token is kept for later, so its URL is a secret from then on.
  is(index($client->get_utility->{clean}->($client->get_root_ctx, $url), signature(1)), -1, 'as all does from then on');
  $s->holds(undef);
  $s->clear;
  my $save = sub { my ($at) = @_; $s->client->binary->link($at)->save("$dir/own.bin", { resume => $token }) };
  refused(binary_resume_invalid => sub { $save->($url =~ s/take/other/r) });
  my ($one, $two) = map { signature($_) } 1, 2;
  $save->($url =~ s/\Q$one\E/$two/r);
  ok($FILE eq slurp("$dir/own.bin"), 'the file is saved');
  is_deeply([map { $_->{headers}{range} } @{ $s->took }], ['bytes=1000-69999'], 'by a request for the rest');
});

add(own => 'the token that an error carries shows no link, and goes on by the same one', \@RESUMES, sub {
  my ($dir, $s, $url) = @_;
  $s->holds(sub { 1 == $_[0] && broken($_[1]) });
  my $by = $s->client({ attempts => 1 })->binary->link($url);
  my $err = refused(binary_truncated => sub { $by->save("$dir/own.bin", { keepPartial => 1 }) });
  my $text = $JSON->encode($err->{resume});
  is(index($text, signature(1)), -1, 'its link is masked');
  $s->client->binary->link($url)->save("$dir/own.bin", { resume => $JSON->decode($text) });
  ok($FILE eq slurp("$dir/own.bin"), 'another client goes on by it');
  is($s->sigs, '1,1', 'at the same link');
});

# The cases that this SDK can run, each with a link of its slot as the case states it.
sub cases_of {
  my ($way, $ref) = @_;
  my $forms = ($ProjectNameBinarySupport::PROBE->get_utility->{codec} || {})->{multipart};
  my %can = (form => ref $forms eq 'CODE', end => $ref->{complete}, again => 'record' ne $ref->{kind});
  my $has = sub {
    my ($one) = @_;
    return has($one) if $one !~ s/\A://;
    return exists $can{$one} ? $can{$one} : featured($one);
  };
  return map {
    my $case = $_;
    my %needs = map { ($_ => 1) } @{ $case->{needs} };
    my $more = { ($needs{':form'} ? (fields => 'link.fields') : ()), ($needs{':end'} ? (complete => $ref->{complete}) : ()) };
    [$case->{name}, $ref, $more, $case->{run}];
  } grep { !grep { !$has->($_) } @{ $_->{needs} } } @{ $ALL{$way} };
}

my @SLOTS = ProjectNameBinarySupport::link_slots();

# Every slot by what the model states, and the other cases on one slot of each kind.
sub slot_cases {
  my %ran;
  return map {
    my $ref = $_;
    my $label = "$ref->{entity}.$ref->{op}:$ref->{slot} $ref->{way}";
    my $direct = ProjectNameBinarySupport::direct_ops(@$ref{qw(entity slot way)});
    $direct ? ('read' eq $ref->{way} ? () : ["$label: a file without a type", $ref, { media => 'audio/other' }, \&typed])
      : (["$label: its file goes by the link that the model states", $ref, undef, \&modelled],
        $ran{"$ref->{way} $ref->{kind}"}++ ? () : map { ["$label: $_->[0]", @$_[1 .. 3]] } cases_of($ref->{way}, $ref));
  } @SLOTS;
}

sub run_on {
  my ($ref, $more, $run, $at) = @_;
  return sub {
    my ($dir) = @_;
    return ProjectNameBinaryFarWorld->with($ref, $more, sub { $run->($dir, $_[0], $at ? $at->($_[0]) : ()) });
  };
}

my $OFF = has('indirect') ? undef : 'this SDK does not have the indirect plugin active';
my $FORKS = 'MSWin32' eq $^O ? 'this perl forks threads (Windows)' : undef;

counted('indirect', $FORKS // $OFF // (@SLOTS ? undef : 'this SDK declares no slot that a link moves'),
  map { [$_->[0], run_on(@$_[1 .. 3])] } slot_cases());

# A link of the caller's own: no operation is behind it.
counted('link', $FORKS // $OFF,
  map { [$_->[0], run_on($_->[1], {}, $_->[3], sub { "$_[0]{far}/files/take?sig=" . signature(1) })] }
    cases_of(own => $SLOTS[0] || $ProjectNameBinaryFarWorld::NONE));

# The methods of a slot that a link moves, where this SDK cannot use one.
counted('indirect off', $FORKS, map {
  my $ref = $_;
  ["$ref->{entity}.$ref->{op}:$ref->{slot} $ref->{way} names the plugin", run_on($ref, undef, sub {
    my (undef, $s) = @_;
    for my $state ({ active => $FALSE }, $OFF ? {} : ()) {
      $s->clear;
      my $client = $s->client($state);
      my ($accessor, $op) = @$ref{qw(accessor op)};
      my $ent = $client->$accessor();
      $ent->data_set(ProjectNameBinarySupport::held($ref));
      $ent->match_set(ProjectNameBinarySupport::held($ref));
      my $h = ProjectNameBinarySupport::bound($ent, $ref);
      my %moves = (link => [$ref->{way}]);
      %moves = (%moves, 'write' eq $ref->{way} ? (put => [$FILE])
        : (bytes => [], stream => [], open => [], pipe => [sub { }], save => ['x'], saveInto => ['x']))
        unless ProjectNameBinarySupport::direct_ops(@$ref{qw(entity slot way)});
      my $told = 'is ' . ('read' eq $ref->{way} ? 'read' : 'written')
        . q( by a link: that needs the binary feature's indirect plugin);
      for my $name (sort keys %moves) {
        refused(binary_feature_inactive => sub { $h->$name(@{ $moves{$name} }) }, 'link' eq $name ? 'indirect plugin' : $told);
      }
      refused(binary_feature_inactive => sub { $client->binary->link('http://localhost:1/x') }, 'indirect plugin');
      is_deeply($s->counts, [0, 0], 'nothing is sent');
      my (undef, $data) = ProjectNameBinarySupport::needs($ref->{point});
      my $got = $client->$accessor()->$op($data);
      ok(defined('ARRAY' eq ref $got ? $got->[0] : $got), 'the operation itself is there');
    }
  })];
} @SLOTS);

done_testing();
