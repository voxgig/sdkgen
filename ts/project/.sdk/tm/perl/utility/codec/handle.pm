# ProjectName SDK body codec: handle

use strict;
use warnings;

use File::Basename ();
use Cwd ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../media.pm"));

# An entity's named bytes. Each call is one run of the entity's own
# operation on the slot's point. In core only whole, in-memory bodies move;
# with the binary feature active, every call is the feature's, given
# `{ entity, slot, op, select, direction }`. A slot, as the entity component
# derived it from the model, is the action whose points move its bytes ('' for
# the entity's own) and the operations that read and write them:
# `{ action, read?, write?, omit? }`. A read that is no load sends the entity's
# match as its data, less the names in `omit`.
package ProjectNameBinaryHandle;

sub new {
  my ($class, $entity, $slots, $slot) = @_;
  $slot = defined $slot ? "$slot" : '';
  return bless {
    entity => $entity,
    slot => $slot,
    def => (exists $slots->{$slot} ? $slots->{$slot} : undef),
  }, $class;
}

sub name { $_[0]->{slot} }

# The whole body, or one range of it, within maxBuffer.
sub bytes {
  my ($self, $opts, $ctrl) = @_;
  my $call = $self->_call('read', $opts);
  my $feature = $self->_feature;
  return $feature->bytes($call, $opts, $ctrl) if $feature;
  die $self->_inactive('read a range') if ref $opts eq 'HASH' && defined $opts->{range};
  my $transfer = { slot => $self->{slot}, direction => 'read' };
  my $op = $call->{op};
  $self->{entity}->$op($call->{select}, { %{ $ctrl || {} }, transfer => $transfer });
  return defined $transfer->{bytes} ? $transfer->{bytes} : '';
}

# Sends a source as the slot's body; answers the entity.
sub put {
  my ($self, $source, $opts, $ctrl) = @_;
  my $call = $self->_call('write');
  my $feature = $self->_feature;
  return $feature->put($call, $source, $opts, $ctrl) if $feature;
  my $transfer = { slot => $self->{slot}, direction => 'write' };
  my $op = $call->{op};
  $self->{entity}->$op({ %{ $call->{select} }, $ProjectNameUtilities::RAW_BODY => $source },
    { %{ $ctrl || {} }, transfer => $transfer });
  return $self->{entity};
}

# The body as it arrives, at constant memory: a coderef answering the next
# chunk, undef at the end.
sub stream {
  my ($self, $opts, $ctrl) = @_;
  return $self->_feature('stream')->stream($self->_call('read', $opts), $opts, $ctrl);
}

sub open {
  my ($self, $opts, $ctrl) = @_;
  return $self->_feature('open')->stream($self->_call('read', $opts), $opts, $ctrl);
}

# The body copied into a filehandle or a callback; answers the entity.
sub pipe {
  my ($self, $sink, $opts, $ctrl) = @_;
  return $self->_feature('pipe')->pipe($self->_call('read', $opts), $sink, $opts, $ctrl);
}

# The body written to the caller's path; answers the entity.
sub save {
  my ($self, $path, $opts, $ctrl) = @_;
  return $self->_feature('save')->save($self->_call('read', $opts), $path, $opts, $ctrl);
}

# Under the server's name, once made safe; answers the entity.
sub saveInto {
  my ($self, $dir, $opts, $ctrl) = @_;
  return $self->_feature('saveInto')->saveInto($self->_call('read', $opts), $dir, $opts, $ctrl);
}

# What the server said of the last completed transfer of this slot.
sub info {
  my ($self) = @_;
  $self->_known;
  my $feature = $self->_feature;
  return $feature ? $feature->info($self->{entity}, $self->{slot}) : undef;
}

# The resume token of this slot's last download kept partial, if any.
sub token {
  my ($self) = @_;
  $self->_known;
  my $feature = $self->_feature;
  return $feature ? $feature->token($self->{entity}, $self->{slot}) : undef;
}

sub _feature {
  my ($self, $what) = @_;
  my $client = $self->{entity}{_client};
  my $feature = ref $client ? $client->{_binary} : undef;
  die $self->_inactive($what) if !$feature && defined $what;
  return $feature;
}

sub _call {
  my ($self, $way, $opts) = @_;
  my $def = $self->_direction($way);
  my $op = $def->{$way};
  my $select = {};
  if ('read' eq $way && 'load' ne $op) {
    my %given = 'HASH' eq ref $opts ? %$opts : ();
    $self->_whole($op, \%given);
    $select = $self->_data($op, $def->{omit} || [], $given{args});
  }
  $select->{'$action'} = $def->{action} if '' ne $def->{action};
  return {
    entity => $self->{entity},
    slot => $self->{slot},
    op => $op,
    select => $select,
    direction => $way,
  };
}

# The data of a read that sends some: the entity's match as it holds it, its
# files among them, and over it what this one call adds.
sub _data {
  my ($self, $op, $omit, $args) = @_;
  my $added = defined $args ? ProjectNameUtilities::record($args) : {};
  die $self->_error('request_args_invalid', 'The args option holds names with their values: '
    . "the fields that the operation \"$op\" takes.") unless Voxgig::Struct::ismap($added);
  my $held = $self->{entity}{_match};
  my %left = map { ($_ => 1) } @$omit;
  my $data = Voxgig::Struct::jm(map { ($_ => $held->{$_}) } grep { !$left{$_} } keys %$held);
  $data->{$_} = $added->{$_} for keys %$added;
  delete $data->{'$action'};
  return $data;
}

# Only a GET answers part of a file: any other read is asked for all of it.
sub _whole {
  my ($self, $op, $given) = @_;
  my $what = defined $given->{range} ? 'range' : defined $given->{resume} ? 'resume token'
    : ProjectNameHelpers::is_true($given->{keepPartial}) ? 'keepPartial' : undef;
  return unless defined $what;
  die $self->_error('range' eq $what ? 'binary_range_invalid' : 'binary_resume_invalid',
    "The binary slot \"$self->{slot}\" of entity \"" . $self->{entity}->get_name . "\" takes no "
    . "$what: its operation \"$op\" reads the file in one piece.");
}

sub _known {
  my ($self) = @_;
  die $self->_error('binary_slot_unknown', "Entity \"" . $self->{entity}->get_name
    . "\" has no binary slot \"$self->{slot}\".") unless defined $self->{def};
  return;
}

sub _direction {
  my ($self, $way) = @_;
  my $def = $self->{def};
  my $name = $self->{entity}->get_name;
  die $self->_error('binary_slot_unknown',
    "Entity \"$name\" has no binary slot \"$self->{slot}\".") unless defined $def;
  die $self->_error('binary_slot_direction', "The binary slot \"$self->{slot}\" of entity \""
    . $name . '" cannot be ' . ('read' eq $way ? 'read' : 'written') . '.')
    unless defined $def->{$way};
  return $def;
}

sub _inactive {
  my ($self, $what) = @_;
  return $self->_error('binary_feature_inactive', "The binary slot \"$self->{slot}\" of entity \""
    . $self->{entity}->get_name . "\" cannot $what without the binary feature; in core it "
    . 'answers bytes() and put().');
}

sub _error {
  my ($self, $code, $msg) = @_;
  return $self->{entity}{_entctx}->make_error($code, $msg);
}

1;
