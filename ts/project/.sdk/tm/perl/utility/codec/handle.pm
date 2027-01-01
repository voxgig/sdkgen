# ProjectName SDK body codec: handle

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use Scalar::Util ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../binary.pm"));
require(Cwd::abs_path("$__dir/../media.pm"));

# An entity's named bytes. Each call is one run of the entity's own
# operation on the slot's point. In core only whole, in-memory bodies move;
# with the binary feature active, every call is the feature's, given
# `{ entity, slot, op, select, direction }`, and `filed`, the call that would
# move the bytes directly, where a link does.
#
# A slot, as the entity component derived it from the model, is `{ action,
# read?, write?, max?, link? }`: the action whose points move its bytes ('' for
# the entity's own), the operations that read and write them, the most bytes
# that write takes, and by direction the operation that hands out a link to
# them, `{ op, action, session? }`, with the upload sessions it can open.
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
  my $call = $self->_call('read');
  my $feature = $self->_feature;
  return $feature->bytes($call, $opts, $ctrl) if $feature;
  die $self->_inactive('read a range') if ref $opts eq 'HASH' && defined $opts->{range};
  my $transfer = { slot => $self->{slot}, direction => 'read' };
  my $op = $call->{op};
  $self->{entity}->$op($call->{select}, { %{ $ctrl || {} }, transfer => $transfer });
  return defined $transfer->{bytes} ? $transfer->{bytes} : '';
}

# Sends a source as the slot's body, or the rest of it to the upload session of
# the token given as `resume`; answers the entity.
sub put {
  my ($self, $source, $opts, $ctrl) = @_;
  my $call = ref $opts eq 'HASH' && defined $opts->{resume} ? $self->_resumed
    : $self->_call('write', $source, $opts);
  my $feature = $self->_feature;
  return $feature->put($call, $source, $opts, $ctrl) if $feature;
  my $transfer = { slot => $self->{slot}, direction => 'write' };
  my $op = $call->{op};
  $self->{entity}->$op({ %{ $call->{select} }, $ProjectNameUtilities::RAW_BODY => $source },
    { %{ $ctrl || {} }, transfer => $transfer });
  return $self->{entity};
}

# Where the slot's bytes move, for a caller that moves them itself: a
# capability, so a secret. Its url and headers, and the method, session, fields,
# file, expires and complete that the link has. The entity's record is left as
# it is.
sub link {
  my ($self, $way, $opts, $ctrl) = @_;
  my $call = $self->_linked(defined $way ? "$way" : '');
  return $self->_feature->link($call, $opts, $ctrl);
}

# The body as it arrives, at constant memory: a coderef answering the next
# chunk, undef at the end.
sub stream {
  my ($self, $opts, $ctrl) = @_;
  return $self->_feature('stream')->stream($self->_call('read'), $opts, $ctrl);
}

sub open {
  my ($self, $opts, $ctrl) = @_;
  return $self->_feature('open')->stream($self->_call('read'), $opts, $ctrl);
}

# The body copied into a filehandle or a callback; answers the entity.
sub pipe {
  my ($self, $sink, $opts, $ctrl) = @_;
  return $self->_feature('pipe')->pipe($self->_call('read'), $sink, $opts, $ctrl);
}

# The body written to the caller's path; answers the entity.
sub save {
  my ($self, $path, $opts, $ctrl) = @_;
  return $self->_feature('save')->save($self->_call('read'), $path, $opts, $ctrl);
}

# Under the server's name, once made safe; answers the entity.
sub saveInto {
  my ($self, $dir, $opts, $ctrl) = @_;
  return $self->_feature('saveInto')->saveInto($self->_call('read'), $dir, $opts, $ctrl);
}

# What the server said of the last completed transfer of this slot.
sub info {
  my ($self) = @_;
  $self->_known;
  my $feature = $self->_feature;
  return $feature ? $feature->info($self->{entity}, $self->{slot}) : undef;
}

# What resumes this slot's last partial download or session upload: a secret.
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
  if (!$feature && defined $what) {
    my $def = $self->{def};
    die $self->_unlinked('read') if $def && !defined $def->{read} && $self->_link_of('read');
    die $self->_inactive($what);
  }
  return $feature;
}

# The operation that hands out a link that way.
sub _link_of {
  my ($self, $way) = @_;
  return $self->{def}{link} ? $self->{def}{link}{$way} : undef;
}

sub _call {
  my ($self, $way, $source, $opts) = @_;
  my $def = $self->_known;
  return $self->_linked($way)
    if $self->_link_of($way) && (!defined $def->{$way} || $self->_over($source, $opts));
  die $self->_refused($way, '.') unless defined $def->{$way};
  return $self->_of($way, $def->{$way}, $def->{action});
}

sub _resumed {
  my ($self) = @_;
  my $def = $self->_known;
  my $link = $self->_link_of('write');
  die $self->_error('binary_resume_invalid', "The binary slot \"$self->{slot}\" of entity \""
    . $self->{entity}->get_name . '" is not written in an upload session, so no token resumes a '
    . 'write of it.') if (defined $def->{write} || $link) && !($link && $link->{session});
  return $self->_linked('write');
}

# More than the direct write takes, which goes by the link where this SDK can.
sub _over {
  my ($self, $source, $opts) = @_;
  my $max = $self->{def}{max};
  return 0 unless defined $max;
  my $src = ProjectNameUtilities::as_source($source);
  my $size = $src ? $src->size : undef;
  $size = $opts->{size} if !defined $size && $self->_link_of('write')->{session} && ref $opts eq 'HASH';
  return Scalar::Util::looks_like_number($size) && $max < $size && $self->_links ? 1 : 0;
}

sub _links {
  my ($self) = @_;
  my $feature = $self->_feature;
  return $feature && $feature->can('source') && $feature->source('link') ? 1 : 0;
}

# The call that gets the slot's link, filed as the one it stands for.
sub _linked {
  my ($self, $way) = @_;
  my $def = $self->_known;
  my $link = $self->_link_of($way) or die $self->_refused($way, ' by a link.');
  die $self->_unlinked($way) unless $self->_links;
  my $direct = 'read' eq $way ? 'load'
    : (grep { $_ eq $link->{op} } qw(create update patch)) ? $link->{op} : 'update';
  return { %{ $self->_of($way, $link->{op}, $link->{action}) },
    filed => { op => $def->{$way} // $direct, action => $self->{slot} } };
}

sub _of {
  my ($self, $way, $op, $action) = @_;
  return {
    entity => $self->{entity},
    slot => $self->{slot},
    op => $op,
    select => ('' eq ($action // '') ? {} : { '$action' => $action }),
    direction => $way,
  };
}

sub _known {
  my ($self) = @_;
  die $self->_error('binary_slot_unknown', "Entity \"" . $self->{entity}->get_name
    . "\" has no binary slot \"$self->{slot}\".") unless defined $self->{def};
  return $self->{def};
}

sub _refused {
  my ($self, $way, $why) = @_;
  return $self->_error('binary_slot_direction', "The binary slot \"$self->{slot}\" of entity \""
    . $self->{entity}->get_name . '" cannot be ' . ('read' eq $way ? 'read' : 'written') . $why);
}

sub _unlinked {
  my ($self, $way) = @_;
  return $self->_error('binary_feature_inactive', "The binary slot \"$self->{slot}\" of entity \""
    . $self->{entity}->get_name . '" is ' . ('read' eq $way ? 'read' : 'written') . " by a link: that "
    . "needs the binary feature's indirect plugin, which this SDK does not have active.");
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
