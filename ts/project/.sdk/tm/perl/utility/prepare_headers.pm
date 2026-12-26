# ProjectName SDK utility: prepare_headers

use strict;
use warnings;

use File::Basename ();
use Cwd ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));
require(Cwd::abs_path("$__dir/param.pm"));
require(Cwd::abs_path("$__dir/media.pm"));
require(Cwd::abs_path("$__dir/clean.pm"));
require(Cwd::abs_path("$__dir/option.pm"));

package ProjectNameUtilities;

our %REGISTRY;

# (ProjectNameContext $ctx) -> HashRef
$REGISTRY{prepare_headers} = sub {
  my ($ctx) = @_;
  my $headers = ProjectNameOption::option($ctx, $ProjectNameOption::OPTION{headers});
  my $out = ProjectNameHelpers::rb_truthy($headers) ? Voxgig::Struct::clone($headers) : {};
  $out = {} unless Voxgig::Struct::ismap($out);

  # A call's own headers replace the client's of the same name, whatever its case.
  my $call = ref $ctx->{ctrl} ? $ctx->{ctrl}{headers} : undef;
  if (Voxgig::Struct::ismap($call)) {
    ProjectNameCleanSupport::add_sensitive($ctx, { 'headers' => $call });
    for my $name (sort keys %$call) {
      drop_headers($out, $name);
      my $val = $call->{$name};
      $out->{$name} = $val if defined $val && !Voxgig::Struct::is_jnull($val);
    }
  }

  $out = ProjectNameUtilities::media_headers($ctx->{point}, $out);
  # A header argument replaces a default of the same name, whatever its case.
  for my $arg (ProjectNameUtilities::call_args($ctx, 'header')) {
    my (undef, $orig, $val) = @$arg;
    next unless defined $val;
    my $wire = lc $orig;
    drop_headers($out, $wire);
    $out->{$wire} = Voxgig::Struct::stringify($val);
  }
  # A cookie argument travels in the cookie header, form serialized and
  # percent-encoded, replacing a cookie of the same name among those the
  # caller's headers already send.
  my @sent = grep { defined $_->[2] } ProjectNameUtilities::call_args($ctx, 'cookie');
  if (@sent) {
    my %names = map {
      my $arg = $_;
      map { ($_ => 1) } (Voxgig::Struct::ismap($arg->[2])
        ? (map { Voxgig::Struct::escurl($_) } @{ Voxgig::Struct::keysof($arg->[2]) }) : ($arg->[1]));
    } @sent;
    my @kept;
    for my $key (grep { lc $_ eq 'cookie' } keys %$out) {
      my $given = delete $out->{$key};
      next if !defined $given || ref $given;
      push @kept, @{ cookie_keep($given, \%names) };
    }
    for my $arg (@sent) {
      my $pair = ProjectNameUtilities::cookie_pair($arg->[1], $arg->[2]);
      push @kept, $pair if $pair ne '';
    }
    $out->{cookie} = join('; ', @kept) if @kept;
  }
  return $out;
};

# The caller's cookie pieces with the named cookies removed: a cookie is one
# ;-delimited piece, whatever its value holds.
# (Str $header, ArrayRef[Str] $names) -> ArrayRef[Str]
sub cookie_keep {
  my ($header, $names) = @_;
  my @kept;
  for my $piece (split /;/, $header) {
    (my $cookie = $piece) =~ s/^\s+|\s+$//g;
    next if $cookie eq '';
    (my $name = (split /=/, $cookie, 2)[0]) =~ s/^\s+|\s+$//g;
    push @kept, $cookie unless $names->{$name};
  }
  return \@kept;
}

# The form style of a cookie parameter: a list repeats the name, a map sends
# its own keys, and every value is percent-encoded.
# (Str $wire, Any $val) -> Str
sub cookie_pair {
  my ($wire, $val) = @_;
  my $esc = sub { Voxgig::Struct::escurl(Voxgig::Struct::stringify($_[0])) };
  my @pairs;
  if (Voxgig::Struct::islist($val)) {
    @pairs = map { $wire . '=' . $esc->($_) } @$val;
  }
  elsif (Voxgig::Struct::ismap($val)) {
    @pairs = map { Voxgig::Struct::escurl($_) . '=' . $esc->($val->{$_}) } @{ Voxgig::Struct::keysof($val) };
  }
  else {
    @pairs = ($wire . '=' . $esc->($val));
  }
  return join('; ', @pairs);
}

