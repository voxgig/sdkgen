# ProjectName SDK binary feature: the far end of an upload in parts
#
# The API where a file goes in parts, as the mock of test mode stands for it.

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use List::Util ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../../../../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../../../../core/helpers.pm"));
require(Cwd::abs_path("$__dir/../../../../utility/param.pm"));
require(Cwd::abs_path("$__dir/../../binary_session.pm"));


package ProjectNameBinaryPartsFar;

# How large the parts are of an upload whose create says nothing of it.
my $PART_SIZE = 8388608;
my $HEADER = $ProjectNameBinarySession::HEADER;

sub _upload_key {
  my ($entity, $key) = @_;
  return join "\x00", 'parts', $entity, ProjectNameHelpers::wire_text($key);
}

sub _field_of { return ($_[0]{id} || {})->{field} // 'id' }

# What the way says of its call, with what the mock has of the upload. Undef where
# that has ended, or its record is gone.
sub _upload_of {
  my ($mock, $ctx) = @_;
  my $of = $ctx->{ctrl}{heard}{of};
  my $model = $ctx->{config}{entity}{ $of->{entity} };
  my ($at, $field) = (_upload_key(@$of{qw(entity key)}), _field_of($model));
  my $key = ProjectNameHelpers::wire_text($of->{key});
  my ($record) = grep { $key eq ProjectNameHelpers::wire_text($_->{$field}) }
    values %{ $mock->{records}{ $of->{entity} } || {} };
  $mock->{uploads}{$at} = [] unless exists $mock->{uploads}{$at};
  my $parts = $mock->{uploads}{$at};
  return undef unless $record && $parts;
  return { %$of, at => $at, record => $record, session => $model->{session}, parts => $parts };
}

# The parts that have their bytes: one has none while only its link has been asked for.
sub _there {
  my ($upload) = @_;
  my ($parts, $count) = @$upload{qw(parts count)};
  return grep { $_ && defined $_->{data} } @$parts[0 .. List::Util::min($count, scalar @$parts) - 1];
}

# The paths that an operation, or an entry of a list, takes its values from.
sub _paths_in {
  my ($texts) = @_;
  return grep { defined $_ && !/\{/ } ref $texts ? values %$texts : $texts;
}

# Puts a value at each of these paths where the record has none, as the API would.
sub _fill {
  my ($record, $value, @paths) = @_;
  for my $path (grep { 0 != index $_, $HEADER } @paths) {
    Voxgig::Struct::setpath($record, $path, $value // "$record->{id}-$path")
      unless ProjectNameHelpers::given(ProjectNameHelpers::gpath($record, $path));
  }
  return;
}

# The record of another entity that an upload's own names, else the first there is.
sub _beside {
  my ($mock, $entity, $record) = @_;
  my $all = $mock->{records}{$entity} || {};
  my $named = $record->{"${entity}_id"};
  my ($key) = grep { defined $_ && $all->{$_} } $named, sort keys %$all;
  return defined $key ? $all->{$key} : undef;
}

# Answers a call of the way's. Any other is the mock's to answer, which an
# empty list leaves to it.
sub _answer {
  my ($mock, $ctx, $fetchdef, $respond) = @_;
  my $role = (($ctx->{ctrl}{heard} || {})->{of} || {})->{role};
  return _ended($mock, $ctx) unless defined $role;
  my $upload = _upload_of($mock, $ctx);
  return $respond->(404, undef, { statusText => 'Not found' }) unless $upload;
  return _part($mock, $ctx, $upload, $fetchdef, $respond) if 'part' eq $role;
  return _complete($mock, $upload, $respond) if 'complete' eq $role;
  return $respond->(200, [map { $_->{record} } _there($upload)]) if 'held' eq $role;
  return;
}

# The call with which the model gives an upload up is the caller's own.
sub _ended {
  my ($mock, $ctx) = @_;
  my $entity = $ctx->{op}{entity};
  my $model = ($ctx->{config}{entity} || {})->{$entity} || {};
  my $abort = ($model->{session} || {})->{abort};
  my $action = (($ctx->{point} || {})->{select} || {})->{'$action'};
  return if !$abort || defined $abort->{entity} || $abort->{op} ne $ctx->{op}{name}
    || ($abort->{action} // '') ne ($action // '');
  my $key = ProjectNameUtilities::param_value($ctx, $ctx->{point}, ($model->{id} || {})->{name} // 'id');
  $mock->{uploads}{ _upload_key($entity, $key) } = undef;
  return;
}

# An upload begins with its record, which has what its operations take from it.
sub _opened {
  my ($mock, $ctx, $record) = @_;
  my $model = ($ctx->{config}{entity} || {})->{ $ctx->{op}{entity} } || {};
  my $session = $model->{session} || {};
  return if $ProjectNameBinarySession::PARTS ne ($session->{dialect} // '')
    || defined((($ctx->{point} || {})->{select} || {})->{'$action'});
  delete $mock->{uploads}{ _upload_key($ctx->{op}{entity}, $record->{ _field_of($model) }) };
  my @ops = @$session{qw(part complete abort held)};
  _fill($record, undef, map { _paths_in(($_ || {})->{fields}) } @ops);
  my ($part, $max) = @{ $session->{size} || {} }{qw(part max)};
  _fill($record, List::Util::min($max // $PART_SIZE, $PART_SIZE), $part) if ($part // '') =~ /\D/;
  return;
}

sub _part {
  my ($mock, $ctx, $upload, $fetchdef, $respond) = @_;
  my ($record, $session, $parts, $index) = @$upload{qw(record session parts index)};
  my ($part, $complete) = @$session{qw(part complete)};
  my $bytes = $part->{bytes};
  my $number = ($part->{first} // 1) + $index;
  my $told = $complete || defined $part->{entity} ? { id => "$record->{id}-$number" }
    : Voxgig::Struct::clone($record);
  _fill($told, undef, _paths_in(($complete || {})->{item}));
  $parts->[$index] = { record => { number => 0 + $number, %$told } };
  my $headers = 'link' eq $bytes->{kind} ? $mock->_linked($ctx, $told) : _keep($mock, $upload,
    ProjectNameTestFeature::_tagged(ProjectNameTestFeature::_file_sent($fetchdef, $bytes->{field})));
  return $respond->(200, $told, { headers => $headers });
}

# Takes the bytes of a part at its link. Undef where they are of no part.
sub _takes {
  my ($mock, $ctx, $sent) = @_;
  return undef unless ($ctx->{ctrl}{heard} || {})->{of};
  my $upload = _upload_of($mock, $ctx);
  return $upload ? _keep($mock, $upload, $sent) : {};
}

# The last part ends an upload that no operation completes.
sub _keep {
  my ($mock, $upload, $sent) = @_;
  my ($at, $session, $parts, $index, $count) = @$upload{qw(at session parts index count)};
  my $complete = $session->{complete};
  my $headers = { map { (lc substr($_, length $HEADER) => $sent->{etag}) }
    grep { 0 == index $_, $HEADER } _paths_in(($complete || {})->{item}) };
  $parts->[$index] = { data => $sent->{data}, record => { %{ ($parts->[$index] || {})->{record} || {} }, %$headers } };
  if (!$complete && $index + 1 == $count && $count == _there($upload)) {
    _joined($mock, $upload);
    delete $mock->{uploads}{$at};
  }
  return $headers;
}

sub _complete {
  my ($mock, $upload, $respond) = @_;
  my ($record, $count) = @$upload{qw(record count)};
  my $entity = $upload->{session}{complete}{entity};
  my $has = _there($upload);
  my $made = defined $entity ? _beside($mock, $entity, $record) : $record;
  return $respond->(400, undef, { statusText => "The upload has $has of its $count parts" }) if $has < $count;
  return $respond->(400, undef, { statusText => "The mock has no $entity for the upload to go to" }) unless $made;
  _joined($mock, $upload);
  $mock->{uploads}{ $upload->{at} } = undef;
  return $respond->(200, Voxgig::Struct::clone($made));
}

sub _joined {
  my ($mock, $upload) = @_;
  my ($entity, $record) = @$upload{qw(entity record)};
  my $slot = $upload->{session}{slot} or return;
  my $to = $slot->{entity} // $entity;
  my $made = $to eq $entity ? $record : _beside($mock, $to, $record);
  return unless $made;
  $mock->{bytes}{ $mock->_slot_key($to, $made->{id}, $slot->{action} // '') } = ProjectNameTestFeature::_tagged({
    data => join('', map { $_->{data} } _there($upload)), type => 'application/octet-stream', untyped => 1 });
  return;
}

# What the mock calls: for each request, for a record that it has made, and for a
# file that came by a link.
sub far { return { answer => \&_answer, opened => \&_opened, takes => \&_takes } }

1;
