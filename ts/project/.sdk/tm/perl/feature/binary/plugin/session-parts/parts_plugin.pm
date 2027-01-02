# ProjectName SDK binary feature: session-parts plugin
#
# Upload sessions in parts: the API's operations open an upload, take a part
# each, and complete the file.

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use List::Util ();
use POSIX ();
use Scalar::Util ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../../../../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../../../../core/helpers.pm"));
require(Cwd::abs_path("$__dir/../../../../core/control.pm"));
require(Cwd::abs_path("$__dir/../../../../utility/binary.pm"));
require(Cwd::abs_path("$__dir/../../../../utility/media.pm"));
require(Cwd::abs_path("$__dir/../../../../utility/option.pm"));
require(Cwd::abs_path("$__dir/../../../../utility/param.pm"));
require(Cwd::abs_path("$__dir/../../../../utility/transfer.pm"));
require(Cwd::abs_path("$__dir/../../binary_session.pm"));
require(Cwd::abs_path("$__dir/parts_far.pm"));


# The operations of an upload, and the values that they take from its entity.
package ProjectNameBinaryParts;

# The answers after which the same request can succeed, beside a 5xx and none.
my %PASSING = (408 => 1, 425 => 1, 429 => 1);
my @HASHES = qw(md5 sha1 sha256 sha512);
my %HASHED = map { $_ => 1 } @HASHES;
# The values that the model names in braces. One alone is sent as the number it is.
my $BRACES = qr/\{(\w+)(:hex)?\}/;
my $LONE = qr/\A\{(number|offset|size)\}\z/;
my @ARGUMENTS = qw(params query header cookie);

sub _scalar {
  my ($value) = @_;
  return ProjectNameHelpers::given($value) && ProjectNameBinarySession::scalar_value($value) ? 1 : 0;
}

# The first of some values that is one, as a JSON null is not.
sub _first {
  my ($found) = grep { ProjectNameHelpers::given($_) } @_;
  return $found;
}

# (Str $name, Any $value, ...) -> HashRef, of the scalar values alone
sub _present {
  my %held;
  while (my ($name, $value) = splice @_, 0, 2) {
    $held{$name} = $value if _scalar($value);
  }
  return \%held;
}

sub _text { return ProjectNameHelpers::wire_text($_[0]) }

sub counted {
  my ($value) = @_;
  return ProjectNameBinarySession::whole($value) ? 0 + $value : undef;
}

# What the model states in place of a number: where the session's record has it.
sub path {
  my ($value) = @_;
  return defined $value && !ref $value && $value !~ /\A\d+\z/ ? 1 : 0;
}

