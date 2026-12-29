# ProjectName SDK utility: done

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use Scalar::Util ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));

package ProjectNameUtilities;

our %REGISTRY;

# (ProjectNameContext $ctx) -> Any
$REGISTRY{done} = sub {
  my ($ctx) = @_;
  $REGISTRY{clean_explain}->($ctx);
  if ($ctx->{result} && $ctx->{result}{ok}) {
    return $ctx->{result}{resdata};
  }
  # On error, make_error dies with the exception (or, when throw_err is
  # disabled, returns the bare result data). Propagate its value.
  return $ctx->{utility}{make_error}->($ctx, undef);
};

# The caller's own hash is the explain record (the control is built from it,
# and a stream copies only its ctrl), so the cleaned copy is written back
# INTO it: assigning a fresh hash would leave the caller holding the raw one.
# (ProjectNameContext $ctx) -> undef
$REGISTRY{clean_explain} = sub {
  my ($ctx) = @_;
  my $explain = $ctx->{ctrl}{explain};
  return unless Voxgig::Struct::ismap($explain);
  my $cleaned = $ctx->{utility}{clean}->($ctx, $explain);
  if (Voxgig::Struct::ismap($cleaned)
    && Scalar::Util::refaddr($cleaned) != Scalar::Util::refaddr($explain)) {
    my $live = $explain->{fetchdef};
    if (Voxgig::Struct::ismap($live) && Voxgig::Struct::ismap($cleaned->{fetchdef})) {
      $cleaned->{fetchdef} = _sent_fetchdef($cleaned->{fetchdef}, $live);
    }
    %$explain = %$cleaned;
  }
  # A copy: with clean off, explain.result is the live result make_error reads,
  # and its data are the entity's own.
  my $er = $explain->{result};
  if (Voxgig::Struct::ismap($er)) {
    my %pruned = %$er;
    delete $pruned{err};
    if ($ctx->{result} && Scalar::Util::refaddr($er) == Scalar::Util::refaddr($ctx->{result})) {
      $pruned{$_} = Voxgig::Struct::clone($pruned{$_}) for qw(body resdata);
    }
    $explain->{result} = \%pruned;
  }
  return;
};

# The body is serialised here, where clean cannot mask a field by its name,
# so only its size is kept; explain.spec.body holds the payload. A record
# cleaned before has no body left, and keeps the size it was given.
sub _sent_fetchdef {
  my ($cleaned, $live) = @_;
  my %fetchdef = map { exists $cleaned->{$_} ? ($_ => $cleaned->{$_}) : () } qw(url method headers);
  my $body = $live->{body};
  if (defined $body && !ref $body) {
    $fetchdef{bodySize} = length($body);
  }
  elsif (exists $live->{bodySize}) {
    $fetchdef{bodySize} = $live->{bodySize};
  }
  return \%fetchdef;
}

1;
