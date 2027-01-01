#!perl
# ProjectName SDK binary feature: a file that an entity sends in numbered parts
#
# What the shared cases cannot say: streams, files on a disk, sockets, a call given up on,
# a call inside another, memory, and test mode by hand. Every upload of this SDK goes to a
# server that is the API, and to one that is the storage its links lead to.

use strict;
use warnings;
use Test::More;
use FindBin;
use Cwd ();
use Digest::MD5 ();
use Digest::SHA ();
use List::Util ();
use MIME::Base64 ();
use Scalar::Util ();

BEGIN { require(Cwd::abs_path("$FindBin::Bin/$_")) for qw(link_support.pm parts_uploads.pm) }


# One upload of the SDK, as the model states it, and the servers that take it.
package ProjectNameBinaryFarUploads;

our @ISA = ('ProjectNameBinaryFarEnds');

BEGIN {
  no strict 'refs';
  *$_ = \&{"ProjectNameBinaryUploads::$_"} for qw(key_of points_of texts_of value_of);
}

my ($TRUE, $FALSE, $JSON) = ($ProjectNameBinarySupport::TRUE, $ProjectNameBinarySupport::FALSE,
  $ProjectNameBinarySupport::JSON);

my ($SIZE, $PART) = (2600, 1000);
# No run of these bytes comes twice, so a part says itself where it stands.
my $FILE = substr join('', map { Digest::SHA::sha256("block $_") } 0 .. 89), 0, $SIZE;
my $BLOCKS = $ProjectNameBinaryFar::BLOCK x 2;
my %SUMS = (md5 => sub { Digest::MD5->new },
  map { my $bits = $_; ("sha$bits" => sub { Digest::SHA->new($bits) }) } 1, 256, 512);
my $TYPE = { 'content-type' => 'application/json' };

# What a case can set are the `size` of the file, what each part's record has beside its
# own (`more`), what an upload's has in the answer to a kind of request (`tells`), and
# what answers the nth request of a kind in the usual answer's place (`says`), where
# "part" is the kind that holds a part's bytes.
sub new {
  my ($class, $entity, $kase) = @_;
  return $class->begin({ entity => $entity, kase => $kase, part => ProjectNameBinaryUploads::part_size($kase),
      size => $kase->{file}{size}, opening => ProjectNameBinaryUploads::opening_of($entity, $kase),
      more => {}, tells => {}, state => { names => [], uploads => [], places => {}, count => 0 } },
    [\&answer_api, \&answer_far], sub {
      my ($self, $api, $far) = @_;
      @$self{qw(api far)} = ("http://127.0.0.1:$api", "http://localhost:$far");
    });
}

sub set {
  my ($self, %is) = @_;
  $self->_change(sub { @$self{ keys %is } = values %is });
  return;
}

sub says { return $_[0]->set(says => $_[1]) }

sub clear {
  my ($self) = @_;
  $self->_change(sub { delete $self->{says}; @{ $self->{state} }{qw(asked took names)} = ([], [], []) });
  return;
}

sub facts { return ProjectNameBinaryUploads::facts_of($_[0]->{entity}) }
sub kind { return ProjectNameBinaryUploads::kind_of($_[0]->{entity}) }

# The client's credential, but where a signer would refuse the parts.
sub client {
  my ($self, $binary, $features, $opts) = @_;
  $opts ||= {};
  my $unsigned = $ProjectNameBinaryUploads::HASHES && ('form' eq $self->kind->{bytes} || exists $opts->{limit});
  return ProjectNameBinaryFar::client($self->{api}, $binary, $features,
    $unsigned ? { auth => { active => $FALSE }, %$opts } : ProjectNameBinarySupport::credentialed($opts));
}

# The entities beside its own that an upload's file goes to, or is completed into.
sub beside {
  my ($self) = @_;
  my @to = @{ $self->facts }{qw(complete slot)};
  return grep { defined } map { ($_ || {})->{entity} } @to;
}

# What names the record of each that an upload is for.
sub naming {
  my ($self, $id) = @_;
  return { map { ("${_}_id" => $id) } $self->beside };
}

# A client in test mode, with records for a file to go to.
sub offline {
  my ($self, $ids, $binary) = @_;
  my %held = map { my $name = $_; ($name => { map { ($_ => {}) } @{ $ids || ['p1'] } }) } $self->beside;
  return ProjectNameSDK->test({ entity => \%held }, ProjectNameTestRunner::at_path(
    { feature => { binary => { active => $TRUE, %{ $binary || {} } } } }));
}

sub fresh { return ProjectNameBinaryUploads::entity_of($_[1], $_[0]->{entity}) }

# An entity whose upload is open, with the requests before it forgotten.
sub opened {
  my ($self, $client, $more) = @_;
  my $ent = $self->fresh($client);
  $ent->create({ %{ $self->{opening} }, %{ $more || {} } });
  $self->clear;
  return $ent;
}

# Another entity that loads the last upload, by what the endpoint takes.
sub loaded {
  my ($self, $client) = @_;
  my ($ent, $opening) = ($self->fresh($client), $self->{opening});
  my %match = map { ($_ => $opening->{$_}) } grep { defined $opening->{$_} }
    ProjectNameBinaryUploads::arguments_for($self->{entity}, 'load');
  $ent->load({ %match, key_of($self->{entity})->{name} => $self->upload->{id} });
  $self->clear;
  return $ent;
}

sub upload { return $_[0]->state->{uploads}[-1] }

# The requests so far, but for those that ask for a link.
sub roles { return [grep { 'ask' ne $_ } map { $_->{role} } @{ $_[0]->asked }] }
sub asked { return $_[0]->state->{asked} }

