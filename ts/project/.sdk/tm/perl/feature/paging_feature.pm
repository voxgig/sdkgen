# ProjectName SDK paging feature
#
# Pagination support for list operations. On the way out (PreRequest) it
# stamps page/limit (or a cursor) into the request query; on the way back
# (PreResult) it reads the server's pagination signals - a Link rel="next"
# header, X-Page/X-Next-Page/X-Total-Count headers, or next/cursor/
# nextCursor/hasMore fields in the body (snake_case forms too) - and records
# them on result.paging and the caller's ctrl paging. A per-call ctrl paging value (page or cursor) takes
# priority. Parameter names ("pageParam", "limitParam", "cursorParam"),
# "startPage" (default 1) and page size ("limit") are configurable.

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use Scalar::Util ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));
require(Cwd::abs_path("$__dir/base_feature.pm"));
require(Cwd::abs_path("$__dir/../utility/option.pm"));

package ProjectNamePagingFeature;

our @ISA = ('ProjectNameBaseFeature');

sub new {
  my ($class) = @_;
  my $self = ProjectNameBaseFeature::new($class);
  $self->{version} = '0.0.1';
  $self->{name} = 'paging';
  # Inactive until init (feature_init only fires init when active).
  $self->{active} = 0;
  $self->{client} = undef;
  $self->{options} = {};
  return $self;
}

sub init {
  my ($self, $ctx, $options) = @_;
  $self->{client} = $ctx->{client};
  $self->{options} = Voxgig::Struct::ismap($options) ? $options : {};
  $self->{active} = ProjectNameHelpers::is_true($self->{options}{active});
  return;
}