sub _model {
  my ($entity, $name) = @_;
  return ($entity->{_entctx}{config}{entity} || {})->{ $name // $entity->get_name } || {};
}

sub session_of { return _model($_[0])->{session} }

sub _points_of {
  my ($entity, $op) = @_;
  return @{ ((_model($entity, $op->{entity})->{op} || {})->{ $op->{op} } || {})->{points} || [] };
}

# The arguments of an operation's endpoints.
sub args_of {
  my ($entity, $op) = @_;
  my $action = $op->{action} // '';
  my @points = grep { $action eq (($_->{select} || {})->{'$action'} // '') } _points_of($entity, $op);
  return map { my $args = $_->{args} || {}; map { @{ $args->{$_} || [] } } @ARGUMENTS } @points;
}

# The operations of an upload, and the plain load of its entity with what that requires.
sub _operations {
  my ($entity) = @_;
  my $load = { op => 'load' };
  $load->{args} = [map { $_->{name} } grep { ProjectNameHelpers::is_true($_->{reqd}) } args_of($entity, $load)];
  my @own = @{ session_of($entity) }{qw(part complete abort held)};
  return grep { defined } @own, $load;
}

# The paths of the values that operations take from the session's record.
sub record_paths {
  return grep { !_braced($_) } map { my $fields = $_->{fields} || {}; map { $fields->{$_} } sort keys %$fields } @_;
}

# An entity's key: its name in a match, and its field in a record.
sub _key_of {
  my ($entity) = @_;
  my ($name, $field) = @{ _model($entity)->{id} || {} }{qw(name field)};
  $name = 'id' if '' eq ($name // '');
  return ($name, '' eq ($field // '') ? $name : $field);
}

sub _key_name { return (_key_of($_[0]))[0] }

sub _key_field { return (_key_of($_[0]))[1] }

# The key of the record that an entity stands for, which its match names first. A list of
# its own, since a grep over the members of a map would put those that it lacks there.
sub record_key {
  my ($entity) = @_;
  my ($name, $field) = _key_of($entity);
  my @keys = (($entity->{_match} || {})->{$name}, ($entity->{_data} || {})->{$field});
  my ($key) = grep { _scalar($_) } @keys;
  return $key;
}

# The record that an entity holds, unless its match names another.
sub _record_of {
  my ($entity) = @_;
  my $data = $entity->{_data} || {};
  my $key = $data->{ _key_field($entity) };
  return !_scalar($key) || _text($key) eq _text(record_key($entity)) ? $data : undef;
}

# The value at a path of the session's record, from the entity or else from what a load
# told. A token holds each under the whole of its path.
sub record_value {
  my ($entity, $path, $told) = @_;
  my $key = $path eq _key_field($entity) ? record_key($entity) : undef;
  return $key // _first(map {
    _first($_->{$path}, scalar ProjectNameBinarySession::value_at($path, $_, undef))
  } grep { defined } _record_of($entity), $told);
}

# The size of each part that the API fixes, by a number or in the session's record.
sub fixed_part {
  my ($entity, $told) = @_;
  my $part = (session_of($entity)->{size} || {})->{part};
  my $size = counted(path($part) ? record_value($entity, $part, $told) : $part);
  return ProjectNameBinarySession::whole($size, 1) ? $size : undef;
}

# The size of the parts that an upload has begun with, which the rest of it keeps.
sub begun {
  my ($state) = @_;
  return $state->{resumed} || 0 < ($state->{offset} // 0) ? $state->{part} : undef;
}

# Whether a call must give an argument, for each endpoint that takes one of that name.
sub _args_named {
  my ($entity, $op, $name) = @_;
  return map { ProjectNameHelpers::is_true($_->{reqd}) } grep { $name eq $_->{name} } args_of($entity, $op);
}

# What the caller gave for an argument that the session leaves open. One that the
# operation requires can also stand in the record, or in what opened the upload.
sub arg_of {
  my ($entity, $state, $op, $name) = @_;
  return record_key($entity) if $name eq _key_name($entity);
  my $given = _first(map { ($_ || {})->{$name} } $entity->{_match}, $state->{given});
  my @required = _args_named($entity, $op, $name);
  return $given if defined $given || (@required && !grep { $_ } @required);
  return _first(map { ($_ || {})->{$name} } _record_of($entity), $state->{sent});
}

sub _braced {
  my ($text) = @_;
  return $text =~ $BRACES ? 1 : 0;
}

sub hashes_in {
  my %named = map { ($_ => 1) } map { /\{(\w+)(?::hex)?\}/g } @_;
  return grep { $named{$_} } @HASHES;
}

# (Str|HashRef|undef $item) -> Str list
sub texts_of {
  my ($item) = @_;
  return ref $item ? values %$item : grep { defined } $item;
}

sub filled {
  my ($text, $values) = @_;
  return 0 + $values->{$1} if $text =~ $LONE;
  return $text =~ s/$BRACES/$HASHED{$1} ? $values->{sums}{$1}{digest}->(defined $2) : $values->{$1}/ger;
}

# Whether another request can be answered otherwise: none answered this one, or
# its answer says so.
sub passing {
  my ($err) = @_;
  my $status = ProjectNameBinarySession::status_of($err);
  return 1 if $PASSING{$status} || 500 <= $status;
  return $status < 300 && ProjectNameBinarySession::code_of($err) !~ $ProjectNameBinarySession::REFUSAL ? 1 : 0;
}

# A value as it is compared: an entity tag without its quotes or its mark as weak.
sub _plain {
  my ($value) = @_;
  return Voxgig::Struct::jsonify($value, { indent => 0 }) if Voxgig::Struct::isnode($value);
  return _text($value) =~ s{\AW/}{}r =~ s/\A"(.*)"\z/$1/r;
}

sub _values_in {
  my ($record) = @_;
  my @values = Voxgig::Struct::ismap($record) ? grep { ProjectNameHelpers::given($_) } values %$record : ();
  return map { (_plain($_), _values_in($_)) } @values;
}

# Whether a record of the API's own list is of the part that an entry names.
sub lists {
  my ($record, $entry) = @_;
  my %has = map { $_ => 1 } _values_in($record);
  return $has{ _plain($entry) } ? 1 : 0 unless Voxgig::Struct::ismap($entry);
  for my $name (grep { ProjectNameHelpers::given($entry->{$_}) } keys %$entry) {
    my ($said, $known) = (_plain($entry->{$name}), ($record || {})->{$name});
    return 0 unless ProjectNameHelpers::given($known) ? $said eq _plain($known) : $has{$said};
  }
  return 1;
}

# A record without its link, which is a secret that no receipt holds.
sub unlinked {
  my ($entity, $op, $record) = @_;
  my $out = Voxgig::Struct::clone($record);
  for my $fact (map { @{ $_->{links} || [] } } _points_of($entity, $op)) {
    my @paths = (@$fact{qw(url expires method fields digest)}, texts_of($fact->{headers}));
    for my $path (grep { defined } @paths) {
      my @names = split /\./, $path;
      my $last = pop @names;
      my $at = $out;
      $at = Voxgig::Struct::ismap($at) ? $at->{$_} : undef for @names;
      delete $at->{$last} if Voxgig::Struct::ismap($at);
    }
  }
  return $out;
}

# An upload begins with a create, or goes on with the record that a load finds, and
# its other operations take what either was given, but for the key of that call.
sub found {
  my ($ctx, $state) = @_;
  my ($entity, $result) = @$ctx{qw(entity result)};
  my $op = ($ctx->{op} || {})->{name} // '';
  return $state if ('create' ne $op && 'load' ne $op)
    || defined((($ctx->{point} || {})->{select} || {})->{'$action'});
  my ($name, $field) = _key_of($entity);
  my $key = Voxgig::Struct::ismap($result->{resdata}) ? $result->{resdata}{$field} : undef;
  my $of = _scalar($key) ? _text($key) : undef;
  my @args = map { ProjectNameUtilities::call_args($ctx, $_) } qw(query header cookie);
  my $own = lc ProjectNameBinarySession::key_header($ctx);
  my %keys = map { $_->[0] => 1 } grep { $own eq lc $_->[1] } @args;
  my $params = ($ctx->{spec} || {})->{params} || {};
  my $given = _present(map { @$_ } grep { !$keys{ $_->[0] } }
    (map { [$_, $params->{$_}] } keys %$params), (map { [@$_[0, 2]] } @args));
  if ('create' eq $op) {
    # A match from before this create would name another record.
    $entity->{_match} = { %{ $entity->{_match} }, $name => $key }
      if defined $of && ProjectNameHelpers::given(($entity->{_match} || {})->{$name});
    my $body = $ctx->{reqdata} || {};
    my @names = grep { !$keys{$_} && ProjectNameHelpers::given($body->{$_}) }
      map { @{ $_->{args} || [] } } _operations($entity);
    return { of => $of, given => $given, sent => { map { $_ => $body->{$_} } @names } };
  }
  return { of => $of, given => $given } if defined $of && defined $state->{of} && $of ne $state->{of};
  @$state{qw(of given)} = ($state->{of} // $of, { %{ $state->{given} || {} }, %$given });
  return $state;
}

# The count of an upload is that of one record: an entity that stands for another
# begins afresh.
sub state_of {
  my ($entity, $state) = @_;
  my $key = record_key($entity);
  my $of = defined $key ? _text($key) : undef;
  return { of => $of } if defined $of && defined $state->{of} && $of ne $state->{of};
  $state->{of} //= $of;
  return $state;
}

# What another client needs to go on: all that the operations take from this entity.
sub token {
  my ($entity, $state) = @_;
  my @ops = _operations($entity);
  my $key = record_key($entity);
  my %match = (
    (map { my $op = $_; map { $_ => scalar arg_of($entity, $state, $op, $_) } @{ $op->{args} || [] } } @ops),
    (map { $_ => scalar record_value($entity, $_) } record_paths(@ops)),
    _key_name($entity) => $key,
    %{ $entity->match_get || {} },
  );
  my $total = (session_of($entity)->{size} || {})->{total};
  my %held = (
    size => $state->{size} // (defined $total ? counted(record_value($entity, $total)) : undef),
    sha256 => $state->{sha256},
    part => $state->{part} // fixed_part($entity),
    parts => defined $state->{parts} ? Voxgig::Struct::clone($state->{parts}) : undef,
  );
  return { key => $key, token => { match => _present(%match), offset => 0 + ($state->{offset} // 0),
    map { $_ => $held{$_} } grep { defined $held{$_} } keys %held } };
}

# The entity that a token stands for. Its match takes what found the upload alone, so
# that a value of the record fills no argument that happens to have its name.
sub resume {
  my ($entity, $given, $invalid) = @_;
  my @told = @$given{qw(offset size sha256 part parts)};
  my ($offset, $size, $sha256, $part, $parts) = map { _first($_) } @told;
  my $listed = (session_of($entity)->{complete} || {})->{list};
  die $invalid->('holds a size of its parts that is no whole number above 0')
    if defined $part && !(Voxgig::Struct::_is_number_sv($part) && ProjectNameBinarySession::whole($part, 1));
  die $invalid->('holds an offset that no part ends at')
    if defined $part ? 0 != $offset % $part && $offset != ($size // -1) : 0 < $offset;
  my $sent = defined $part ? POSIX::ceil($offset / $part) : 0;
  die $invalid->('holds parts that are no list of what each was answered')
    if defined $parts && (!Voxgig::Struct::islist($parts) || grep { !ProjectNameHelpers::given($_) } @$parts);
  die $invalid->('holds another number of parts than its offset says')
    if defined $parts ? $sent != @$parts && !(defined $part && 0 == ($size // -1) && 1 == @$parts)
      : 0 < $sent && defined $listed;

  my $name = _key_name($entity);
  my @ops = _operations($entity);
  my %recorded = map { $_ => 1 } record_paths(@ops),
    map { my $op = $_; grep { !_args_named($entity, $op, $_) } @{ $op->{args} || [] } } @ops;
  my $match = $given->{match};
  my $next = $entity->make;
  $next->data_set({ %$match });
  $next->match_set({ map { $_ => $match->{$_} } grep { $name eq $_ || !$recorded{$_} } keys %$match });
  my $state = { offset => 0 + $offset, size => counted($size), sha256 => $sha256, part => counted($part),
    (defined $parts ? (parts => Voxgig::Struct::clone($parts)) : ()), resumed => 1 };
  return { next => $next, key => record_key($next), state => state_of($next, $state) };
}


# An entity whose upload goes in parts: each append is one part, run as an
# operation of its own, and the last is followed by the operation that
# completes the file.
package ProjectNameBinaryPartsWay;

our @ISA = ('ProjectNameBinarySessionWay');

my $HEARD = $ProjectNameControl::HEARD;
my $MAX_BUFFER = 16777216;
# The refusals of a completion that no list of parts explains.
my %UNEXPLAINED = map { $_ => 1 } 401, 403, 404, 410;
my %WRITES = map { $_ => 1 } qw(create update patch);

# (HashRef $to) with feature, entity, state, source, transfer and ctrl
sub new {
  my ($class, $to) = @_;
  my $ctx = $to->{entity}{_entctx};
  return ProjectNameBinarySessionWay::new($class, {
    %$to, ctx => $ctx, call_name => 'send()', signals => 1,
    session => ProjectNameBinaryParts::session_of($to->{entity}),
    buffer => ProjectNameUtilities::numeric_option(
      ProjectNameOption::option($ctx, $ProjectNameOption::OPTION{'limit.buffer'}), $MAX_BUFFER),
    size => 0,
    # The session's record as a load told it, for what the entity does not hold.
    record => undef,
    ready => 0,
    # The hashes of the whole file, once the first append has begun them.
    sums => undef,
    heard => {}, failures => 0, emptied => 0, last => undef,
    # The parts that the API does not hold, and those of them that are still to go again.
    lacked => [], owed => [],
  });
}

# How far the SDK itself has counted: no request asks the API for it.
sub offset {
  my ($self) = @_;
  my ($entity, $state, $session) = @$self{qw(entity state session)};
  my $size = $session->{size} || {};
  unless ($self->{ready}) {
    $self->_plugins;
    my ($part, $complete) = @$session{qw(part complete)};
    my @paths = (ProjectNameBinaryParts::record_paths(grep { defined } $part, $complete),
      (defined ProjectNameBinaryParts::begun($state) ? () : $size->{part}),
      (defined($self->{source}->size // $state->{size}) ? () : $size->{total}));
    $self->_reach(grep { ProjectNameBinaryParts::path($_) } @paths);
    $self->{ready} = 1;
  }
  my $total = defined $size->{total}
    ? ProjectNameBinaryParts::record_value($entity, $size->{total}, $self->{record}) : undef;
  return { offset => $state->{offset} // 0, size => scalar ProjectNameBinaryParts::counted($total), own => 1 };
}

# The size of each part but the last: the token's, the one that the API fixes, or
# one that its limits allow.
sub cut {
  my ($self, $size, $chunk) = @_;
  my ($ctx, $state, $buffer) = @$self{qw(ctx state buffer)};
  my $part = ProjectNameBinaryParts::begun($state)
    // ProjectNameBinaryParts::fixed_part($self->{entity}, $self->{record}) // $self->_chosen($size, $chunk);
  die $ctx->make_error('binary_source_refused', 'A stream is sent in parts that '
    . "$ProjectNameOption::OPTION{'limit.buffer'}{path} ($buffer bytes) can hold, and each of this upload has "
    . "$part: raise it, or give a source that can be read again (bytes or a file).")
    if $buffer < List::Util::min($part, $size - ($state->{offset} // 0)) && !$self->{source}->replayable;
  die $ctx->make_error('binary_source_refused', 'This upload states the range of each part, and an empty file '
    . 'has none.') if 0 == $size && grep { /\{range\}/ } $self->_stated;
  $self->{size} = $size;
  return $state->{part} = $part;
}

sub append {
  my ($self, $cursor, $offset, $length, $final) = @_;
  $self->{heard} = {};
  my $done = eval {
    $self->_sum($cursor, $offset);
    if (0 < $length || (0 == $self->{size} && !$self->{emptied} && !@{ $self->{state}{parts} || [] })) {
      $self->_send($cursor, $offset / $self->{state}{part});
    }
    elsif (!$cursor->again($offset)) {
      $cursor->hold($self->{ctx}, $offset, 0);
    }
    $self->_finish($cursor) if $final;
    1;
  };
  return $done ? { offset => $offset + $length, complete => $final ? 1 : 0 } : $self->_failed($@);
}

# A failure that another request can mend goes to the loop, as does a session that
# is gone. Any other ends the call, and the token stays as good as it was.
sub _failed {
  my ($self, $err) = @_;
  my $status = ProjectNameBinarySession::status_of($err);
  my $gone = (404 == $status || 410 == $status)
    && 0 != index(ProjectNameBinarySession::code_of($err), 'binary_link_');
  die $err unless $self->{heard}{sent} && ($gone || ProjectNameBinaryParts::passing($err));
  $self->{failures}++;
  return { err => $err, after => ($self->{heard}{headers} || {})->{'retry-after'} };
}

# What the model says of one part, to its own operation and to the completion.
sub _stated {
  my ($self) = @_;
  my ($part, $complete) = @{ $self->{session} }{qw(part complete)};
  my @stated = ($part->{fields}, ($complete || {})->{item});
  return map { ProjectNameBinaryParts::texts_of($_) } @stated;
}

# What it says of the whole file, to the completion.
sub _summed {
  my ($self) = @_;
  return ProjectNameBinaryParts::hashes_in(
    ProjectNameBinaryParts::texts_of(($self->{session}{complete} || {})->{fields}));
}

sub _plugins {
  my ($self) = @_;
  my ($feature, $ctx) = @$self{qw(feature ctx)};
  $feature->_plugin($ctx, 'digest', 'An upload in parts that states a hash')
    if $self->_summed || ProjectNameBinaryParts::hashes_in($self->_stated);
  $feature->_plugin($ctx, 'indirect', 'An upload whose parts go to a link')
    if 'link' eq $self->{session}{part}{bytes}{kind};
  return;
}

# Loads the session once where the entity lacks one of these values.
sub _reach {
  my ($self, @paths) = @_;
  my $entity = $self->{entity};
  return unless ProjectNameHelpers::is_true($self->{session}{loads})
    && grep { !defined ProjectNameBinaryParts::record_value($entity, $_) } @paths;
  my $load = { op => 'load' };
  $load->{args} = [map { $_->{name} } ProjectNameBinaryParts::args_of($entity, $load)];
  $self->{record} = $self->_ask('load', $self->_args($load))->{_data};
  return;
}

sub _chosen {
  my ($self, $size, $chunk) = @_;
  my $limits = $self->{session}{size} || {};
  my ($count, $multiple) = ($limits->{count}, $limits->{multiple} // 1);
  my $max = $limits->{max} // $ProjectNameUtilities::MAX_SAFE;
  my $least = List::Util::max($limits->{min} // 1, defined $count ? $size / $count : 0, 1);
  $least = $multiple * POSIX::ceil($least / $multiple);
  my $most = $multiple * POSIX::floor($max / $multiple);
  return List::Util::min($most, List::Util::max($least, $chunk - $chunk % $multiple)) if $least <= $most;
  return List::Util::max($size, 1) if $size <= $max;
  my @stated = map { $_->[1] . $limits->{ $_->[0] } . $_->[2] } grep { defined $limits->{ $_->[0] } }
    ['min', 'at least ', ' bytes'], ['max', 'at most ', ' bytes'], ['multiple', 'a multiple of ', ' bytes'],
    ['count', 'at most ', ' of them'];
  die $self->{ctx}->make_error('binary_source_refused', "No size of a part suits a file of $size bytes here: "
    . 'this upload takes parts of ' . join(', ', @stated) . '.');
}

sub _checksums {
  my ($self, @names) = @_;
  my $digest = $self->{feature}{plugins}{digest};
  return { map { $_ => $digest->{checksum}->($_) } @names };
}

# Begins the hashes of the whole file, of which another call can have sent the first parts.
sub _sum {
  my ($self, $cursor, $offset) = @_;
  return if $self->{sums};
  $self->{sums} = $self->_checksums($self->_summed);
  $cursor->{taps} = [values %{ $self->{sums} }];
  return unless @{ $cursor->{taps} } && 0 < $offset;
  my $reader = $cursor->read($self->{ctx}, 0, $offset);
  1 while defined $reader->();
  return;
}

# Sends one part, from memory where it fits there. What it counts as it lands is
# set at once, so that a token taken at any time is whole.
sub _send {
  my ($self, $cursor, $index) = @_;
  my ($ctx, $state, $source, $transfer) = @$self{qw(ctx state source transfer)};
  my ($part, $complete) = @{ $self->{session} }{qw(part complete)};
  my $offset = $index * $state->{part};
  my $size = List::Util::min($state->{part}, $self->{size} - $offset);
  my $end = $offset + $size;
  $self->{heard} = {};
  my $bytes = $size <= $self->{buffer} ? ProjectNameBinarySource->new($cursor->hold($ctx, $offset, $size),
    { name => scalar $source->name, type => scalar $source->type }) : $cursor->slice($offset, $size);
  my $sums = $self->_checksums(ProjectNameBinaryParts::hashes_in($self->_stated));
  if (%$sums) {
    my $reader = $bytes->open($ctx);
    while (defined(my $chunk = $reader->())) {
      $_->{update}->($chunk) for values %$sums;
    }
  }
  my $number = ($part->{first} // 1) + $index;
  my $values = { number => $number, offset => $offset, size => $size, sums => $sums,
    range => "bytes $offset-" . ($end - 1) . "/$self->{size}" };
  @$transfer{qw(part count total attempt)} = ($number, $state->{offset} // 0, $self->{size},
    1 + $self->{failures});
  $transfer->{tick}->(1);

  my $told = $self->_ask('part', $self->_args($part, $values), { bytes => $bytes, index => $index });
  my $entry = defined(($complete || {})->{list}) ? $self->_entry($values) : undef;
  if (($state->{offset} // 0) < $end) {
    my $sha256 = $cursor->settled($ctx, $end);
    @$state{qw(offset sha256)} = ($end, $sha256);
  }
  $state->{parts}[$index] = $entry if defined $entry;
  delete $transfer->{part};
  $self->{last} = $told;
  $self->{emptied} = 0 == $self->{size} ? 1 : 0;
  return;
}

# What the completion will list of the part that has just been answered.
sub _entry {
  my ($self, $values) = @_;
  my ($ctx, $item) = ($self->{ctx}, $self->{session}{complete}{item});
  my ($record, $headers) = @{ $self->{heard} }{qw(record headers)};
  my $lacks = sub {
    return ProjectNameBinarySession::conflict($ctx, "answered part $values->{number} without $_[0], which "
      . 'the completion lists');
  };
  my $at = sub {
    my ($path) = @_;
    my $value = $path =~ $BRACES ? ProjectNameBinaryParts::filled($path, $values)
      : ProjectNameBinarySession::value_at($path, $record, $headers);
    return ProjectNameHelpers::given($value) ? $value : die $lacks->("its $path");
  };
  return ref $item ? { map { $_ => $at->($item->{$_}) } keys %$item } : $at->($item) if defined $item;
  die $lacks->('a record') unless ProjectNameHelpers::given($record);
  return ProjectNameBinaryParts::unlinked($self->{entity}, $self->{session}{part}, $record);
}

# What an operation is given: what found the upload, then what the model names.
sub _args {
  my ($self, $op, $values) = @_;
  my ($entity, $state, $record) = @$self{qw(entity state record)};
  my %text = map { $_ => 1 } @{ $op->{text} || [] };
  my $fields = $op->{fields} || {};
  my %given = map { $_ => scalar ProjectNameBinaryParts::arg_of($entity, $state, $op, $_) } @{ $op->{args} || [] };
  for my $name (keys %$fields) {
    my $value = $values && $fields->{$name} =~ $BRACES
      ? ProjectNameBinaryParts::filled($fields->{$name}, $values)
      : ProjectNameBinaryParts::record_value($entity, $fields->{$name}, $record);
    next unless ProjectNameHelpers::given($value);
    $given{$name} = $text{$name} ? ProjectNameHelpers::wire_text($value) : $value;
  }
  return { map { $_ => $given{$_} } grep { ProjectNameHelpers::given($given{$_}) } keys %given };
}

# Runs an operation of the upload on an instance of its own, which the caller's
# entity learns nothing from, and hears what it was answered.
# (Str $role, HashRef $args, HashRef|undef $sent, HashRef|undef $control)
#   -> Entity, or ArrayRef of them
sub _ask {
  my ($self, $role, $args, $sent, $control) = @_;
  my ($feature, $entity, $session) = @$self{qw(feature entity session)};
  my $op = $session->{$role} || { op => $role };
  my ($name, $accessor) = @$op{qw(op accessor)};
  my $told = defined $op->{entity} ? $entity->{_client}->$accessor()
    : ProjectNameBinarySession::copy_of($entity);
  my $select = defined $op->{action} ? { '$action' => $op->{action} } : {};
  $control ||= $self->_control;
  $self->{heard} = $control->{$HEARD};
  $self->{heard}{of} = { entity => $entity->get_name, key => scalar ProjectNameBinaryParts::record_key($entity),
    role => $role, index => ($sent || {})->{index}, count => $self->_count };
  unless ($sent) {
    my $answer = $told->$name({ %$args, %$select }, $control);
    return ref $answer eq 'ARRAY' ? $answer : $told;
  }
  my ($bytes, $to) = ($sent->{bytes}, $session->{part}{bytes});
  my $transfer = $feature->_session_transfer;
  $transfer->{total} = $bytes->size;
  if ('link' eq $to->{kind}) {
    my $filed = { op => $WRITES{$name} ? $name : 'update', action => $op->{action} // '' };
    $feature->{plugins}{indirect}{write}->($feature, { entity => $told, slot => $to->{slot}, op => $name,
      select => $select, direction => 'write', filed => $filed, parts => 1 }, $bytes, { args => $args },
      $control, $transfer);
    return $told;
  }
  my $field = 'raw' eq $to->{kind} ? $ProjectNameUtilities::RAW_BODY : $to->{field};
  $told->$name({ %$args, %$select, $field => $bytes }, { %$control, transfer => $transfer });
  return $told;
}

# How many parts the file has. An empty one is a part.
sub _count {
  my ($self) = @_;
  my $part = $self->{state}{part};
  return defined $part ? List::Util::max(1, POSIX::ceil($self->{size} / $part)) : 1;
}

sub _control {
  my ($self) = @_;
  my ($ctx, $ctrl) = @$self{qw(ctx ctrl)};
  my $passed = ProjectNameBinarySession::inner_ctrl($ctx, $ctrl);
  delete $passed->{paging};
  $passed->{explain} = $ctrl->{explain} if ref $ctrl eq 'HASH' && defined $ctrl->{explain};
  @$passed{'throw', $HEARD} = (1, {});
  return $passed;
}

# The end of the upload: its completion where it has one, else its last part.
sub _finish {
  my ($self, $cursor) = @_;
  my ($entity, $state) = @$self{qw(entity state)};
  my ($part, $complete) = @{ $self->{session} }{qw(part complete)};
  my $told = $complete ? undef : $self->{last};
  while ($complete && !$told) {
    while (@{ $self->{owed} }) {
      $self->_send($cursor, $self->{owed}[0]);
      shift @{ $self->{owed} };
    }
    $told = eval { $self->_completed($complete) };
    $self->_lack($cursor, $@) unless $told;
  }
  return $state->{answer} = $told if $complete && defined $complete->{entity};
  if ($told && !defined(($complete || $part)->{entity})) {
    my $name = ProjectNameBinaryParts::_key_name($entity);
    my $key = ProjectNameBinaryParts::record_key($entity);
    $entity->{_match} = { %{ $entity->{_match} || {} }, (defined $key ? ($name => $key) : ()) };
    $entity->{_data} = $told->{_data};
  }
  $state->{answer} = $entity;
  # The entity holds its state: one that held the entity too would keep both for good.
  Scalar::Util::weaken($state->{answer});
  return;
}

# An API that still puts the parts together says when to ask again.
sub _completed {
  my ($self, $complete) = @_;
  my ($ctx, $feature, $state, $ctrl) = @$self{qw(ctx feature state ctrl)};
  my $options = $feature->{options}{session};
  my $attempts = ProjectNameUtilities::numeric_option(ref $options eq 'HASH' ? $options->{attempts} : undef,
    $ProjectNameBinarySession::ATTEMPTS, 1);
  my $args = $self->_args($complete, { size => $self->{size}, sums => $self->{sums} });
  $args->{ $complete->{list} } = $state->{parts} || [] if defined $complete->{list};
  for (my $asked = 1; ; $asked++) {
    my $told = $self->_ask('complete', $args);
    my ($status, $headers) = @{ $self->{heard} }{qw(status headers)};
    my $wait = 202 == ($status // -1) ? ProjectNameUtilities::retry_after_ms(
      ($headers || {})->{'retry-after'} // '', ProjectNameHelpers::now_ms()) : undef;
    return $told unless defined $wait;
    if ($attempts <= $asked) {
      my $err = ProjectNameBinarySession::conflict($ctx, 'holds every part, and the API still works on them: '
        . 'send again later, with the token, to ask it once more');
      $err->{status} = $status;
      die $err;
    }
    eval { $feature->_pause($ctx, $wait, ref $ctrl eq 'HASH' ? $ctrl->{signal} : undef); 1 };
  }
}

# A completion that was refused goes again after the parts that the API's own list
# lacks. Without one, or where it lacks none, the refusal stands.
sub _lack {
  my ($self, $cursor, $refusal) = @_;
  my ($state, $heard) = @$self{qw(state heard)};
  my ($part, $held, $complete) = @{ $self->{session} }{qw(part held complete)};
  my $status = ProjectNameBinarySession::status_of($refusal);
  die $refusal if $status < 400 || 500 <= $status || ProjectNameBinaryParts::passing($refusal)
    || $UNEXPLAINED{$status};
  die $self->_incomplete($refusal, 'also after they were sent again') if @{ $self->{lacked} };
  die $refusal unless $held;
  my $records = eval { $self->_listed($held) };
  my $err = $@;
  die $err if !$records && $self->{heard}{sent} && ProjectNameBinaryParts::passing($err);
  $self->{heard} = $heard;
  die $refusal unless $records;
  my $first = $part->{first} // 1;
  my @lacked = grep {
    my $entry = defined $complete->{list} ? $state->{parts}[$_] : $first + $_;
    !grep { ProjectNameBinaryParts::lists($_, $entry) } @$records;
  } 0 .. $self->_count - 1;
  die $refusal unless @lacked;
  $self->{lacked} = [map { $first + $_ } @lacked];
  die $self->_incomplete($refusal, 'and the source, a stream, cannot give them again')
    if grep { !$cursor->again($_ * $state->{part}) } @lacked;
  $self->{owed} = \@lacked;
  return;
}

# The API's own list of the parts. Each page holds one at least, which bounds how
# many are asked for. A map as `paging` takes what the answer says of the next page.
sub _listed {
  my ($self, $held) = @_;
  my ($control, $args) = ($self->_control, $self->_args($held));
  $control->{paging} = {};
  my @records;
  for (1 .. $self->_count) {
    my $page = $self->_ask('held', $args, undef, $control);
    push @records, map { $_->data_get } ref $page eq 'ARRAY' ? @$page : $page;
    last unless ProjectNameHelpers::is_true($control->{paging}{hasMore});
  }
  return \@records;
}

sub _incomplete {
  my ($self, $refusal, $why) = @_;
  my $status = $refusal->status;
  my $err = $self->{ctx}->make_error('binary_parts_incomplete', 'The API does not hold these parts of the '
    . 'upload: ' . join(', ', @{ $self->{lacked} }) . ". It refused to complete it (HTTP $status), $why.");
  $err->{status} = $status;
  $err->cause($refusal);
  return $err;
}


package ProjectNameFeaturePlugins;

sub binarySessionParts {
  return {
    name => 'session-parts',
    dialect => 'parts',
    way => sub { ProjectNameBinaryPartsWay->new(@_) },
    found => \&ProjectNameBinaryParts::found,
    counted => \&ProjectNameBinaryParts::state_of,
    token => \&ProjectNameBinaryParts::token,
    resume => \&ProjectNameBinaryParts::resume,
    far => ProjectNameBinaryPartsFar::far(),
  };
}

1;
