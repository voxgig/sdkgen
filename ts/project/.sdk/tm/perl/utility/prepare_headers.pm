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
require(Cwd::abs_path("$__dir/make_url.pm"));
require(Cwd::abs_path("$__dir/plain.pm"));

package ProjectNameUtilities;

our %REGISTRY;

# (ProjectNameContext $ctx) -> HashRef
$REGISTRY{prepare_headers} = sub {
  my ($ctx) = @_;
  my $headers = ProjectNameOption::option($ctx, $ProjectNameOption::OPTION{headers});
  my $out = ProjectNameHelpers::rb_truthy($headers) ? Voxgig::Struct::clone($headers) : {};
  $out = {} unless Voxgig::Struct::ismap($out);

  # A call's own headers replace the client's of the same name, whatever its case.
  my $call = header_map(ref $ctx->{ctrl} ? $ctx->{ctrl}{headers} : undef);
  if (defined $call) {
    $ctx->{ctrl}{headers} = $call;
    ProjectNameCleanSupport::add_sensitive($ctx, { 'headers' => $call });
    for my $name (sort keys %$call) {
      drop_headers($out, $name);
      my $val = $call->{$name};
      $out->{$name} = $val if defined $val && !Voxgig::Struct::is_jnull($val);
    }
  }

  $out = ProjectNameUtilities::media_headers($ctx->{point}, $out);
  # A header argument replaces a default of the same name, whatever its case.
  for my $arg (carried_args($ctx, 'header')) {
    my (undef, $orig, $val) = @$arg;
    my $wire = lc $orig;
    drop_headers($out, $wire);
    $out->{$wire} = header_text($wire, $val);
  }
  # A cookie argument travels in the cookie header, form serialized and
  # percent-encoded, replacing a same-named cookie the caller's headers send.
  my @sent = carried_args($ctx, 'cookie');
  if (@sent) {
    my @names = map {
      my (undef, $orig, $val) = @$_;
      is_plain_node($val) && !Voxgig::Struct::islist($val)
        ? map { ProjectNameHelpers::escurl($_) } @{ Voxgig::Struct::keysof($val) } : $orig;
    } @sent;
    set_cookies($out, sent_cookies($out, @names), grep { '' ne $_ } map { cookie_pair(@$_[1, 2]) } @sent);
  }
  # One cookie header goes out, however often the caller spells its name.
  set_cookies($out, sent_cookies($out)) if 1 < grep { 'cookie' eq lc $_ } keys %$out;
  return $out;
};

# The arguments a call gives in its headers or cookies, each with its wire name.
# One that the entity's match holds gives way to the call's own headers.
# (ProjectNameContext $ctx, Str $kind) -> [Str $name, Str $wire, Any $val] list
sub carried_args {
  my ($ctx, $kind) = @_;
  my $call = ref $ctx->{ctrl} ? $ctx->{ctrl}{headers} : undef;
  my %own = map { ($_ => 1) } cookie_names(sent_cookies($call)),
    map { placed('header', $_) } Voxgig::Struct::ismap($call) ? keys %$call : ();
  return map { [@$_[0 .. 2]] } grep {
    my (undef, $wire, $val, $held) = @$_;
    defined $val && !Voxgig::Struct::is_jnull($val) && !($held && $own{ placed($kind, $wire) });
  } ProjectNameUtilities::call_args($ctx, $kind);
}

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
  my $esc = sub { ProjectNameHelpers::escurl(ProjectNameHelpers::wire_text($_[0])) };
  my @pairs;
  if (!is_plain_node($val)) {
    @pairs = ($wire . '=' . $esc->($val));
  }
  elsif (Voxgig::Struct::islist($val)) {
    @pairs = map { $wire . '=' . $esc->($_) } @$val;
  }
  else {
    @pairs = map { ProjectNameHelpers::escurl($_) . '=' . $esc->($val->{$_}) } @{ Voxgig::Struct::keysof($val) };
  }
  return join('; ', @pairs);
}

