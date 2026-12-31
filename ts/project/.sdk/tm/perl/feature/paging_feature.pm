# ProjectName SDK paging feature
#
# Pagination support for list operations. On the way out (PreRequest) it
# stamps page/limit (or a cursor) into the request query; on the way back
# (PreResult) it reads the server's pagination signals - a Link rel="next"
# header, X-Page/X-Next-Page/X-Total-Count headers, or next/cursor/
# nextCursor/hasMore fields in the body (snake_case forms too) - and records
# them on result.paging and the caller's ctrl paging. A per-call ctrl paging value (page or cursor) takes
# priority. Parameter names ("pageParam", "limitParam", "cursorParam") and the
# first page ("startPage") are the model's where no option sets them.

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
require(Cwd::abs_path("$__dir/../utility/origin.pm"));

package ProjectNamePagingFeature;

our @ISA = ('ProjectNameBaseFeature');

# What the next page can be asked for with, best first.
my @PARTS = qw(cursor next nextPage);

# The places of a next page in a body. A body with one of them, even an empty
# one, says there whether a page follows, and its counts are not read.
my @PLACES = qw(next cursor nextCursor next_cursor nextPage next_page hasMore has_more);

my @PAGES = qw(totalPages total_pages pageCount page_count lastPage last_page
  numPages num_pages pages);

my @SIZES = qw(pageSize page_size perPage per_page itemsPerPage items_per_page limit);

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

  # A per-call cursor/page from ctrl takes priority (used by auto-iteration).
  my $paging = {};
  if ($ctx->{ctrl} && Voxgig::Struct::ismap($ctx->{ctrl}{paging})) {
    $paging = $ctx->{ctrl}{paging};
  }

  # GraphQL paginates through operation VARIABLES, not the query string.
  # This hook runs after make_spec, so spec->{body} already holds the
  # { query, variables } envelope, and before make_fetch_def serialises it.
  if (_graphql($ctx->{point})) {
    $self->_graphql_pre_request($ctx, $paging);
    return;
  }

  my $linked = defined $paging->{next} && !ref $paging->{next}
    && !_foreign($ctx, $paging->{next});
  my ($part) = grep { 'next' eq $_ ? $linked : defined $paging->{$_} } $self->_order($ctx->{point});
  $part //= '';

  if ('cursor' eq $part) {
    my $name = $self->_name($ctx->{point}, $part);
    _place($ctx, $name)->{$name} = $paging->{cursor};
  }
  elsif ('next' eq $part) {
    $ctx->{out}{paging} = { 'origin' => _origin($spec->{base}) };
    _follow($spec, $paging->{next});
  }
  else {
    # A record written back by PreResult holds the page just fetched as
    # "page" and the one to fetch as "nextPage", so nextPage wins.
    my $page_param = $self->_name($ctx->{point}, 'nextPage');
    _fill($ctx, $page_param, $paging->{nextPage} // $paging->{page} // $self->_first($ctx->{point}));
  }

  _fill($ctx, $self->_name($ctx->{point}, 'limit'), $self->{options}{limit});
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
  $self->_read($ctx, 0);
  return;
}

# Only now are the records of a page unwrapped, and one without any ends a
# scroll.
sub PreDone {
  my ($self, $ctx) = @_;
  my $result = $ctx->{result};
  $self->_read($ctx, 1)
    if $result && $result->{paging} && Voxgig::Struct::islist($result->{resdata}) && !@{ $result->{resdata} };
  return;
}