sub PreRequest {
  my ($self, $ctx) = @_;
  return unless $self->{active};
  return unless $self->_list($ctx);
  my $spec = $ctx->{spec};
  return unless $spec;
  $spec->{query} = {} unless defined $spec->{query};

  my $page_param = defined $self->{options}{pageParam} ? $self->{options}{pageParam} : 'page';
  my $limit_param = defined $self->{options}{limitParam} ? $self->{options}{limitParam} : 'limit';
  my $cursor_param = defined $self->{options}{cursorParam} ? $self->{options}{cursorParam} : 'cursor';

  # A per-call cursor/page from ctrl takes priority (used by auto-iteration).
  my $paging = {};
  if ($ctx->{ctrl} && Voxgig::Struct::ismap($ctx->{ctrl}{paging})) {
    $paging = $ctx->{ctrl}{paging};
  }

  # GraphQL paginates through operation VARIABLES, not the query string.
  # This hook runs after make_spec, so spec->{body} already holds the
  # { query, variables } envelope, and before make_fetch_def serialises it.
  if ('graphql' eq (ProjectNameHelpers::gp($ctx->{point}, 'kind') // '')) {
    $self->_graphql_pre_request($ctx, $paging);
    return;
  }

  if (defined $paging->{cursor}) {
    _place($ctx, $cursor_param)->{$cursor_param} = $paging->{cursor};
  }
  elsif (defined $paging->{next} && !ref $paging->{next}
    && !_foreign($paging->{next}, $spec->{base})) {
    _follow($spec, $paging->{next});
  }
  else {
    # A record written back by PreResult holds the page just fetched as
    # "page" and the one to fetch as "nextPage", so nextPage wins.
    my $page = $paging->{nextPage} // $paging->{page};
    $page //= $self->{options}{startPage} // 1
      unless _by_cursor($ctx->{point}, $cursor_param, $page_param);
    _fill($ctx, $page_param, $page);
  }

  _fill($ctx, $limit_param, $self->{options}{limit});
  return;
}

# Relay pagination: the cursor is the `after` variable (or whatever the model
# named it), and the page size is `first`.
sub _graphql_pre_request {
  my ($self, $ctx, $paging) = @_;

  my $body = $ctx->{spec}{body};
  return unless ref($body) eq 'HASH';

  my $variables = $body->{variables};
  unless (ref($variables) eq 'HASH') {
    $variables = {};
    $body->{variables} = $variables;
  }

  my $after_var = defined $self->{options}{afterVar} ? $self->{options}{afterVar} : 'after';
  my $first_var = defined $self->{options}{firstVar} ? $self->{options}{firstVar} : 'first';

  # Only bind variables the operation actually declares, or the server
  # rejects the document.
  my %declared;
  my $varlist = ProjectNameHelpers::gpath($ctx->{point}, 'graphql.vars');
  if (ref($varlist) eq 'ARRAY') {
    for my $v (@$varlist) {
      my $name = ProjectNameHelpers::gp($v, 'name');
      $declared{$name} = 1 if defined $name;
    }
  }

  if (defined $paging->{cursor} && $declared{$after_var}) {
    $variables->{$after_var} = $paging->{cursor};
  }

  if (defined $self->{options}{limit} && !defined $variables->{$first_var}
    && $declared{$first_var}) {
    $variables->{$first_var} = $self->{options}{limit};
  }
  return;
}

sub PreResult {
  my ($self, $ctx) = @_;
  return unless $self->{active};
  return unless $self->_list($ctx);
  my $result = $ctx->{result};
  return unless $result;

  my $headers = $result->{headers} || {};
  my $body = $result->{body};

  # The parts of a page the model finds in the answer. Each is read at its
  # path alone, and the others under their usual names in the body.
  my $form = _form($ctx->{point});

  my $paging = {
    'page' => $self->_num($self->_header($headers, 'x-page')),
    'totalCount' => $self->_num($self->_header($headers, 'x-total-count')),
    'nextPage' => $self->_num($self->_header($headers, 'x-next-page')),
    'next' => undef,
    'cursor' => undef,
    'foreign' => undef,
    'hasMore' => 0,
  };
  $paging->{totalCount} //= $self->_num(_mark(_at($result, $form->{total})));

  # Link: <...>; rel="next"
  my $link = $self->_header($headers, 'link');
  if (defined $link) {
    if ("$link" =~ /<([^>]+)>\s*;\s*rel="?next"?/i) {
      $paging->{next} = $1;
    }
  }

  # Set when the response states hasMore outright, rather than leaving it to
  # be inferred from the presence of a cursor.
  my $explicit_more = 0;

  # Relay connections carry the cursor in pageInfo, at the path the model
  # recorded for this op.
  my $page = ProjectNameHelpers::gpath($ctx->{point}, 'graphql.page');
  if (ref($page) eq 'HASH' && Voxgig::Struct::ismap($body)) {
    # `connpath` locates the connection object inside the response envelope
    # (data.<field>); the cursor/more paths are relative to it.
    my $conn = $body;
    my $connpath = $page->{connpath};
    if (defined $connpath && '' ne $connpath) {
      my $sub = ProjectNameHelpers::gpath($body, $connpath);
      $conn = $sub if defined $sub;
    }

    my $cursorpath = $page->{cursor};
    if (defined $cursorpath && '' ne $cursorpath) {
      my $cursor = ProjectNameHelpers::gpath($conn, $cursorpath);
      $paging->{cursor} = $cursor if defined $cursor;
    }

    my $morepath = $page->{more};
    if (defined $morepath && '' ne $morepath) {
      my $more = ProjectNameHelpers::gpath($conn, $morepath);
      if (ProjectNameHelpers::is_true($more) || ProjectNameHelpers::is_false($more)) {
        $paging->{hasMore} = ProjectNameHelpers::is_true($more) ? 1 : 0;
        $explicit_more = 1;
      }
    }
  }

  my $mode = $self->{options}{next} // 'auto';
  my $next = _mark(_at($result, $form->{next}));
  $paging->{ _is_link($next, $mode) ? 'next' : 'cursor' } = $next if defined $next;
  $paging->{cursor} = _mark(_at($result, $form->{cursor})) if defined $form->{cursor};
  my $more = _at($result, $form->{more});
  if (ProjectNameHelpers::is_true($more) || ProjectNameHelpers::is_false($more)) {
    $paging->{hasMore} = ProjectNameHelpers::is_true($more) ? 1 : 0;
    $explicit_more = 1;
  }

  # Body-level signals; snake_case forms are read first so camelCase wins.
  if (Voxgig::Struct::ismap($body)) {
    my $bnext = defined $form->{next} ? undef : ProjectNameHelpers::gp($body, 'next');
    if (defined $bnext) {
      if (_is_link($bnext, $mode)) {
        $paging->{next} //= $bnext;
      }
      elsif (!defined $form->{cursor}) {
        $paging->{cursor} = $bnext;
      }
    }
    unless (defined $form->{cursor}) {
      for my $name (qw(next_cursor cursor nextCursor)) {
        $paging->{cursor} = ProjectNameHelpers::gp($body, $name) // $paging->{cursor};
      }
    }
    unless (defined $paging->{nextPage}) {
      my $np = ProjectNameHelpers::gp($body, 'nextPage');
      $np = ProjectNameHelpers::gp($body, 'next_page') unless defined $np;
      $paging->{nextPage} = $np if defined $np && !ref($np);
    }
    for my $name (defined $form->{more} ? () : qw(has_more hasMore)) {
      my $bmore = $body->{$name};
      if (ProjectNameHelpers::is_true($bmore) || ProjectNameHelpers::is_false($bmore)) {
        $paging->{hasMore} = ProjectNameHelpers::is_true($bmore) ? 1 : 0;
        $explicit_more = 1;
      }
    }
  }

  # A link to another origin is recorded, never followed, and ends the walk.
  my $base = $ctx->{spec} ? $ctx->{spec}{base}
    : ProjectNameOption::option($ctx, $ProjectNameOption::OPTION{base});
  if (defined $paging->{next} && !ref $paging->{next} && $ctx->{spec}) {
    $paging->{next} = _resolve($paging->{next}, $ctx->{spec}{url});
  }
  if (defined $paging->{next} && _foreign($paging->{next}, $base)) {
    $paging->{foreign} = $paging->{next};
    $paging->{next} = undef;
  }

  # Cursor presence only INFERS another page. When the server stated the
  # answer outright - relay's `hasNextPage: false`, or a body `hasMore` -
  # that wins: a final page normally carries both an end cursor and
  # hasNextPage false, and inferring from the cursor there would send the
  # caller back for a page that does not exist, forever.
  unless ($explicit_more) {
    $paging->{hasMore} = ($paging->{hasMore}
      || defined $paging->{next} || defined $paging->{cursor}
      || defined $paging->{nextPage}) ? 1 : 0;
  }

  if (defined $paging->{foreign} && !defined $paging->{cursor} && !defined $paging->{nextPage}) {
    $paging->{hasMore} = 0;
  }

  $result->{paging} = $paging;

  if ($ctx->{ctrl}) {
    # The Context shares the caller's paging hash by reference, so refill it
    # in place; a fresh hash on ctrl never reaches the caller.
    if (Voxgig::Struct::ismap($ctx->{ctrl}{paging})) {
      %{ $ctx->{ctrl}{paging} } = %$paging;
    }
    else {
      $ctx->{ctrl}{paging} = $paging;
    }
  }

  $self->{client}{_paging} = { 'last' => $paging };
  return;
}

# Where the model says a list on this point puts the parts of a page.
sub _form {
  my ($point) = @_;
  my $form = ProjectNameHelpers::gpath($point, 'transform.page');
  return Voxgig::Struct::ismap($form) ? $form : {};
}

# What the answer holds at a path the model writes between backticks.
sub _at {
  my ($result, $path) = @_;
  return undef unless defined $path && !ref $path;
  $path =~ tr/`//d;
  return ProjectNameHelpers::gpath(
    { 'headers' => $result->{headers}, 'body' => $result->{body} }, $path);
}

# A cursor, a link or a count is text or a number. An empty text is none, as a
# last page's cursor often is.
sub _mark {
  my ($val) = @_;
  return defined $val && !ref $val && '' ne $val ? $val : undef;
}

# Where a name travels: in the body where the route's body declares it, else
# in the query.
sub _place {
  my ($ctx, $name) = @_;
  my $spec = $ctx->{spec};
  return $spec->{query} unless _in_body($ctx->{point}, $name);
  $spec->{body} //= {};
  return Voxgig::Struct::ismap($spec->{body}) ? $spec->{body} : $spec->{query};
}

sub _fill {
  my ($ctx, $name, $val) = @_;
  my $place = _place($ctx, $name);
  $place->{$name} = $val if defined $val && !defined $place->{$name};
  return;
}

sub _in_body {
  my ($point, $name) = @_;
  my $fields = ProjectNameHelpers::gp($point, 'fields');
  return Voxgig::Struct::islist($fields) && (grep { $name eq $_ } @$fields) ? 1 : 0;
}

sub _declares {
  my ($point, $name) = @_;
  my $query = ProjectNameHelpers::gpath($point, 'args.query');
  for my $arg (Voxgig::Struct::islist($query) ? @$query : ()) {
    return 1 if grep { $name eq (ProjectNameHelpers::gp($arg, $_) // '') } qw(name orig);
  }
  return _in_body($point, $name);
}

# A route that takes or answers a cursor and declares no page number starts
# without one, since its server may refuse a parameter it does not declare.
sub _by_cursor {
  my ($point, $cursor_param, $page_param) = @_;
  return !_declares($point, $page_param)
    && (defined _form($point)->{cursor} || _declares($point, $cursor_param));
}

my $ORIGIN = qr{\A[a-z][a-z0-9+.-]*://[^/?#]*}i;

# Under the `next` option's default, a URL or an absolute path is a link and
# anything else a cursor; `cursor` and `url` pin the reading.
sub _is_link {
  my ($next, $mode) = @_;
  return 0 unless defined $next && !ref $next;
  return 1 if 'url' eq $mode;
  return 0 if 'cursor' eq $mode;
  return ($next =~ $ORIGIN || $next =~ m{\A/}) ? 1 : 0;
}

sub _origin {
  my ($text) = @_;
  return '' unless defined $text && !ref $text;
  my ($origin) = $text =~ /($ORIGIN)/;
  return defined $origin ? lc $origin : '';
}

sub _foreign {
  my ($link, $base) = @_;
  my $origin = _origin($link);
  return '' ne $origin && $origin ne _origin($base);
}

# RFC 3986 reference resolution against the URL of the request that returned
# the link, by hand: URI is not a core module. A link on that URL's origin
# comes back as its path and query; an absolute link is left as the server
# wrote it.
sub _resolve {
  my ($link, $url) = @_;
  return $link if !defined $url || ref $url || $url eq '' || $link =~ /\A[a-z][a-z0-9+.-]*:/i;
  $link =~ s/#.*\z//s;
  my ($origin) = $url =~ /($ORIGIN)/;
  $origin //= '';
  if ($link =~ m{\A//}) {
    return $origin eq '' ? $link : (split /:/, $origin, 2)[0] . ':' . $link;
  }
  (my $rest = substr($url, length $origin)) =~ s/#.*\z//s;
  my ($bpath, $bquery) = split /\?/, $rest, 2;
  my ($rpath, $rquery) = split /\?/, $link, 2;
  $bpath //= '';
  $rpath //= '';
  my ($path, $query);
  if ($rpath eq '') {
    $path = $bpath;
    $query = $link =~ /\?/ ? ($rquery // '') : $bquery;
  }
  else {
    $query = $link =~ /\?/ ? ($rquery // '') : undef;
    if ($rpath !~ m{\A/}) {
      my $k = rindex($bpath, '/');
      $rpath = ($k < 0 ? '' : substr($bpath, 0, $k + 1)) . $rpath;
    }
    $path = _remove_dots($rpath);
  }
  $path = '/' . $path if $path !~ m{\A/};
  return $path . (defined $query ? '?' . $query : '');
}

# RFC 3986 section 5.2.4.
sub _remove_dots {
  my ($path) = @_;
  my $abs = $path =~ m{\A/} ? 1 : 0;
  my @segs = split m{/}, $path, -1;
  my @out;
  for my $i (($abs ? 1 : 0) .. $#segs) {
    my $seg = $segs[$i];
    if ($seg eq '.' || $seg eq '..') {
      pop @out if $seg eq '..';
      push @out, '' if $i == $#segs;
    }
    else {
      push @out, $seg;
    }
  }
  return ($abs ? '/' : '') . join('/', @out);
}

# The request goes to the link's path and query, on the SDK's own origin.
sub _follow {
  my ($spec, $next) = @_;
  (my $rest = $next) =~ s/$ORIGIN//;
  $rest =~ s/#.*\z//s;
  my ($path, $rawquery) = split /\?/, $rest, 2;

  my %query;
  for my $pair (split /&/, $rawquery // '') {
    next if '' eq $pair;
    my ($key, $val) = split /=/, $pair, 2;
    $query{_unescape($key)} = _unescape($val // '');
  }
  for my $key (@{ $spec->{authquery} || [] }) {
    $query{$key} = $spec->{query}{$key};
  }

  my ($origin) = ($spec->{base} // '') =~ /($ORIGIN)/;
  $spec->{base} = $origin // '';
  $spec->{prefix} = '';
  $spec->{path} = $path // '';
  $spec->{suffix} = '';
  $spec->{followed} = 1;
  $spec->{query} = \%query;
  return;
}

sub _unescape {
  my ($text) = @_;
  $text =~ tr/+/ /;
  $text =~ s/%([0-9A-Fa-f]{2})/chr(hex($1))/ge;
  return $text;
}

sub _list {
  my ($self, $ctx) = @_;
  my $ops = $self->{options}{ops} || ['list'];
  my $opname = $ctx->{op} ? $ctx->{op}{name} : undef;
  return (defined $opname && grep { "$_" eq $opname } @$ops) ? 1 : 0;
}

sub _header {
  my ($self, $headers, $name) = @_;
  my $lower = lc $name;
  for my $k (keys %$headers) {
    return $headers->{$k} if lc("$k") eq $lower;
  }
  return undef;
}

sub _num {
  my ($self, $v) = @_;
  return undef unless defined $v;
  return int($v) if "$v" =~ /^-?[0-9]+$/;
  return 0 + $v if Scalar::Util::looks_like_number("$v");
  return undef;
}

1;