# The cookies these headers send, however the header is spelled, less the named ones.
# (HashRef|undef $headers, Str @names) -> Str list
sub sent_cookies {
  my ($headers, @names) = @_;
  return () unless Voxgig::Struct::ismap($headers);
  my %names = map { ($_ => 1) } @names;
  return map { @{ cookie_keep($headers->{$_}, \%names) } }
    grep { 'cookie' eq lc $_ && defined $headers->{$_} && !ref $headers->{$_} } sort keys %$headers;
}

# (HashRef $headers, Str @cookies) -> ()
sub set_cookies {
  my ($headers, @cookies) = @_;
  drop_headers($headers, 'cookie');
  $headers->{cookie} = join('; ', @cookies) if @cookies;
  return;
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
    my %headers = %{ name_map($ctrl{'headers'}) || {} };
    drop_headers(\%headers, keys %$own);
    $ctrl{'headers'} = { %headers, %$own };
  }
  return \%ctrl;
}

# A name after the place it is sent in. A header's has no case; a cookie's
# and a query parameter's have one.
# (Str $where, Str $name) -> Str
sub placed {
  my ($where, $name) = @_;
  return $where . ':' . ('header' eq $where ? lc $name : $name);
}

# (Str $pair) -> (Str, Str)
sub parted {
  my ($name, $value) = map { s/^\s+|\s+$//gr } split /=/, $_[0], 2;
  return ($name // '', $value // '');
}

# (Str $text) -> Str
sub unescaped { return $_[0] =~ s/%([0-9A-Fa-f]{2})/chr hex $1/ger }

# (Any $path) -> [Str, Str] list
sub path_query {
  my ($path) = @_;
  my $query = defined $path && !ref $path ? (part_url($path))[1] : '';
  return map { my ($name, $value) = parted($_); [unescaped($name), $value] }
    grep { '' ne $_ } split /&/, $query =~ s/\A\?//r;
}

# (Str @cookies) -> Str list
sub cookie_names { return map { placed('cookie', (parted($_))[0]) } @_ }

# (HashRef|undef $headers, HashRef|undef $query, Any $path) -> Str list
sub names_in {
  my ($headers, $query, $path) = @_;
  my $given = sub {
    my ($where, $bag) = @_;
    return map { placed($where, $_) }
      grep { defined $bag->{$_} && !Voxgig::Struct::is_jnull($bag->{$_}) }
      Voxgig::Struct::ismap($bag) ? keys %$bag : ();
  };
  return (cookie_names(sent_cookies($headers)), $given->('header', $headers), $given->('query', $query),
    map { placed('query', $_->[0]) } path_query($path));
}

# The names a call passes itself: in its headers, its declared header and cookie
# arguments, the query of a direct call or of the path, and the headers that its
# link states. A query argument gives way to the client's credential: the types
# name it, so a call may pass a placeholder there.
# (ProjectNameContext $ctx) -> Str list
sub own_names {
  my ($ctx) = @_;
  my $direct = ref $ctx->{out} ? $ctx->{out}{direct} : undef;
  return ((map { placed('header', $_->[1]) } carried_args($ctx, 'header')),
    cookie_names(map { @{ cookie_keep(cookie_pair(@$_[1, 2]), {}) } } carried_args($ctx, 'cookie')),
    names_in(ref $ctx->{ctrl} ? $ctx->{ctrl}{headers} : undef, ProjectNameHelpers::gp($direct, 'query'),
      ProjectNameHelpers::gp($direct, 'path') // ProjectNameHelpers::gp($ctx->{point}, 'orig')),
    names_in(ProjectNameHelpers::gp($direct, 'headers')));
}

# (ProjectNameContext $ctx) -> Str list
sub sent_names {
  my $spec = $_[0]{spec};
  return names_in($spec->{headers}, $spec->{query}, $spec->{path});
}

# (ProjectNameContext $ctx, ArrayRef $schemes, Bool $lone) -> Str list
sub scheme_names {
  my ($ctx, $schemes, $lone) = @_;
  my $asked = $lone ? ProjectNameOption::option($ctx, $ProjectNameOption::OPTION{'auth.name'}) : undef;
  return map {
    my $signs = 'hmac' eq ($_->{kind} // '');
    my $where = $signs ? 'header' : ProjectNameHelpers::gpath($_, 'auth.in') // 'header';
    my @names = $signs ? ProjectNameHelpers::gpath($_, 'hmac.header')
      : (ProjectNameHelpers::gpath($_, 'auth.name'), $asked);
    map { placed($where, $_) } grep { defined $_ && !ref $_ && '' ne $_ } @names;
  } @$schemes;
}

# The names these sets and the client's own send a credential under.
# (ProjectNameContext $ctx, HashRef @sets) -> Str list
sub credential_names {
  my ($ctx, @sets) = @_;
  my $schemes = set_schemes(ProjectNameOption::declared_set($ctx));
  return (scheme_names($ctx, $schemes, 1 == @$schemes), map { scheme_names($ctx, set_schemes($_), 0) } @sets);
}

# Beside a credential of the client's, what the caller set under a scheme's
# name stays only where the call passes it or its scheme lacks a credential.
# Takes the rest out of the headers, and returns the query parameters that go.
# (ProjectNameContext $ctx, HashRef $headers, ArrayRef $own, ArrayRef $lacking) -> Str list
sub drop_caller {
  my ($ctx, $headers, $own, $lacking) = @_;
  my $lone = 1 == @{ set_schemes(ProjectNameOption::declared_set($ctx)) };
  my %kept = map { ($_ => 1) } @$own, scheme_names($ctx, $lacking, $lone);
  my %out = ('header' => [], 'cookie' => [], 'query' => []);
  for my $name (credential_names($ctx, (config_sets($ctx))[0])) {
    my ($where, $bare) = split /:/, $name, 2;
    push @{ $out{$where} }, $bare unless $kept{$name};
  }
  drop_headers($headers, @{ $out{header} });
  my @sent = sent_cookies($headers);
  my @cookies = sent_cookies($headers, @{ $out{cookie} });
  set_cookies($headers, @cookies) if @cookies < @sent;
  return @{ $out{query} };
}

# (ProjectNameContext $ctx, HashRef $named, Str $where, Str $name, Any @values) -> ()
sub register_named {
  my ($ctx, $named, $where, $name, @values) = @_;
  return unless $named->{ placed($where, $name) };
  $ctx->{utility}{clean_add}->($ctx, ProjectNameHelpers::wire_text($_)) for grep { defined } @values;
  return;
}

# A value the caller sends under a scheme's name is a credential: a redirect
# to another origin and a cleaned copy drop only what the registry knows. A
# parameter the call does not pass itself may yet give way to what the secrets
# feature resolves, so that feature registers those it leaves.
# (ProjectNameContext $ctx, Str @own) -> ()
sub register_caller {
  my ($ctx, @own) = @_;
  my $named = { map { ($_ => 1) } credential_names($ctx, config_sets($ctx)) };
  my $spec = $ctx->{spec};
  my ($headers, $query) = map { Voxgig::Struct::ismap($_) ? $_ : {} } $spec->{headers}, $spec->{query};
  register_named($ctx, $named, 'header', $_, $headers->{$_}) for sort keys %$headers;
  for my $cookie (sent_cookies($headers)) {
    my ($name, $value) = parted($cookie);
    register_named($ctx, $named, 'cookie', $name, $value, unescaped($value));
  }
  my %own = map { ($_ => 1) } @own;
  my $resolves = ProjectNameHelpers::is_true(ProjectNameOption::feature_option($ctx, 'secrets', 'active'));
  for my $name (sort keys %$query) {
    register_named($ctx, $named, 'query', $name, $query->{$name}) if !$resolves || $own{ placed('query', $name) };
  }
  return register_query($ctx, $spec->{path}, $spec->{params});
}

# Registers what the query of a URL or a path carries under a scheme's name.
# (ProjectNameContext $ctx, Str $url, HashRef $params) -> ()
sub register_query {
  my ($ctx, $url, $params) = @_;
  my $named = { map { ($_ => 1) } credential_names($ctx, config_sets($ctx)) };
  for my $pair (path_query($url)) {
    my ($name, $value) = @$pair;
    register_named($ctx, $named, 'query', $name,
      $value =~ /\A\{(.*)\}\z/ ? $params->{$1} : ($value, unescaped($value)));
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