# (HashRef $headers, Str @names) -> ()
sub drop_headers {
  my ($headers, @names) = @_;
  return unless Voxgig::Struct::ismap($headers);
  my %drop = map { (lc $_ => 1) } @names;
  delete $headers->{$_} for grep { $drop{ lc $_ } } keys %$headers;
  return;
}

# The control of a direct call, with the headers it passes beside it over the control's own.
# (HashRef? $fetchargs) -> HashRef
sub direct_ctrl {
  my ($fetchargs) = @_;
  my %ctrl = %{ ProjectNameHelpers::to_map(ProjectNameHelpers::gp($fetchargs, 'ctrl')) || {} };
  my $own = ProjectNameHelpers::gp($fetchargs, 'headers');
  if (Voxgig::Struct::ismap($own)) {
    my %headers = %{ ProjectNameHelpers::to_map($ctrl{'headers'}) || {} };
    drop_headers(\%headers, keys %$own);
    $ctrl{'headers'} = { %headers, %$own };
  }
  return \%ctrl;
}

# The lower-case names of the headers a call passes itself.
# (ProjectNameContext $ctx) -> Str list
sub own_headers {
  my ($ctx) = @_;
  my $given = sub { defined $_[0] && !Voxgig::Struct::is_jnull($_[0]) };
  my $call = ref $ctx->{ctrl} ? $ctx->{ctrl}{headers} : undef;
  $call = {} unless Voxgig::Struct::ismap($call);
  return ((map { lc $_->[1] } grep { $given->($_->[2]) } call_args($ctx, 'header')),
    (map { lc $_ } grep { $given->($call->{$_}) } sort keys %$call));
}

# The lower-case names of the headers the schemes send a credential in.
# (ProjectNameContext $ctx, ArrayRef $schemes, Bool $lone) -> Str list
sub scheme_headers {
  my ($ctx, $schemes, $lone) = @_;
  my $asked = $lone ? ProjectNameOption::option($ctx, $ProjectNameOption::OPTION{'auth.name'}) : undef;
  my @names = map {
    my $auth = Voxgig::Struct::ismap($_->{auth}) ? $_->{auth} : {};
    'hmac' eq ($_->{kind} // '') ? (Voxgig::Struct::ismap($_->{hmac}) ? $_->{hmac}{header} : undef)
      : 'header' eq ($auth->{in} // 'header') ? ($auth->{name}, $asked) : ()
  } @$schemes;
  return map { lc $_ } grep { defined $_ && !ref $_ && '' ne $_ } @names;
}

# Beside a credential of the client's, a caller's header under a scheme's name
# stays only where the call passes it or its scheme lacks a credential.
# (ProjectNameContext $ctx, HashRef $headers, ArrayRef $own, ArrayRef $lacking) -> ()
sub drop_caller_headers {
  my ($ctx, $headers, $own, $lacking) = @_;
  my $schemes = set_schemes(ProjectNameOption::declared_set($ctx));
  my %kept = map { ($_ => 1) } @$own, scheme_headers($ctx, $lacking, 1 == @$schemes);
  drop_headers($headers, grep { !$kept{$_} }
    scheme_headers($ctx, set_schemes((config_sets($ctx))[0]), 0),
    scheme_headers($ctx, $schemes, 1 == @$schemes));
  return;
}

# A redirect to another origin drops only the headers the registry knows.
# (ProjectNameContext $ctx) -> ()
sub register_headers {
  my ($ctx) = @_;
  my $schemes = set_schemes(ProjectNameOption::declared_set($ctx));
  my %named = map { ($_ => 1) } scheme_headers($ctx, $schemes, 1 == @$schemes),
    map { scheme_headers($ctx, set_schemes($_), 0) } config_sets($ctx);
  my $headers = $ctx->{spec}{headers};
  for my $name (Voxgig::Struct::ismap($headers) ? sort keys %$headers : ()) {
    next unless $named{ lc $name } && defined $headers->{$name};
    $ctx->{utility}{clean_add}->($ctx, Voxgig::Struct::stringify($headers->{$name}));
  }
  return;
}

# (HashRef|undef $set) -> ArrayRef[HashRef]
sub set_schemes {
  my ($set) = @_;
  my $schemes = Voxgig::Struct::ismap($set) ? $set->{scheme} : undef;
  return [grep { Voxgig::Struct::ismap($_) } Voxgig::Struct::islist($schemes) ? @$schemes : ()];
}

# (ProjectNameContext $ctx) -> HashRef list
sub config_sets {
  my ($ctx) = @_;
  my $sets = Voxgig::Struct::ismap($ctx->{config}) ? $ctx->{config}{sets} : undef;
  return Voxgig::Struct::islist($sets) ? @$sets : ();
}

1;