sub _read {
  my ($self, $ctx, $empty) = @_;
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
    'nextPage' => _next($self->_num($self->_header($headers, 'x-next-page'))),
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
      $paging->{next} = _mark($1);
    }
  }

  # Whether another page follows, where the answer states it.
  my $explicit_more;
  my $flag = sub {
    my ($val) = @_;
    $explicit_more = ProjectNameHelpers::is_true($val)
      if ProjectNameHelpers::is_true($val) || ProjectNameHelpers::is_false($val);
  };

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
      $paging->{cursor} = _mark(ProjectNameHelpers::gpath($conn, $cursorpath));
    }

    my $morepath = $page->{more};
    $flag->(ProjectNameHelpers::gpath($conn, $morepath)) if defined $morepath && '' ne $morepath;
  }

  # A `next` is a link, the number of a page, a cursor, or whether one follows.
  my $keyed = Voxgig::Struct::ismap($body) ? $body : {};
  my $held = defined $form->{next} ? _at($result, $form->{next}) : $keyed->{next};
  my $next = $self->_cursor($ctx->{point}, $held);
  my $href = $self->_link($held);
  if (defined $href) {
    $paging->{next} = $href if defined $form->{next} || !defined $paging->{next};
  }
  elsif ($self->_by_number($ctx->{point}, $next)) {
    $paging->{nextPage} //= _whole($next);
  }
  else {
    $paging->{cursor} = $next // $paging->{cursor};
  }
  $paging->{cursor} = $self->_cursor($ctx->{point}, _at($result, $form->{cursor})) if defined $form->{cursor};
  $flag->($held) if !defined $form->{more} && Voxgig::Struct::is_jbool($held);
  $flag->(_at($result, $form->{more})) if defined $form->{more};

  # Body-level signals; camelCase forms win over snake_case ones.
  unless (defined $form->{cursor}) {
    # Beside a next cursor, even an empty one, `cursor` names the page at hand.
    my $named = exists $keyed->{nextCursor} || exists $keyed->{next_cursor};
    for my $name ($named ? qw(next_cursor nextCursor) : 'cursor') {
      $paging->{cursor} = $self->_cursor($ctx->{point}, $keyed->{$name}) // $paging->{cursor};
    }
  }
  my $onward = _next($keyed->{nextPage}) // _next($keyed->{next_page});
  $href = defined _whole($onward) ? undef : $self->_link($keyed->{nextPage}) // $self->_link($keyed->{next_page});
  if (!defined $href) {
    $paging->{nextPage} //= $onward;
  }
  elsif (!defined $form->{next}) {
    $paging->{next} //= $href;
  }
  unless (defined $form->{more}) {
    $flag->($keyed->{$_}) for qw(has_more hasMore);
  }

  # A link to an origin that is not the API's is recorded, never followed,
  # and ends the walk.
  if (defined $paging->{next} && !ref $paging->{next} && $ctx->{spec}) {
    my $followed = Voxgig::Struct::ismap($ctx->{out}{paging}) ? $ctx->{out}{paging}{origin} : undef;
    $paging->{next} = _resolve($paging->{next}, $ctx->{spec}{url}, $followed);
  }
  if (defined $paging->{next} && _foreign($ctx, $paging->{next})) {
    $paging->{foreign} = $paging->{next};
    $paging->{next} = undef;
  }

  # An unchanged cursor is no next one where no record came with it, or where
  # the link that was followed held it.
  $paging->{cursor} = undef
    if ($empty || ($ctx->{spec} && $ctx->{spec}{followed}))
    && $self->_same($ctx, 'cursor', $paging->{cursor});

  # What the server states wins over what a cursor implies: a last page
  # normally carries both an end cursor and `hasNextPage: false`.
  my $given = grep { defined $paging->{$_} } @PARTS, 'foreign';
  if ($explicit_more // ($given || (!$empty && $self->_counts($ctx, $paging)))) {
    $paging->{nextPage} = $self->_page_after($ctx) unless $given;
    $self->_advance($ctx, $paging);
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

# What the answer holds at a path the model writes between backticks. The last
# name can hold dots, as `@odata.nextLink` does.
sub _at {
  my ($result, $path) = @_;
  return undef unless defined $path && !ref $path;
  $path =~ tr/`//d;
  my $held = { 'headers' => $result->{headers}, 'body' => $result->{body} };
  while (!defined ProjectNameHelpers::gp($held, $path) && $path =~ /\./) {
    (my $name, $path) = split /\./, $path, 2;
    $held = ProjectNameHelpers::gp($held, $name);
  }
  return ProjectNameHelpers::gp($held, $path);
}

# A last page often holds blank text where the others hold a cursor.
sub _none {
  my ($val) = @_;
  return !defined $val || (!ref $val && $val !~ /\S/) ? 1 : 0;
}

# A link, a page number or a count is text or a number.
sub _mark {
  my ($val) = @_;
  return ref $val || _none($val) ? undef : $val;
}

sub _is_text {
  my ($val) = @_;
  return Voxgig::Struct::T_string() & Voxgig::Struct::typify($val) && !_none($val) ? 1 : 0;
}

# What stands for a next page. A scan that is over holds 0 there.
sub _next {
  my ($val) = @_;
  return _mark($val) ? $val : undef;
}

# A whole number, or text of digits alone.
sub _whole {
  my ($val) = @_;
  return defined _mark($val) && $val =~ /\A[0-9]+\z/ ? int $val : undef;
}

# Whether a `next` is the number of a page: the route takes one, and no cursor.
sub _by_number {
  my ($self, $point, $next) = @_;
  return defined _whole($next) && 'cursor' ne ($self->{options}{next} // '')
    && _declares($point, $self->_name($point, 'nextPage'))
    && !_declares($point, $self->_name($point, 'cursor'));
}

# The link a value holds. HAL writes one as an object.
sub _link {
  my ($self, $val) = @_;
  if (Voxgig::Struct::ismap($val)) {
    my ($link) = grep { _is_text($_) } @{$val}{qw(href url uri)};
    return $link;
  }
  my $next = _next($val);
  return _is_link($next, $self->{options}{next} // 'auto') ? $next : undef;
}

# Text or a number, and an object or a list too where the body carries it.
sub _cursor {
  my ($self, $point, $val) = @_;
  my $held = Voxgig::Struct::isnode($val) && !Voxgig::Struct::isempty($val)
    && _in_body($point, $self->_name($point, 'cursor'));
  return $held ? $val : _next($val);
}

# The walk goes on with the first part that asks for something new, else with
# the cursor of a scroll. A part that comes before it leaves the record.
sub _advance {
  my ($self, $ctx, $paging) = @_;
  my $point = $ctx->{point};
  my @order = $self->_order($point);
  my @given = grep { defined $paging->{$_} } @order;
  my ($part) = grep { !$self->_same($ctx, $_, $paging->{$_}) } @given;
  ($part) = grep { 'cursor' eq $_ && _declares($point, $self->_name($point, $_)) } @given
    unless defined $part;
  $paging->{hasMore} = defined $part ? 1 : 0;
  unless (defined $part) {
    $paging->{unreachable} = 1;
    return;
  }
  for my $before (@order) {
    last if $before eq $part;
    $paging->{$before} = undef;
  }
  return;
}

# The parts a route can be asked with, best first. A link holds its own
# request, and a server may ignore a name that its route does not declare.
sub _order {
  my ($self, $point) = @_;
  my (@firm, @loose);
  for my $part (@PARTS) {
    my $firm = 'next' eq $part || _declares($point, $self->_name($point, $part));
    push @{ $firm ? \@firm : \@loose }, $part;
  }
  return _graphql($point) ? grep { 'cursor' eq $_ } @firm : (@firm, @loose);
}

# What a route calls a part: an option's name for it, else the model's.
sub _name {
  my ($self, $point, $part) = @_;
  return $self->{options}{afterVar} // 'after' if 'cursor' eq $part && _graphql($point);
  my $kind = 'nextPage' eq $part ? 'page' : $part;
  return $self->{options}{"${kind}Param"} // (_form($point)->{param} || {})->{$kind} // $kind;
}

sub _start {
  my ($self, $point) = @_;
  return $self->{options}{startPage} // _form($point)->{start} // 1;
}

# The number that asks for the first page, where the route declares one or an
# option does. Else none, as a server may refuse what it does not declare.
sub _first {
  my ($self, $point) = @_;
  my $cursor = defined _form($point)->{cursor} || _declares($point, $self->_name($point, 'cursor'));
  my $set = defined $self->{options}{pageParam} || defined $self->{options}{startPage};
  return _declares($point, $self->_name($point, 'nextPage')) || ($set && !$cursor)
    ? $self->_start($point) : undef;
}

sub _graphql {
  my ($point) = @_;
  return 'graphql' eq (ProjectNameHelpers::gp($point, 'kind') // '');
}

# Whether a part holds what the request just answered was asked for with.
sub _same {
  my ($self, $ctx, $part, $val) = @_;
  return 0 unless defined $val;
  return $self->_repeats($ctx, $val) if 'next' eq $part;
  my $asked = $self->_asked($ctx, $part);
  return defined $asked && Voxgig::Struct::stringify($asked) eq Voxgig::Struct::stringify($val) ? 1 : 0;
}

sub _asked {
  my ($self, $ctx, $part) = @_;
  my $spec = $ctx->{spec};
  return undef unless $spec;
  my $name = $self->_name($ctx->{point}, $part);
  my $body = Voxgig::Struct::ismap($spec->{body}) ? $spec->{body} : {};
  return ($body->{variables} || {})->{$name} if _graphql($ctx->{point});
  return (_in_body($ctx->{point}, $name) ? $body : $spec->{query} || {})->{$name};
}

# The page after the one asked for, on a route that takes a page number.
sub _page_after {
  my ($self, $ctx) = @_;
  my $point = $ctx->{point};
  return undef if _graphql($point) || !_declares($point, $self->_name($point, 'nextPage'));
  my $page = $self->_num($self->_asked($ctx, 'nextPage'));
  return defined $page ? $page + 1 : undef;
}

# Whether the counts in an answer leave a page after this one: the number of
# pages, else a page's size and the total.
sub _counts {
  my ($self, $ctx, $paging) = @_;
  my $result = $ctx->{result};
  my $form = _form($ctx->{point});
  my $held = Voxgig::Struct::ismap($result->{body}) ? $result->{body} : {};
  my $after = $self->_page_after($ctx);
  return 0 if !defined $after
    || (grep { defined $form->{$_} } qw(cursor next more))
    || (grep { exists $held->{$_} } @PLACES)
    || (grep { defined $self->_header($result->{headers} || {}, $_) } qw(link x-next-page));

  my $count = sub {
    my ($part, @names) = @_;
    my @vals = defined $form->{$part} ? _at($result, $form->{$part}) : @{$held}{@names};
    my ($whole) = grep { defined } map { _whole($_) } @vals;
    return $whole;
  };
  my $asked = $after - $self->_start($ctx->{point});
  my $pages = $count->('pages', @PAGES);
  return $asked < $pages ? 1 : 0 if defined $pages;
  my $size = $count->('size', @SIZES) // 0;
  return $size > 0 && $asked * $size < ($paging->{totalCount} // 0) ? 1 : 0;
}

# Whether following a link would send the request just answered once more,
# with the credential and the page size a followed link is given.
sub _repeats {
  my ($self, $ctx, $link) = @_;
  my $url = $ctx->{spec} ? $ctx->{spec}{url} : undef;
  return 0 unless defined $url && !ref $url && '' ne $url;
  my $limit_param = $self->_name($ctx->{point}, 'limit');
  my $limit = $self->{options}{limit};
  my %auth = map { $_ => 1 } @{ $ctx->{spec}{authquery} || [] };
  my $followed = Voxgig::Struct::ismap($ctx->{out}{paging}) ? $ctx->{out}{paging}{origin} : undef;
  my $home = ProjectNameUtilities::url_origin($followed) // ProjectNameUtilities::url_origin($url) // '';
  my ($next, $sent) = map {
    my ($path, $query) = _split($_);
    push @$query, [$limit_param, $limit]
      if defined $limit && !grep { $limit_param eq $_->[0] } @$query;
    $path =~ s{\A/+}{};
    my @pairs = sort map { "$_->[0]=$_->[1]" } grep { !$auth{ $_->[0] } } @$query;
    join("\n", ProjectNameUtilities::url_origin($_) // $home, $path, @pairs);
  } $link, $url;
  return $next eq $sent ? 1 : 0;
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
  for my $path ('args.query', 'graphql.vars') {
    my $args = ProjectNameHelpers::gpath($point, $path);
    for my $arg (Voxgig::Struct::islist($args) ? @$args : ()) {
      return 1 if grep { $name eq (ProjectNameHelpers::gp($arg, $_) // '') } qw(name orig);
    }
  }
  return _in_body($point, $name);
}

my $ORIGIN = qr{\A[a-z][a-z0-9+.-]*://[^/?#]*}i;

# Under the `next` option's default, a URL or an absolute path is a link and
# anything else a cursor; `cursor` and `url` pin the reading.
sub _is_link {
  my ($next, $mode) = @_;
  return 0 unless _is_text($next);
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
  my ($ctx, $link) = @_;
  return '' ne _origin($link) && !ProjectNameUtilities::api_origin($ctx, $link);
}

# RFC 3986 reference resolution against the URL of the request that returned
# the link, by hand: URI is not a core module. A link on the operation's own
# origin, which a followed request passes as own, comes back as its path and
# query, any other whole; an absolute link is left as the server wrote it.
sub _resolve {
  my ($link, $url, $own) = @_;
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
  my $out = $path . (defined $query ? '?' . $query : '');
  return defined $own && '' ne $own && '' ne $origin && lc($origin) ne $own ? $origin . $out : $out;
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

# A URL's path as it is written, and the pairs of its query decoded.
sub _split {
  my ($url) = @_;
  (my $rest = $url) =~ s/$ORIGIN//;
  $rest =~ s/#.*\z//s;
  my ($path, $rawquery) = split /\?/, $rest, 2;

  my @query;
  for my $pair (split /&/, $rawquery // '') {
    next if '' eq $pair;
    my ($key, $val) = split /=/, $pair, 2;
    push @query, [_unescape($key // ''), _unescape($val // '')];
  }
  return ($path // '', \@query);
}

# The request goes to the link's path and query, on its base's origin unless
# the link names another of the API's. A name that the link repeats holds a list.
sub _follow {
  my ($spec, $next) = @_;
  my ($path, $pairs) = _split($next);
  my %named;
  push @{ $named{$_->[0]} }, $_->[1] for @$pairs;
  my %query = map { my $vals = $named{$_}; ($_ => 1 == @$vals ? $vals->[0] : $vals) } keys %named;
  for my $key (@{ $spec->{authquery} || [] }) {
    $query{$key} = $spec->{query}{$key};
  }

  my ($origin) = ($spec->{base} // '') =~ /($ORIGIN)/;
  my ($other) = $next =~ /($ORIGIN)/;
  $spec->{base} = defined $other && lc($other) ne lc($origin // '') ? $other : $origin // '';
  $spec->{prefix} = '';
  $spec->{path} = $path;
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