# The requests of so many parts of an upload, and of its completion.
sub flow {
  my ($self, $parts) = @_;
  return (('part') x ($parts // 3), $self->facts->{complete} ? 'complete' : ());
}

# The last version of each part, in the order of the file.
sub held {
  my ($upload) = @_;
  my %last = map { ($_->{offset} => $_) } @{ $upload->{parts} };
  return map { $last{$_} } sort { $a <=> $b } keys %last;
}

# How much of the last upload the API has lost by the time that it is to complete it.
sub lose {
  my ($self, $index) = @_;
  my $upload = $self->{state}{uploads}[-1];
  $upload->{parts} = [grep { $index * $self->{part} != $_->{offset} } @{ $upload->{parts} }];
  return 0;
}

sub _say {
  my ($self, $got, $point, $record, $headers) = @_;
  my $said = ProjectNameBinaryCorpus::recorded($point, $record, $headers);
  return $got->say(200, $said->{headers}, $JSON->encode($said->{body}{json}));
}

sub _wrong { push @{ $_[0]->{state}{wrong} }, $_[1]; return }

sub _asked {
  my ($self, $role, $got) = @_;
  my $asked = $self->{state}{asked};
  push @$asked, { role => $role, path => $got->{path}, length => $got->{length} };
  my $n = grep { $role eq $_->{role} } @$asked;
  return $self->{says} && $self->{says}->($role, $n, $got);
}

sub answer_api {
  my ($self, $got) = @_;
  my $type = $got->{headers}{'content-type'} // '';
  my $form = $type =~ m{\Amultipart/};
  my $text = $form || $type =~ m{\Aapplication/json} ? $got->read : '';
  my $sent = $form ? $self->_form_of($text, $type) : '' eq $text ? {} : $JSON->decode($text);
  my ($role, $op, $point, $args) = $self->_meant($got, $sent);
  return if $self->_asked('part' eq $role && 'link' eq $self->kind->{bytes} ? 'ask' : $role, $got);
  return $self->_open($got, $point) if 'open' eq $role;
  my ($upload) = grep {
    my $id = $_->{id};
    !$_->{gone} && grep { /\A$id(?:-|\z)/ } values %$args;
  } @{ $self->{state}{uploads} };
  return $got->say(404, $TYPE, '{"reason":"no such upload"}') unless $upload;
  $self->_given_on($role, $op, $args);
  return $self->_take($got, $point, $args, $upload, $form ? sub { $_[0]->($sent->{ $op->{bytes}{field} }) }
    : sub { $got->each_piece($_[0]) }) if 'part' eq $role;
  return $self->_complete($got, $op, $point, $args, $upload) if 'complete' eq $role;
  return $self->_say($got, $point, [map { $self->_listed($_) } held($upload)]) if 'held' eq $role;
  $upload->{gone} = 1 if 'abort' eq $role;
  return $self->_say($got, $point, $upload->{record}) if 'load' ne $role;
  # The record has what opened the upload, but not what the path says already.
  my %path = map { ($_ => 1) } @{ $point->{parts} || [] };
  my $opening = $self->{opening};
  my %told = ((map { ($_ => $opening->{$_}) } grep { !$path{"{$_}"} } keys %$opening),
    %{ $upload->{record} }, %{ $self->{tells}{load} || {} });
  delete @told{ grep { !defined $told{$_} } keys %told };
  return $self->_say($got, $point, \%told);
}

# An operation has what opened the upload, where it takes that.
sub _given_on {
  my ($self, $role, $op, $args) = @_;
  my $opening = $self->{opening};
  for my $name ($op->{args} ? @{ $op->{args} } : ProjectNameBinaryUploads::arguments_for($self->{entity}, $role)) {
    my ($want, $is) = ($opening->{$name}, $args->{$name} // 'not there');
    $self->_wrong("the $name of a $role is $is, not $want") if defined $want && $is ne $want;
  }
  return;
}

# Holds what the model's braces stand for in an operation against what it was given.
sub _stated {
  my ($self, $role, $op, $args, $values) = @_;
  my $fields = $op->{fields} || {};
  for my $name (grep { $fields->{$_} =~ /\{/ } sort keys %$fields) {
    my ($want, $is) = (value_of($fields->{$name}, $values) // '', $args->{$name} // '');
    $self->_wrong("the $name of a $role is $is, not $want") if $is ne $want;
  }
  return;
}

sub _sums { return map { ($_ => $SUMS{$_}->()) } keys %SUMS }

sub _sums_of {
  my (%sums) = @_;
  return map {
    my $sum = $sums{$_}->digest;
    ($_ => MIME::Base64::encode_base64($sum, ''), "$_:hex" => unpack 'H*', $sum);
  } keys %sums;
}

sub _open {
  my ($self, $got, $point) = @_;
  my $uploads = $self->{state}{uploads};
  my $id = 'up-' . (1 + @$uploads);
  my $record = ProjectNameBinaryUploads::record_of($self->{entity}, $self->{kase}, $id);
  push @$uploads, { id => $id, record => $record, parts => [], odd => 0, gone => 0 };
  return $self->_say($got, $point, { %$record, %{ $self->{tells}{open} || {} } });
}

# The members of a form. It keeps the name and the type that a file has there.
sub _form_of {
  my ($self, $text, $type) = @_;
  my ($mark) = $type =~ /boundary="?([^";]+)/;
  my @parts = split /--\Q$mark\E/, $text;
  my %sent;
  for my $part (@parts[1 .. $#parts - 1]) {
    my ($head, $body) = split /\r\n\r\n/, $part, 2;
    my ($name) = $head =~ / name="([^"]*)"/;
    my ($file) = $head =~ / filename="([^"]*)"/;
    my ($is) = $head =~ /^content-type: *(\S+)/im;
    push @{ $self->{state}{names} }, [$file, $is] if defined $file;
    $sent{$name} = substr $body, 0, -2;
  }
  return \%sent;
}

# The endpoint that a request is for: the one that asks for the most of what it is given,
# and of a part before the plain load that it can share one with.
sub _meant {
  my ($self, $got, $sent) = @_;
  my $facts = $self->facts;
  my ($most, @meant) = (-1);
  for my $of ((map { [$_, $facts->{$_}] } grep { $facts->{$_} } @ProjectNameBinaryUploads::ROLES),
    [open => { op => 'create' }], [load => { op => 'load' }]) {
    my ($role, $op) = @$of;
    for my $point (points_of($self->{entity}, $op)) {
      my $args = _given($got, $point, $sent) or next;
      my @asks = @{ ($point->{select} || {})->{exist} || [] };
      next if @asks <= $most || grep { !defined $args->{$_} } @asks;
      ($most, @meant) = (scalar @asks, $role, $op, $point, $args);
    }
  }
  return @meant ? @meant : die "a $got->{method} of $got->{path} is no operation of the upload's\n";
}

