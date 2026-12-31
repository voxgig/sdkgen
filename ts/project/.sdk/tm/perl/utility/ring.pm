# ProjectName SDK utility: ring

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use Scalar::Util ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));

package ProjectNameUtilities;

# A program may nest its values deeper than Perl expects calls to go.
no warnings 'recursion';

# Stands where a value holds itself, so that no later walk runs on and on. A copy
# ends there: Perl counts references, and never frees a value that holds itself.
our $LOOP = Voxgig::Struct::_make_sentinel('a circular reference');

# (Any $val) -> Bool
sub is_loop {
  my ($val) = @_;
  return ref $val && Scalar::Util::refaddr($val) == Scalar::Util::refaddr($LOOP) ? 1 : 0;
}

# The keys that lead to the first mark in a form, in the order a walk reads it.
# (Any $form, HashRef|undef $met) -> ArrayRef[Str]|undef
sub ring_at {
  my ($form, $met) = @_;
  return [] if is_loop($form);
  my $listed = 'ARRAY' eq ref $form;
  return undef if !($listed || 'HASH' eq ref $form) || ($met //= {})->{ Scalar::Util::refaddr($form) }++;
  for my $key ($listed ? 0 .. $#$form : tied %$form ? keys %$form : sort keys %$form) {
    my $at = ring_at($listed ? $form->[$key] : $form->{$key}, $met);
    return [$key, @$at] if $at;
  }
  return undef;
}

# What a reader is shown of a form, which says so where a value holds itself.
# (Any $form) -> Any
sub ended_form {
  my ($form) = @_;
  return '[circular]' if is_loop($form);
  return $form unless ring_at($form);
  return [map { ended_form($_) } @$form] if 'ARRAY' eq ref $form;
  return Voxgig::Struct::jm(map { ($_ => ended_form($form->{$_})) } keys %$form);
}

1;