# What a request gives an endpoint, by the model's names, or nothing where it is another's.
sub _given {
  my ($got, $point, $sent) = @_;
  my ($path, $query) = split /\?/, $got->{path}, 2;
  my @parts = @{ $point->{parts} || [] };
  my (undef, @at) = split m{/}, $path, -1;
  return if $got->{method} ne $point->{method} || @at != @parts
    || grep { $parts[$_] !~ /\A\{/ && $parts[$_] ne $at[$_] } 0 .. $#parts;
  my $searched = ProjectNameBinaryUploads::searched($query);
  my $args = { %$sent, map { $parts[$_] =~ /\A\{(.*)\}\z/ ? ($1 => $at[$_] =~ s/%([0-9A-Fa-f]{2})/chr hex $1/ger) : () }
    0 .. $#parts };
  my $of = $point->{args} || {};
  $args->{ $_->{name} } = $searched->{ $_->{orig} // $_->{name} } for @{ $of->{query} || [] };
  $args->{ $_->{name} } = $got->{headers}{ lc($_->{orig} // $_->{name}) } for @{ $of->{header} || [] };
  return { map { ($_ => $args->{$_}) } grep { defined $args->{$_} } keys %$args };
}

# Takes a part, or answers the link that its bytes are to go to.
sub _take {
  my ($self, $got, $point, $args, $upload, $pieces) = @_;
  my ($facts, $kind, $n) = ($self->facts, $self->kind, ++$self->{state}{count});
  my $own = $kind->{complete} || $kind->{apart} ? { id => "part-$n" } : $upload->{record};
  my $record = { %$own, %{ $self->{more} } };
  ProjectNameBinarySupport::place($record, $_, "value-$n")
    for grep { !/[{:]/ && 'id' ne $_ } texts_of(($facts->{complete} || {})->{item});
  return $self->_say($got, $point, $record, $self->_keep($args, $upload, $pieces, $record)) if 'link' ne $kind->{bytes};
  my ($fact) = grep { 'write' eq $_->{dir} && $facts->{part}{bytes}{slot} eq $_->{slot} } @{ $point->{links} };
  my $path = "/parts/$n?sig=" . ProjectNameBinarySupport::signature($n);
  $self->{state}{places}{$path} = [$upload, $args, { %$record }];
  ProjectNameBinarySupport::place($record, $fact->{url}, "$self->{far}$path");
  ProjectNameBinarySupport::place($record, $fact->{expires}, ProjectNameBinarySupport::in_future(3600))
    if defined $fact->{expires};
  ProjectNameBinarySupport::place($record, $fact->{headers}, { 'x-part' => "own-5Vd8Yq2m-$n" })
    if defined $fact->{headers};
  return $self->_say($got, $point, $record);
}

sub answer_far {
  my ($self, $got) = @_;
  my $place = $self->{state}{places}{ $got->{path} } or die "no part has the link $got->{path}\n";
  my ($upload, $args, $record) = @$place;
  push @{ $self->{state}{took} }, $got;
  return if $self->_asked('part', $got);
  return $got->say(200, $self->_keep($args, $upload, sub { $got->each_piece($_[0]) }, $record));
}

# Holds what a request states of its bytes against them. Answers the headers that the
# completion is to list.
sub _keep {
  my ($self, $args, $upload, $pieces, $record) = @_;
  my %sums = _sums();
  my ($large, $bytes, $size) = ($SIZE < $self->{size}, '', 0);
  my $after = List::Util::sum0(map { $_->{size} } @{ $upload->{parts} });
  $pieces->(sub {
    my ($piece) = @_;
    $_->add($piece) for values %sums;
    $size += length $piece;
    return $bytes .= $piece unless $large;
    $upload->{odd}++ if $piece ne substr $BLOCKS, ($after + $size - length $piece) % 65536, length $piece;
  });
  my $offset = $large ? $after : index $FILE, $bytes;
  my ($part, $complete) = @{ $self->facts }{qw(part complete)};
  my ($number, $end) = (($part->{first} // 1) + $offset / $self->{part}, $offset + $size - 1);
  my $values = { number => 0 + $number, offset => 0 + $offset, size => 0 + $size,
    range => "bytes $offset-$end/$self->{size}", _sums_of(%sums) };
  $self->_stated('part', $part, $args, $values);
  my $item = ($complete || {})->{item};
  my %tags = map { /\Aheader:(.*)/ ? ($1 => qq("tag-$number")) : () } texts_of($item);
  my $of = sub { return $_[0] =~ /\Aheader:(.*)/ ? $tags{$1} : value_of($_[0], $values, $record) };
  my $entry = !defined $item ? $record : ref $item ? { map { ($_ => $of->($item->{$_})) } keys %$item } : $of->($item);
  push @{ $upload->{parts} }, { offset => 0 + $offset, size => 0 + $size, bytes => $bytes, entry => $entry };
  return \%tags;
}

# The API lists its parts in records of its own, with their tags bare of quotes, and
# without what is null. It gives the number of each only where no completion lists them.
sub _listed {
  my ($self, $part) = @_;
  my $entry = !$self->kind->{list} ? { no => ($self->facts->{part}{first} // 1) + $part->{offset} / $self->{part} }
    : $part->{entry};
  $entry = { tag => $entry } unless ref $entry;
  return $JSON->decode($JSON->encode({ map { ($_ => $entry->{$_}) } grep { defined $entry->{$_} } keys %$entry })
    =~ s/\\"//gr);
}

sub _same { return !ProjectNameBinaryCorpus::differs(@_, '') && !ProjectNameBinaryCorpus::differs(@_[1, 0], '') }

sub _complete {
  my ($self, $got, $op, $point, $args, $upload) = @_;
  my @parts = held($upload);
  my ($size, $list) = ($self->{size}, $op->{list});
  return $got->say(400, $TYPE, '{"reason":"not every part is here"}')
    if $size != List::Util::sum0(map { $_->{size} } @parts)
    || defined $list && !_same($args->{$list}, [map { $_->{entry} } @parts]);
  if ($size <= $SIZE) {
    my %sums = _sums();
    for my $sum (values %sums) { $sum->add($_->{bytes}) for @parts }
    $self->_stated('complete', $op, $args, { size => $size, _sums_of(%sums) });
  }
  return $self->_say($got, $point, defined $op->{entity}
    ? { title => 'finished', key_of($op->{entity})->{field} => "made-$upload->{id}" }
    : { %{ $upload->{record} }, title => 'finished' });
}


# Bytes of a program's own that say where each reading of them began.
package ProjectNameBinaryFarRead;

our @ISA = ('ProjectNameBinarySource');

sub open_at {
  my ($self, $ctx, $at) = @_;
  push @{ $self->{opens} }, $at;
  return $self->SUPER::open_at($ctx, $at);
}


# One that breaks as anything but its first part is read.
package ProjectNameBinaryFarTorn;

our @ISA = ('ProjectNameBinarySource');

sub open_at {
  my ($self, $ctx, $at) = @_;
  return $self->SUPER::open_at($ctx, $at) unless $at;
  my @gives = substr $self->data, $at, 300;
  return sub { shift @gives // die $ctx->make_error('binary_source_refused', 'The file cannot be read.') };
}


package ProjectNameBinaryFarParts;

use Test::More;

BEGIN {
  no strict 'refs';
  *$_ = \&{"ProjectNameBinaryFar::$_"}
    for qw(bare counted featured grown has header_time hooked huge_sources outliving refused showing sizes_of soon
      sources spew wrapped);
  *$_ = \&{"ProjectNameBinaryUploads::$_"} for qw(facts_of key_of points_of);
}

my ($ACCESSOR, $HUGE) = ($ProjectNameBinaryUploads::ACCESSOR, $ProjectNameBinaryFar::HUGE);
my $ONCE = { session => { attempts => 1 } };

# The API has the file whole, and was asked just this for it.
sub came {
  my ($s, $what, @roles) = @_;
  my $state = $s->state;
  is_deeply([grep { 'ask' ne $_ } map { $_->{role} } @{ $state->{asked} }], \@roles, "$what: what is asked");
  my @parts = ProjectNameBinaryFarUploads::held($state->{uploads}[-1]);
  ok($FILE eq join('', map { $_->{bytes} } @parts), "$what: the file");
  return $state;
}

sub error_of { return ProjectNameBinarySupport::refused(@_) }

# The entities whose file goes in numbered parts.
sub uploads { return grep { 'parts' eq ((facts_of($_) || {})->{dialect} // '') } sort keys %$ACCESSOR }

# A stream of the file, which says its size.
sub tape {
  my ($client, %is) = @_;
  my $from = ProjectNameBinaryFarStream->new($FILE, %is);
  return ($client->binary->stream($from->handle, { size => $SIZE }), $from);
}

# As a token has it.
sub digest_of { return MIME::Base64::encode_base64(Digest::SHA::sha256($_[0]), '') }

# A token as a program keeps it.
sub kept { return $JSON->decode($JSON->encode($_[0])) }

# What answers the nth request of a kind in place of the usual.
sub on { my ($role, $nth, $does) = @_; return sub { $role eq $_[0] && $nth == $_[1] && $does->($_[2]) } }

sub status { my ($status, $headers) = @_; return sub { $_[0]->read; $_[0]->say($status, $headers) } }

my @CASES;

# A case can need plugins, or what its upload has, as `:held` or `:abort`, or a feature,
# as `:retry`. It can be about some carriers of the bytes alone (`of`). `file` is its
# length, with the size of its parts, and `more` is of the case as the shared ones have it.
sub add {
  my ($name, $run, %is) = @_;
  push @CASES, { name => $name, run => $run, needs => [], file => [$SIZE, $PART], more => {}, %is };
  return;
}

add('each thing that holds a file goes as it is, in requests that state their length', sub {
  my ($dir, $s) = @_;
  my $client = $s->client;
  for my $source (sources($client, $dir, $FILE)) {
    my ($what, $make, undef, $length) = @$source;
    my $ent = $s->opened($client);
    if (!defined $length) {
      refused(binary_source_refused => sub { $ent->send($make->()) });
      is_deeply($s->roles, [], "$what of no size");
      next;
    }
    my $answers = $ent->send($make->());
    is(Scalar::Util::refaddr($answers) == Scalar::Util::refaddr($ent), !$s->kind->{made}, 'what it answers');
    my $state = came($s, $what, $s->flow);
    is_deeply([map { $_->{size} } @{ $state->{uploads}[-1]{parts} }], [$PART, $PART, 600], "$what: its parts");
    my @unsized = grep { 'part' eq $_->{role} && !defined $_->{length} } @{ $state->{asked} };
    is_deeply(\@unsized, [], "$what: their lengths");
    bare($_, qw(accept-encoding content-length content-type)) for @{ $state->{took} };
  }
});

# The size of the parts alone is the case's, so the one that the record states is its own.
add('a stream of no size goes by the one that the upload\'s record states', sub {
  my (undef, $s) = @_;
  my $client = $s->client;
  my $ent = $s->opened($client);
  $ent->data_set({ %{ $ent->data_get }, bytes => $SIZE });
  $ent->send($client->binary->stream(ProjectNameBinaryFarStream->new($FILE)->handle));
  came($s, 'a stream', $s->flow);
}, needs => ['stream'], more => { size => { part => $PART, total => 'bytes' } });

add('a file of 64 MB goes in the memory of its parts, and in less where that holds none', sub {
  my ($dir, $s) = @_;
  for my $source (grep { 'a stream' ne $_->[0] } huge_sources($s->client, $dir)) {
    my ($what, $make) = @$source;
    for my $buffer ('a path' eq $what ? (16 << 20, 1 << 20) : 16 << 20) {
      my $see = sub { };
      my $client = wrapped($s->client({}, {}, { limit => { buffer => $buffer } }), sub {
        my ($inner, @call) = @_;
        $see->();
        return $inner->(@call);
      });
      my $ent = $s->opened($client);
      my $grew = grown(sub { $ent->send($make->(), undef, { progress => $see = $_[0] }) });
      my $state = $s->state;
      is_deeply([grep { 'ask' ne $_ } map { $_->{role} } @{ $state->{asked} }], [$s->flow(16)], "$what: what is asked");
      is($state->{uploads}[-1]{odd}, 0, "$what: each byte of it");
      # HTTP::Tiny copies a text twice as it sends it.
      cmp_ok($grew, '<', 1 << 20 == $buffer ? $ProjectNameBinaryFar::MOST : $HUGE / 2, "$what with a buffer of $buffer");
    }
  }
}, of => [qw(raw link)], file => [$HUGE, 4 << 20]);

add('a part that memory holds is read once, and a larger one each time it goes', sub {
  my (undef, $s) = @_;
  for my $buffer ($PART, $PART - 1) {
    my $client = $s->client({}, {}, { limit => { buffer => $buffer } });
    my $source = bless $client->binary->bytes($FILE), 'ProjectNameBinaryFarRead';
    my $ent = $s->opened($client);
    $s->says(on(part => 2, status(500)));
    $ent->send($source);
    came($s, "a buffer of $buffer", $s->flow(4));
    my $again = grep { $PART == $_ } @{ $source->{opens} };
    is($again < 2, $buffer == $PART, 'how often its second part is read') or diag("@{ $source->{opens} }");
    next if $buffer == $PART || !has('stream');
    $ent = $s->opened($client);
    refused(binary_source_refused => sub { $ent->send((tape($client))[0]) });
    is_deeply($s->roles, [], 'a stream that cannot give its parts again is refused before one goes');
  }
});

add('a stream goes where its whole alone is over limit.buffer, and where its one part is not', sub {
  my (undef, $s) = @_;
  for my $case ([$PART, $SIZE], [$PART - 1, 600]) {
    my ($buffer, $size) = @$case;
    my $client = $s->client({}, {}, { limit => { buffer => $buffer } });
    my $ent = $s->opened($client);
    $s->set(size => $size);
    my $from = ProjectNameBinaryFarStream->new($FILE, size => $size);
    $ent->send($client->binary->stream($from->handle, { size => $size }));
    my $got = join '', map { $_->{bytes} } ProjectNameBinaryFarUploads::held($s->upload);
    ok($got eq substr($FILE, 0, $size), "a stream of $size");
  }
}, needs => ['stream']);

add('each part in a form has the name of the file and its type', sub {
  my ($dir, $s) = @_;
  spew("$dir/tape.wav", $FILE);
  my $type = { type => 'audio/wav' };
  for my $buffer ($PART, $PART - 1) {
    my $client = $s->client({}, {}, { limit => { buffer => $buffer } });
    for my $file ($client->binary->bytes($FILE, { %$type, name => 'tape.wav' }),
      has('fs') ? $client->binary->path("$dir/tape.wav", $type) : ()) {
      $s->opened($client)->send($file);
      is_deeply($s->state->{names}, [(['tape.wav', 'audio/wav']) x 3], 'what each part says of the file');
    }
  }
}, of => ['form']);

add('a part goes again, alone, where its answer is lost, late or cut, as does a completion', sub {
  my (undef, $s) = @_;
  my $client = $s->client({ connect => 300, idle => 300 });
  my $late = sub { $_[0]->read; $_[0]->gone };
  my %loses = map { my $what = $_; ($what => sub { $_[0]->lose($what); 0 }) } qw(answer rest);
  # What a storage says beside its headers is not read.
  my @faults = (['lost', part => 2, $loses{answer}], ['late', part => 2, $late],
    ('link' eq $s->kind->{bytes} ? () : ['cut', part => 2, $loses{rest}]),
    ($s->facts->{complete} ? map { ["$_ of the end", complete => 1, $loses{$_}] } qw(answer rest) : ()));
  for my $fault (@faults) {
    my ($what, $role, $nth, $does) = @$fault;
    my $ent = $s->opened($client);
    $s->says(on($role, $nth, $does));
    $ent->send($FILE);
    my $state = came($s, $what, 'part' eq $role ? $s->flow(4) : ($s->flow, $role));
    is_deeply([map { $_->{size} } ProjectNameBinaryFarUploads::held($state->{uploads}[-1])], [$PART, $PART, 600],
      "$what: its parts");
    my $token = $ent->token;
    is_deeply([@$token{qw(offset sha256)}], [$SIZE, digest_of($FILE)], "$what: what the token says");
  }
});

add('a stream is read once, and a part of it that failed goes again', sub {
  my (undef, $s) = @_;
  my $client = $s->client;
  my $ent = $s->opened($client);
  my $fails = status(503);
  $s->says(sub { 'part' eq $_[0] && $_[1] =~ /\A[24]\z/ && $fails->($_[2]) });
  $ent->send((tape($client))[0]);
  came($s, 'a stream', $s->flow(5));
  is($ent->token->{sha256}, digest_of($FILE), 'each byte of it is hashed once');
}, needs => ['stream']);

add('of a stream, the last part alone goes again once the API has lost it', sub {
  my (undef, $s) = @_;
  my $client = $s->client;
  my $fails = status(500);
  # Also after a completion that failed for now.
  for my $nth (1, 2) {
    my $ent = $s->opened($client);
    $s->says(sub { 'complete' eq $_[0] && ($_[1] < $nth ? $fails->($_[2]) : $_[1] == $nth && $s->lose(2)) });
    $ent->send((tape($client))[0]);
    came($s, "completion $nth", $s->flow, ('complete') x ($nth - 1), qw(held part complete));
  }
  my $ent = $s->opened($client);
  $s->says(on(complete => 1, sub { $s->lose(1) }));
  my $err = refused(binary_parts_incomplete => sub { $ent->send((tape($client))[0]) }, 'stream');
  is_deeply([map { ($_->code, $_->status) } $err, $err->cause],
    ['binary_parts_incomplete', 400, 'request_status', 400], 'its cause');
  is_deeply($s->roles, [$s->flow, 'held'], 'another part of it cannot go again');
}, needs => ['stream', ':held']);

add('a stream whose parts are all there is asked for its size alone, also where the completion failed', sub {
  my (undef, $s) = @_;
  my $token;
  for my $binary ({}, $ONCE, {}) {
    my $client = $s->client($binary);
    my $parts = defined $token ? 0 : 3;
    my $ent = $parts ? $s->opened($client) : $s->fresh($client)->resume($token);
    $s->clear;
    $s->says(on(complete => 1, status(500)));
    my ($tape) = tape($client);
    if (%$binary) { error_of(sub { $ent->send($tape) }) }
    else { $ent->send($tape) }
    came($s, "$parts parts", $s->flow($parts), %$binary ? () : 'complete');
    $token = $ent->token;
  }
}, needs => ['stream', ':complete']);

add('a part that the API\'s list gives without what is null is not missing', sub {
  my (undef, $s) = @_;
  $s->set(more => { kind => 'part', until => undef });
  my $ent = $s->opened($s->client);
  $s->says(on(complete => 1, sub { $s->lose(1) }));
  $ent->send($FILE);
  came($s, 'a part that is lost', $s->flow, qw(held part complete));
}, needs => [':held', ':list']);

add('a stream is let go at each end of its upload, and where that is complete before', sub {
  my (undef, $s) = @_;
  my $client = $s->client;
  my @long = (size => 1 << 20, piece => $PART);
  my $ent = $s->opened($client);
  $ent->send($FILE);
  my ($tape, $from) = tape($client, @long);
  $ent->send($tape);
  ok($from->ended, 'the upload is complete');
  $ent = $s->opened($client);
  $s->says(sub { 'part' eq $_[0] && status(422)->($_[2]) });
  ($tape, $from) = tape($client, @long);
  is(error_of(sub { $ent->send($tape) })->status, 422, 'a part is refused');
  ok($from->ended, 'and the stream is let go');
}, needs => ['stream']);

add('a source that breaks ends the upload by its own error, and another goes on from there', sub {
  my (undef, $s) = @_;
  my $client = $s->client;
  my $ent = $s->opened($client);
  my ($tape, $from) = tape($client, piece => 700, before => sub { die "the tape broke\n" if 1400 <= $_[0] });
  refused(binary_source_refused => sub { $ent->send($tape) }, 'failed while it was sent');
  ok($from->ended, 'the stream is let go');
  my $token = kept($ent->token);
  is_deeply([$s->roles, $token->{offset}], [['part'], $PART], 'the token has the part that went');
  $s->fresh($client)->resume($token)->send((tape($client))[0]);
  came($s, 'another stream', $s->flow);
  $ent = $s->opened($client);
  refused(binary_source_refused => sub { $ent->send((tape($client, size => 1500))[0]) }, '1500 of the 2600 bytes');
  is_deeply($s->roles, ['part'], 'one that ends early');
}, needs => ['stream']);

add('a stream sends no part before it is known to hold what it declares', sub {
  my (undef, $s) = @_;
  my $client = $s->client;
  # A part goes once it is there whole, and the last one once the stream has ended.
  for my $size ($SIZE + 4, $SIZE - 100) {
    my $ent = $s->opened($client);
    refused(binary_source_refused => sub { $ent->send((tape($client, size => $size, piece => 700))[0]) });
    is_deeply([$s->roles, $ent->token->{offset}], [['part', 'part'], 2 * $PART], "one of $size bytes");
  }
  $s->set(size => 0);
  my $ent = $s->opened($client);
  my $from = ProjectNameBinaryFarStream->new($FILE);
  refused(binary_source_refused => sub { $ent->send($client->binary->stream($from->handle, { size => 0 })) });
  is_deeply($s->roles, [], 'one that declares none');
}, needs => ['stream']);

add('a part that memory does not hold comes cut where its file breaks, and the upload has nothing of it', sub {
  my (undef, $s) = @_;
  my $client = $s->client($ONCE, {}, { limit => { buffer => $PART - 1 } });
  my $ent = $s->opened($client);
  my $torn = bless $client->binary->bytes($FILE), 'ProjectNameBinaryFarTorn';
  refused(binary_source_refused => sub { $ent->send($torn) }, 'cannot be read');
  is_deeply([$ent->token->{offset}, map { $_->{size} } @{ $s->upload->{parts} }], [$PART, $PART], 'the first part is there');
  $ent->send($FILE);
  ok($FILE eq join('', map { $_->{bytes} } ProjectNameBinaryFarUploads::held($s->upload)), 'the file is whole');
});

add('no stage of a call shows what the link of a part states for itself', sub {
  my (undef, $s) = @_;
  my $part = $s->facts->{part};
  my ($point) = points_of($s->{entity}, $part);
  my ($fact) = grep { 'write' eq $_->{dir} && $part->{bytes}{slot} eq $_->{slot} } @{ $point->{links} };
  my $own = $fact->{headers};
  $fact->{headers} = 'own';
  my $done = eval {
    # The API begins anew, with the model as it is now.
    $s->set;
    my $client = $s->client;
    my $shown = showing($client, 'own-5Vd8Yq2m');
    $s->opened($client)->send($FILE);
    my $state = $s->state;
    is_deeply([$shown, map { $_->{headers}{'x-part'} } @{ $state->{took} }], [[], map { "own-5Vd8Yq2m-$_" } 1 .. 3],
      'it goes, and is not shown');
    1;
  };
  my $err = $@;
  defined $own ? $fact->{headers} = $own : delete $fact->{headers};
  die $err unless $done;
}, of => ['link']);

# Only a form has no hash of its bytes, and only some signers ask for one.
add('a signature that holds a hash of the body refuses a part in a form before any request', sub {
  my (undef, $s) = @_;
  my $client = ProjectNameBinaryFar::client($s->{api}, {}, { hmac => { active => $TRUE } },
    ProjectNameBinarySupport::credentialed({}));
  my $ent = $s->opened($client);
  refused(hmac_body => sub { $ent->send($FILE) });
  is_deeply([$s->roles, $ent->token->{offset}], [[], 0], 'nothing goes');
}, needs => [':hmac'], of => ['form']) if $ProjectNameBinaryUploads::HASHES;

add('progress names the part under way and counts whole parts, and a token fits it', sub {
  my (undef, $s) = @_;
  my $first = $s->facts->{part}{first} // 1;
  my $ent = $s->opened($s->client);
  my (@seen, @tokens);
  $s->says(on(part => 2, status(500)));
  $ent->send($FILE, undef, { progress => sub {
    my ($p) = @_;
    push @tokens, my $token = $ent->token;
    push @seen, [@$p{qw(part attempt count total)}, $token->{offset}, scalar @{ $token->{parts} || [] }];
  } });
  my $list = $s->kind->{list};
  is_deeply([grep { defined $_->[0] } @seen], [map {
    my ($n, $attempt) = @$_;
    [$first + $n, $attempt, $n * $PART, $SIZE, $n * $PART, $list ? $n : 0];
  } [0, 1], [1, 1], [1, 2], [2, 2]], 'each part as it begins');
  is_deeply([@{ $seen[-1] }[0, 2 .. 5]], [undef, $SIZE, $SIZE, $SIZE, $list ? 3 : 0], 'and the whole at last');
  is_deeply([map { scalar @{ $_->{parts} || [] } } @tokens], [map { $_->[5] } @seen], 'a token does not change');
});

add('a token changes with no upload, and an upload with no token', sub {
  my (undef, $s) = @_;
  my $client = $s->client($ONCE);
  my $ent = $s->opened($client);
  $s->says(on(part => 3, status(500)));
  error_of(sub { $ent->send($FILE) });
  my $token = $ent->token;
  my $text = $JSON->encode($token);
  my $given = kept($token);
  my $other = $s->fresh($client)->resume($given);
  for my $spoilt ($given, $ent->token, $other->token) {
    %$_ = () for grep { 'HASH' eq ref } @{ $spoilt->{parts} || [] };
    @{ $spoilt->{parts} } = ();
    %{ $spoilt->{match} } = ();
  }
  is($JSON->encode($_->token), $text, 'the token is as before') for $ent, $other;
  for my $one ($other, $ent) {
    $s->clear;
    $one->send($FILE);
    came($s, 'its last part', $s->flow(1));
    is($JSON->encode($token), $text, 'and the token that was read stays');
  }
});

add('what a hook does to the answer of a part that went changes nothing that the completion lists', sub {
  my (undef, $s) = @_;
  my @told;
  my $client = hooked($s->client, sub {
    my ($stage, $ctx) = @_;
    if ('PrePoint' eq $stage) { %$_ = () for splice @told }
    my $record = ($ctx->{result} || {})->{resdata};
    push @told, $record if 'PreDone' eq $stage && Voxgig::Struct::ismap($record);
  });
  my $ent = $s->opened($client);
  @told = ();
  $ent->send($FILE);
  came($s, 'a file', $s->flow);
}, needs => [':complete']);

add('explain has the last request of an upload and what ended one, and its control can serve again', sub {
  my (undef, $s) = @_;
  my $control = { explain => {} };
  my $ent = $s->opened($s->client);
  $ent->send($FILE, undef, $control);
  is_deeply([keys %$control], ['explain'], 'the control has nothing more');
  my $last = $s->asked->[-1]{path};
  like($control->{explain}{fetchdef}{url}, qr/\Q$last\E\z/, 'it names the last request');
  $ent = $s->opened($s->client);
  $s->says(sub { 'part' eq $_[0] && status(403)->($_[2]) });
  my $err = error_of(sub { $ent->send($FILE, undef, $control) });
  is($control->{explain}{err}{message}, "$err", 'and what ended it');
  is(Scalar::Util::refaddr($ent->create($s->{opening}, $control)), Scalar::Util::refaddr($ent), 'it serves again');
});

add('an upload that has begun keeps the size of its parts, whatever the chunk of a later call', sub {
  my (undef, $s) = @_;
  my $ent = $s->opened($s->client($ONCE));
  $s->says(on(part => 2, status(500)));
  error_of(sub { $ent->send($FILE, { chunk => $PART }) });
  $ent->send($FILE, { chunk => 700 });
  my $state = came($s, 'a file', $s->flow(4));
  is_deeply([map { $_->{size} } ProjectNameBinaryFarUploads::held($state->{uploads}[-1])], [$PART, $PART, 600], 'its parts');
}, more => { size => { max => 5000 } });

add('a completion that lists no part goes again alone once every part is there', sub {
  my (undef, $s) = @_;
  my $ent = $s->opened($s->client($ONCE));
  $s->says(on(complete => 1, status(500)));
  error_of(sub { $ent->send($FILE) });
  $ent->send($FILE);
  came($s, 'a file', $s->flow, 'complete');
}, needs => [':complete'], more => { session => { complete => { list => undef, item => undef } } });

add('a completion that the API puts off until a date is asked for again then', sub {
  my (undef, $s) = @_;
  my $ent = $s->opened($s->client);
  $s->says(on(complete => 1, sub { status(202, { 'retry-after' => header_time(1) })->(@_) }));
  soon(sub { $ent->send($FILE) }, 3);
  came($s, 'a file', $s->flow, 'complete');
}, needs => [':complete']);

add('a token of an upload that has every part sends none', sub {
  my (undef, $s) = @_;
  my $client = $s->client;
  my $ent = $s->opened($client);
  $ent->send($FILE);
  my $other = $s->fresh($client)->resume($ent->token);
  $s->clear;
  $other->send($FILE);
  came($s, 'a file', $s->flow(0));
});

add('the match of a token gives an entity its key and what found it, and its record the rest', sub {
  my (undef, $s) = @_;
  my $client = $s->client;
  my $token = $s->opened($client)->token;
  my $ent = $s->fresh($client)->resume($token);
  my %taken = (key_of($s->{entity})->{name} => 1);
  for my $op (ProjectNameBinaryUploads::operations($s->{entity})) {
    my %takes = map { ($_->{name} => 1) } map { ProjectNameBinaryUploads::arguments_of($_) } points_of($s->{entity}, $op);
    $taken{$_} = 1 for grep { $takes{$_} } @{ $op->{args} || [] };
  }
  my ($held, $record) = ($token->{match}, $ent->data_get);
  is_deeply($ent->match_get, { map { ($_ => $held->{$_}) } grep { $taken{$_} } keys %$held }, 'what finds it');
  is_deeply({ map { ($_ => $record->{$_}) } keys %$held }, $held, 'and what it is');
});

add('a token of an upload ends nothing at a link, and the refusal names the operation that does', sub {
  my (undef, $s) = @_;
  my $client = $s->client;
  my $token = $s->opened($client)->token;
  my ($op, $action) = @{ $s->facts->{abort} || {} }{qw(op action)};
  my $given = defined $action ? qq({ '\$action' => '$action' }) : '';
  refused(binary_resume_invalid => sub { $client->binary->abort($token) },
    defined $op ? "call its $op($given) to give it up" : 'its API has no operation that gives it up');
}, needs => ['indirect']);

add('a token names its upload, also where no operation takes the key', sub {
  my (undef, $s) = @_;
  my $facts = $s->facts;
  my %part = %{ $facts->{part} };
  delete @part{qw(args fields)};
  $facts->{part} = \%part;
  delete @$facts{qw(complete abort held loads)};
  $s->clear;
  my $client = $s->client;
  my $token = $s->opened($client)->token;
  my $name = key_of($s->{entity})->{name};
  is_deeply([$token->{match}{$name}, $s->fresh($client)->resume($token)->match_get->{$name}], [($s->upload->{id}) x 2],
    'the token and who goes on by it');
});

add('a call that fails leaves the upload as it was', sub {
  my (undef, $s) = @_;
  my $ent = $s->opened($s->client);
  $s->says(sub { 'part' eq $_[0] && 1 < $_[1] && status(422)->($_[2]) });
  is(error_of(sub { $ent->send($FILE) })->status, 422, 'a part is refused');
  my $token = $ent->token;
  $s->clear;
  $s->says(on(open => 1, status(422)));
  is(error_of(sub { $ent->create($s->{opening}) })->status, 422, 'and so is a create');
  is_deeply([$s->roles, $token->{offset}, $ent->token], [['open'], $PART, $token], 'the token');
  $s->clear;
  $ent->send($FILE);
  came($s, 'the rest', $s->flow(2));
});

add('an upload that another entity loads goes on with what the path of that load has', sub {
  my (undef, $s) = @_;
  my $client = $s->client;
  # The record says nothing of what it was loaded by.
  my %none = map { ($_ => undef) } grep { defined $s->{opening}{$_} }
    ProjectNameBinaryUploads::arguments_for($s->{entity}, 'load');
  $s->set(tells => { load => \%none });
  $s->opened($client);
  my $ent = $s->loaded($client);
  my $match = $ent->match_get;
  is_deeply($s->fresh($client)->resume($ent->token)->match_get, $match, 'the match of a resumed one');
  $ent->send($FILE);
  came($s, 'a file', $s->flow);
  is_deeply($ent->match_get, $match, 'the match that loaded it');
}, needs => [':loads']);

add('a size that the upload\'s record alone states is loaded once, before a part goes', sub {
  my (undef, $s) = @_;
  $s->set(tells => { load => { bytes => $SIZE } });
  my $client = $s->client;
  my $ent = $s->opened($client);
  $s->says(on(part => 1, status(500)));
  $ent->send($client->binary->stream(ProjectNameBinaryFarStream->new($FILE)->handle));
  came($s, 'a stream', 'load', $s->flow(4));
}, needs => ['stream', ':loads'], more => { size => { part => $PART, total => 'bytes' } });

add('a link is asked for with each part, whatever the upload\'s own record holds', sub {
  my (undef, $s) = @_;
  my $part = $s->facts->{part};
  my ($own) = points_of($s->{entity}, { op => 'load' });
  my ($asks) = points_of($s->{entity}, $part);
  my ($kept, $links) = ($own->{links}, $asks->{links});
  my ($fact) = grep { 'write' eq $_->{dir} && $part->{bytes}{slot} eq $_->{slot} } @$links;
  my $good = {};
  ProjectNameBinarySupport::place($good, $fact->{url}, "$s->{far}/parts/none");
  ProjectNameBinarySupport::place($good, $fact->{expires}, ProjectNameBinarySupport::in_future(3600))
    if defined $fact->{expires};
  my $done = eval {
    $own->{links} = $links;
    my $bare = { entity => undef, accessor => undef, args => [@{ $part->{args} }, key_of($s->{entity})->{name}] };
    my %kept = map { ($_ => { load => $FALSE }) } keys %{ $part->{fields} };
    # The completion then lists each answer whole, but for its link.
    my $kase = { args => \%kept, file => { part => $PART }, session => { part => $bare, complete => { item => undef } } };
    ProjectNameBinaryUploads::stating($s->{entity}, $kase, sub {
      $s->set(tells => { open => $good });
      $s->opened($s->client)->send($FILE);
      is(scalar @{ came($s, 'a file', $s->flow)->{took} }, 3, 'each part goes to a link of its own');
    });
    1;
  };
  my $err = $@;
  $own->{links} = $kept;
  die $err unless $done;
}, needs => [':reads', ':loads'], of => ['link']);

add('a call given up on ends at once, and leaves a token to go on by', sub {
  my (undef, $s) = @_;
  my $client = $s->client;
  my ($after, $wait) = ({ 'retry-after' => '20' }, \&ProjectNameHelpers::wait_ms);
  no warnings 'redefine';
  local *ProjectNameHelpers::wait_ms = sub { $s->stop; return $wait->(@_) };
  # As a part is sent, and as the upload waits to send it, or its completion, again.
  my @ends = ([part => sub { $s->stop; 0 }, $PART], [part => status(503, $after), $PART],
    ($s->facts->{complete} ? map { [complete => status($_, $after), $SIZE] } 503, 202 : ()));
  for my $end (@ends) {
    my ($role, $does, $offset) = @$end;
    my $ent = $s->opened($client);
    my $signal = $s->signal;
    $s->says(on($role, 'part' eq $role ? 2 : 1, $does));
    soon(sub { refused(request_aborted => sub { $ent->send($FILE, undef, { signal => $signal }) }) });
    my $token = $ent->token;
    is_deeply([@$token{qw(offset sha256)}], [$offset, digest_of(substr $FILE, 0, $offset)], 'what the token says');
    $s->clear;
    $ent->send($FILE);
    came($s, 'the rest', $s->flow($offset == $PART ? 2 : 0));
  }
  my $ent = $s->opened($client);
  refused(request_aborted => sub { $ent->send($FILE, undef, { signal => sub { 1 } }) });
  is_deeply($s->roles, [], 'one that is over before it begins asks for nothing');
});

add('the retry feature sends a part again by itself, which the upload does not count', sub {
  my ($dir, $s) = @_;
  my $client = $s->client($ONCE, { retry => { active => $TRUE, delay => { min => 1, max => 2 } } });
  for my $source (grep { defined $_->[3] } sources($client, $dir, $FILE)) {
    my $ent = $s->opened($client);
    $s->says(on(part => 2, status(503)));
    $ent->send($source->[1]->());
    came($s, $source->[0], $s->flow(4));
  }
}, needs => [':retry']);

add('what an upload leaves on its client and its calls does not grow with its parts', sub {
  my (undef, $s) = @_;
  my ($few, $many) = map {
    my $count = $_;
    my @outs;
    my $client = hooked($s->client, sub {
      my ($stage, $ctx) = @_;
      push @outs, [sizes_of($ctx->{out}, 'out', {})] if 'PreDone' eq $stage;
    });
    my $ent = $s->opened($client);
    @outs = ();
    $s->set(size => 100 * $count);
    $ent->send(substr $FILE, 0, 100 * $count);
    is(scalar @{ $s->upload->{parts} }, $count, "$count parts");
    [$outs[$count - 1], [sizes_of($client->{_binary}, 'binary', {})]];
  } 3, 12;
  is_deeply($many, $few, 'what is left');
}, file => [$SIZE, 100]);

add('an upload\'s entity and its client go with their last reference', sub {
  my (undef, $s) = @_;
  my $client = $s->client($ONCE);
  for my $fails (0, 1) {
    my $ent = $s->opened($client);
    $s->says(on(part => 2, status(500))) if $fails;
    $fails ? error_of(sub { $ent->send($FILE) }) : $ent->send($FILE);
    Scalar::Util::weaken($ent);
    ok(!defined $ent, $fails ? 'one whose upload failed' : 'one whose upload is complete');
  }
});

add('an upload that is over, or has failed, leaves neither its contexts nor its file', sub {
  my ($dir, $s) = @_;
  # A part that memory does not hold is read from its file as it is sent.
  for my $buffer ($PART, $PART - 1) {
    for my $of (grep { defined $_->[3] && ($PART == $buffer || $_->[2]) } sources($s->client, $dir, $FILE)) {
      my ($what, $make) = @$of;
      for my $fails (0, 1) {
        my $client = $s->client($ONCE, {}, { limit => { buffer => $buffer } });
        my $ent = $s->opened($client);
        $s->says($fails ? sub { 'part' eq $_[0] && 1 < $_[1] && status(422)->($_[2]) } : undef);
        my $left = outliving($client, $make, sub {
          my ($file) = @_;
          $fails ? error_of(sub { $ent->send($file) }) : $ent->send($file);
        });
        is($left, 0, "$what, by a buffer of $buffer" . ($fails ? ', that fails' : ''));
      }
    }
  }
});

add('a plugin that an upload needs is named before any request, and no other is needed', sub {
  my (undef, $s) = @_;
  my %needed = map { ($_ => 1) } 'session-parts', @{ $s->kind->{plugins} };
  my $token = $s->opened($s->client)->token;
  for my $name (qw(session-parts digest indirect)) {
    my $client = $s->client;
    my $ent = $s->opened($client);
    delete $client->{_binary}{plugins}{$name};
    if (!$needed{$name}) {
      $ent->send($FILE);
      came($s, "without $name", $s->flow);
      next;
    }
    refused(binary_feature_inactive => $_, $name) for sub { $ent->send($FILE) },
      'session-parts' eq $name ? (sub { $ent->token }, sub { $s->fresh($client)->resume($token) }) : ();
    is_deeply($s->roles, [], "nothing is asked without $name");
  }
});

add('a hash that the completion alone states needs its plugin before anything is loaded', sub {
  my (undef, $s) = @_;
  my $client = $s->client;
  my $ent = $s->opened($client);
  my $data = $ent->data_get;
  $ent->data_set({ map { ($_ => $data->{$_}) } grep { 'limits' ne $_ } keys %$data });
  my $digest = delete $client->{_binary}{plugins}{digest};
  refused(binary_feature_inactive => sub { $ent->send($FILE) }, 'digest');
  is_deeply($s->roles, [], 'nothing is asked');
  $client->{_binary}{plugins}{digest} = $digest;
  $ent->send($FILE);
  came($s, 'a file', 'load', $s->flow);
}, needs => ['digest', ':complete', ':loads'], more => {
  session => { complete => { fields => { 'x-sum' => '{sha256}' } } }, size => { part => 'limits.part' } });

# Runs what a case does as the nth request with a part's bytes goes out, whose answer it
# can give, and counts those requests.
sub meeting {
  my ($client, $nth, $does) = @_;
  my $count = 0;
  wrapped($client, sub {
    my ($inner, @call) = @_;
    my $def = $call[2];
    my $part = defined $def->{body} && 'write' eq (($def->{transfer} || {})->{direction} // '');
    my @given = $part && ++$count == $nth ? $does->() : ();
    return @given ? @given : $inner->(@call);
  });
  return \$count;
}

# Each waits for its answers, so the next runs as a part of the one before is to go.
add('uploads of one client at once do not mix, and their tokens can be read', sub {
  my (undef, $s) = @_;
  my $client = $s->client;
  my @ents = map { $s->opened($client) } 0 .. 2;
  my @offsets;
  meeting($client, 2, sub { $ents[1]->send($FILE); push @offsets, map { $_->token->{offset} } @ents; () });
  meeting($client, 4, sub { $ents[2]->send($FILE); () });
  $ents[0]->send($FILE);
  my $uploads = $s->state->{uploads};
  ok($FILE eq join('', map { $_->{bytes} } ProjectNameBinaryFarUploads::held($_)), 'each has the file') for @$uploads;
  is_deeply(\@offsets, [$PART, $SIZE, $SIZE], 'a token is that of its own upload');
  is_deeply([map { $_->token->{offset} } @ents], [($SIZE) x 3], 'at the end as well');
});

sub mock {
  my ($client) = @_;
  my ($mock) = grep { 'test' eq $_->{name} } @{ $client->{features} };
  return $mock;
}

# What the mock has in the slot that an upload is for.
sub in_slot {
  my ($client, $ent, $beside) = @_;
  my $name = $ent->get_name;
  my ($entity, $action) = @{ facts_of($name)->{slot} }{qw(entity action)};
  my $id = ($entity // $name) eq $name ? $ent->data_get->{ key_of($name)->{field} } : $beside // 'p1';
  my $slots = mock($client)->slots->{ $entity // $name } || {};
  return (($slots->{$id} || {})->{$action} || {})->{etag};
}

sub tag_of { return '"' . substr(Digest::SHA::sha256_hex($_[0]), 0, 32) . '"' }

add('in test mode a stream goes in parts to the slot that its upload is for, beside another', sub {
  my (undef, $s) = @_;
  my $client = $s->offline([qw(p1 p2)]);
  my @files = ($FILE, scalar reverse $FILE);
  my @ents = map { $s->opened($client, $s->naming($_)) } qw(p1 p2);
  my $send = sub {
    my ($i) = @_;
    my $from = ProjectNameBinaryFarStream->new($files[$i])->handle;
    $ents[$i]->send($client->binary->stream($from, { size => $SIZE }));
    return;
  };
  meeting($client, 2, sub { $send->(1) });
  $send->(0);
  is_deeply([in_slot($client, $ents[0], 'p1'), in_slot($client, $ents[1], 'p2')], [map { tag_of($_) } @files],
    'each slot its own');
}, needs => ['stream']);

add('in test mode a call of the same operations by hand is answered as any, and changes no upload', sub {
  my (undef, $s) = @_;
  my $client = $s->offline;
  my $ent = $s->opened($client, $s->naming('p1'));
  my @ops = @{ $s->facts }{qw(part complete)};
  for my $op (grep { $_ && 'create' eq $_->{op} } @ops) {
    my $accessor = $op->{accessor};
    my $other = defined $op->{entity} ? $client->$accessor() : $s->fresh($client);
    my $fields = $op->{fields} || {};
    my (undef, $given) = ProjectNameBinarySupport::needs((points_of($s->{entity}, $op))[0]);
    my $made = $other->create({ %$given, (defined $op->{entity} ? () : %{ $ent->data_get }),
      (map { ($_ => ProjectNameBinaryUploads::inside($ent->data_get, $fields->{$_})) }
        grep { $fields->{$_} !~ /\{/ } keys %$fields),
      (defined $op->{list} ? ($op->{list} => []) : ()) });
    is(Scalar::Util::refaddr($made), Scalar::Util::refaddr($other), "a $op->{op} answers its entity");
  }
  is_deeply(mock($client)->slots, {}, 'no slot has a file');
  $ent->send($FILE);
  is(in_slot($client, $ent), tag_of($FILE), 'the upload goes');
});

add('in test mode an upload that is given up as the bytes of a part come is no file', sub {
  my (undef, $s) = @_;
  my $client = $s->offline;
  my $ent = $s->opened($client, $s->naming('p1'));
  my ($op, $action) = @{ $s->facts->{abort} }{qw(op action)};
  meeting($client, 2, sub {
    my $other = $s->fresh($client);
    $other->data_set($ent->data_get);
    $other->$op({ defined $action ? ('$action' => $action) : () });
    return;
  });
  refused(binary_session_expired => sub { $ent->send($FILE) });
  is_deeply(mock($client)->slots, {}, 'no slot has a file');
}, needs => [':abort']);

add('in test mode a part that the mock has lost goes again, and no other', sub {
  my (undef, $s) = @_;
  my $client = $s->offline;
  my $ent = $s->opened($client, $s->naming('p1'));
  my $sent = meeting($client, 3, sub {
    $_->[1] = undef for grep { ref } values %{ mock($client)->{uploads} };
    return;
  });
  $ent->send($FILE);
  is_deeply([$$sent, in_slot($client, $ent)], [4, tag_of($FILE)], 'one part more');
}, needs => [':held']);

add('in test mode an upload is its entity\'s, and another\'s with its key changes nothing of it', sub {
  my (undef, $s) = @_;
  my $client = $s->offline(['p1'], $ONCE);
  my $ent = $s->opened($client, $s->naming('p1'));
  meeting($client, 2, sub { (undef, 'the connection was lost') });
  error_of(sub { $ent->send($FILE) });
  for my $name (grep { $s->{entity} ne $_ } uploads()) {
    ProjectNameBinaryUploads::entity_of($client, $name)->create({
      %{ ProjectNameBinaryUploads::opening_of($name, { file => { part => $PART } }) },
      key_of($name)->{field} => $ent->data_get->{ key_of($s->{entity})->{field} } });
  }
  $ent->send($FILE);
  is(in_slot($client, $ent), tag_of($FILE), 'the upload goes on');
});

add('in test mode what a hook does to an answer changes no record of the mock', sub {
  my (undef, $s) = @_;
  my @told;
  my $client = hooked($s->offline, sub {
    my ($stage, $ctx) = @_;
    push @told, $ctx->{result}{resdata} if 'PreDone' eq $stage && $ctx->{result};
  });
  my $ent = $s->opened($client, $s->naming('p1'));
  $ent->send($FILE);
  my $text = $JSON->encode(mock($client)->{records});
  %$_ = () for grep { Voxgig::Struct::ismap($_) } @told;
  is($JSON->encode(mock($client)->{records}), $text, 'the mock has what it had');
});

add('in test mode the answers of an upload are whole, whatever the network does to a file', sub {
  my (undef, $s) = @_;
  my %held = map { ($_ => { p1 => {} }) } $s->beside;
  my $client = ProjectNameSDK->test({ entity => \%held, net => { body => { corrupt => { at => 1 } } } },
    ProjectNameTestRunner::at_path({ feature => { binary => { active => $TRUE } } }));
  my $ent = $s->opened($client, $s->naming('p1'));
  $ent->send($FILE);
  is(in_slot($client, $ent), tag_of($FILE), 'the slot has the file');
});

my @UPLOADS = uploads();

sub can_run {
  my ($kind, $need) = @_;
  return has($need) unless $need =~ s/\A://;
  return exists $kind->{$need} ? $kind->{$need} : featured($need);
}

# Every case on each upload, or the plugin that one lacks here.
sub cases {
  my @out;
  for my $entity (@UPLOADS) {
    my $kind = ProjectNameBinaryUploads::kind_of($entity);
    my ($lacks) = grep { !has($_) } 'session-parts', @{ $kind->{plugins} };
    push @out, $lacks ? [$entity, { name => 'an upload is refused for the plugin that this SDK lacks',
      file => [$SIZE, $PART], more => {}, run => sub {
        my (undef, $s) = @_;
        refused(binary_feature_inactive => sub { $s->opened($s->client)->send($FILE) }, $lacks);
        is_deeply($s->roles, [], 'nothing is asked');
      } }] : map { [$entity, $_] } grep {
        my ($needs, $of) = @$_{qw(needs of)};
        (!$of || grep { $kind->{bytes} eq $_ } @$of) && !grep { !can_run($kind, $_) } @$needs;
      } @CASES;
  }
  return @out;
}

my $LACKS = 'MSWin32' eq $^O ? 'this perl forks threads (Windows)'
  : @UPLOADS ? undef : 'this SDK declares no upload in parts';

counted('uploads in parts', $LACKS, map {
  my ($entity, $is) = @$_;
  my ($size, $part) = @{ $is->{file} };
  ["$entity: $is->{name}", sub {
    my ($dir) = @_;
    my $kase = { file => { size => $size, part => $part }, %{ $is->{more} } };
    ProjectNameBinaryUploads::stating($entity, $kase, sub {
      ProjectNameBinaryFarUploads->new($entity, $kase)->serve(sub { $is->{run}->($dir, $_[0]) });
    });
  }];
} cases());

done_testing();
