# ProjectName SDK utility: clean

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use Scalar::Util ();
use MIME::Base64 ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));
require(Cwd::abs_path("$__dir/../schema.pm"));
require(Cwd::abs_path("$__dir/media.pm"));
require(Cwd::abs_path("$__dir/binary.pm"));

# Everything that leaves the pipeline passes through clean: the error, the
# explain record, the serialised context, and whatever a feature emits.
# Two layers: every registered secret VALUE (and its encoded forms) is
# replaced wherever it appears in a string, and every value under a
# sensitive KEY name is masked whatever it holds, in the JSON a string holds
# as well. Inside the pipeline data stays raw, so a hook can still read the
# header it must add to.
package ProjectNameCleanSupport;

my $MAXDEPTH = 32;
my $CIRCULAR = '[circular]';

# Marks a value the copy omits (a coderef), as ts omits `undefined`.
my $DROP = \'drop';

# The key of what stands in for a body of bytes; its value is the kind.
my $BINARY = 'binary$';

# The escapes that a JSON string may hide a name, a value or a link behind.
my $ESCAPED = qr{\\["/u\\]};

# An escape that the end of a text cuts short.
my $CUT = qr/\\(?:u[0-9a-f]{0,3})?\z/i;

# Where a URL begins in a text, its scheme in any case: as it stands,
# percent-encoded or in base64.
my $URL_START = qr{https?(?:://|%3A%2F%2F)|[as][hf]r[0u][cu](?:[hf]m6ly|dovl)}i;

# The search of a text for held links stays linear while no link holds more URLs
# than this.
my $MOST_URLS = 8;

# How many JSON strings deep a text is searched: each doubles the backslashes of
# what it holds.
my $MAXNEST = 8;

# An escape in a JSON string, both halves of a surrogate pair in one; and what
# no such string holds between its quotes.
my $ESCAPE = qr{\\(?:(["\\/bfnrt])|u([dD][89abAB][0-9a-fA-F]{2})\\u([dD][c-fC-F][0-9a-fA-F]{2})
  |u([0-9a-fA-F]{4}))|[\\"\x00-\x1f]}x;

# What a JSON string escapes, half of a surrogate pair among it.
my $UNSAFE = qr/[\x00-\x1f"\\]|\xED[\xA0-\xBF][\x80-\xBF]/;

my %SAID = ('"' => '"', '\\' => '\\', '/' => '/', 'b' => "\x08", 'f' => "\f", 'n' => "\n",
  'r' => "\r", 't' => "\t");
my %ESCAPES = map { ($SAID{$_} => "\\$_") } grep { '/' ne $_ } keys %SAID;

# What ends a value that is no list or map, and what matters in one that is.
my $VALUE = qr/[\x00-\x20",\[\]{}]/;
my $NESTED = qr/"|[\[{]+|[\]}]+/;

sub _dropped {
  my ($v) = @_;
  return ref $v && Scalar::Util::refaddr($v) == Scalar::Util::refaddr($DROP) ? 1 : 0;
}

# A name as it is compared: in characters, which the names of the config are not,
# and by Unicode's rules for a letter's case.
sub normkey {
  use feature 'unicode_strings';
  my ($key) = @_;
  my $k = lc characters("$key");
  $k =~ s/[-_]//g;
  return $k;
}

# The names a list of keys gives, each as a key is compared.
sub clean_keys {
  my ($keys) = @_;
  return [ grep { '' ne $_ } map { normkey($_) } @{ clean_values($keys) } ];
}

sub clean_values {
  my ($values) = @_;
  return [] unless Voxgig::Struct::islist($values);
  return [ grep { defined $_ && !ref $_ } @$values ];
}

sub count {
  my ($val, $dflt) = @_;
  return $dflt unless defined $val && !ref $val
    && (Voxgig::Struct::typify($val) & Voxgig::Struct::T_integer()) && 0 <= $val;
  return int($val);
}

# Each clean setting's default: the table's where the spec holds a type, else the spec's.
# () -> HashRef
sub clean_defaults {
  my ($option, $optspec) = (ProjectNameSchema::option(), ProjectNameSchema::optspec());
  return { map {
    my $entry = $option->{"clean.$_"};
    ($_ => defined $entry && defined $entry->{default} ? $entry->{default}
      : ProjectNameHelpers::gpath($optspec, defined $entry ? $entry->{path} : "clean.$_"))
  } qw(active keys values mask hint min) };
}

# The registry make_options builds; a context without one (make_error is
# reached with a bare one) still masks by the defaults. A plain hash stands
# in for a context before one exists (make_options).
# (ProjectNameContext|undef $ctx) -> HashRef
sub config {
  my ($ctx) = @_;
  my $cfg = (defined $ctx && ref $ctx && (Scalar::Util::reftype($ctx) // '') eq 'HASH')
    ? $ctx->{cleancfg} : undef;
  return $cfg if Voxgig::Struct::ismap($cfg) && Voxgig::Struct::islist($cfg->{values});
  return make_config(clean_defaults());
}

# What one clean masks: beside the client's, the values that are secret to its
# call alone, and the links that the call's records hold.
# (ProjectNameContext|undef $ctx) -> HashRef
sub call_config {
  my ($ctx) = @_;
  my $cfg = config($ctx);
  my $own = Voxgig::Struct::ismap($ctx) && Voxgig::Struct::ismap($ctx->{out}) ? $ctx->{out}{clean} : undef;
  my $links = call_links($ctx, $cfg->{min});
  return $cfg unless $own || $links;
  return { %$cfg, 'values' => [ longest_first(@{ $cfg->{values} }, @{ $own || [] }) ], 'links' => $links };
}

# The model says where a link may stand: its name need not tell a capability.
# None is registered, for a list holds many, and an entity keeps its own. The
# URLs come sorted, each with the place of the longest other that it begins
# with; the forms that name no host are told by standing alone.
# (ProjectNameContext|undef $ctx, Int $min) -> HashRef|undef
sub call_links {
  my ($ctx, $min) = @_;
  my $entity = Voxgig::Struct::ismap($ctx) ? $ctx->{entity} : undef;
  return undef unless Scalar::Util::blessed($entity) && $entity->can('get_name');
  my $entities = ProjectNameHelpers::gp($ctx->{config}, 'entity');
  my $paths = ProjectNameHelpers::gp(ProjectNameHelpers::gp($entities, $entity->get_name), 'links');
  return undef unless Voxgig::Struct::islist($paths);

  my (%met, %held, %alone);
  my $add = sub {
    my ($link) = @_;
    return unless defined $link && !ref $link && $min <= length $link && $link =~ m{[/?]} && !$met{$link}++;
    for my $form (forms($link)) {
      my $urls = () = $form =~ /$URL_START/g;
      ($form =~ /\A$URL_START/ && $urls <= $MOST_URLS ? \%held : \%alone)->{$form} = 1;
    }
  };

  my (@fields, %named);
  for my $path (@$paths) {
    if (begins($path, 'header:')) {
      my $headers = ref $ctx->{response} ? $ctx->{response}{headers} : undef;
      $add->(ProjectNameUtilities::header_value($headers, lc substr($path, length 'header:')));
    }
    else {
      # The config holds a name as bytes, and an answer as characters.
      push @fields, map { [ split /\./ ] } grep { !$named{$_}++ } bytes_of($path), characters($path);
    }
  }

  # An answer already read has its text on the response before a result is made.
  my ($body, $resdata, $text) = @{ $ctx->{result} || {} }{qw(body resdata text)};
  my $response = ref $ctx->{response} ? $ctx->{response} : {};
  my $type = ProjectNameUtilities::header_value($response->{headers}, 'content-type');
  $text = $response->{body} unless defined $text || ProjectNameUtilities::is_binary_response($ctx->{point}, $type);

  # Each value is read once, by identity: a record may hold itself.
  my @nodes = ($entity, $ctx->{reqdata}, $body, 'ARRAY' eq ref $resdata ? @$resdata : $resdata);
  my %read;
  while (@nodes) {
    my $node = pop @nodes;
    $node = $node->{_data} if Scalar::Util::blessed($node) && $node->can('get_name');
    my $type = ref $node;
    next unless ('HASH' eq $type || 'ARRAY' eq $type) && !$read{ Scalar::Util::refaddr($node) }++;
    for my $names ('HASH' eq $type ? @fields : ()) {
      my $at = $node;
      $at = 'HASH' eq ref $at ? $at->{$_} : undef for @$names;
      $add->($at);
    }
    push @nodes, grep { ref $_ } 'HASH' eq $type ? values %$node : @$node;
  }

  # An event stream, or an answer that did not parse, has its fields there alone.
  if (defined $text && !ref $text && (!defined $body
    || defined ProjectNameHelpers::gp($body, $ProjectNameUtilities::RAW_BODY))) {
    my $bytes = bytes_of($text);
    $add->($_) for field_texts(\$bytes, map { $_->[-1] } @fields);
  }

  return undef unless %held || %alone;
  return { %{ sort_links(keys %held) }, 'alone' => \%alone };
}

# (Str @urls) -> HashRef
sub sort_links {
  my @urls = sort @_;
  my @inner;
  for my $i (0 .. $#urls) {
    my $at = $i - 1;
    $at = $inner[$at] while -1 < $at && !begins($urls[$i], $urls[$at]);
    push @inner, $at;
  }
  return { 'urls' => \@urls, 'inner' => \@inner };
}

# The longest URL held that a text begins with at a place. Each one that it
# does begins the last of them sorted before the text as well. A slice copies,
# so the text is read only as far as a URL held still follows it.
# (HashRef $links, ScalarRef $text, Int $from) -> Str|undef
sub link_at {
  my ($links, $text, $from) = @_;
  my ($urls, $inner) = @{$links}{qw(urls inner)};
  my ($at, $size, $head) = (0, 64);
  while (1) {
    $head = substr($$text, $from, $size);
    my $end = @$urls;
    while ($at < $end) {
      my $mid = ($at + $end) >> 1;
      if ($urls->[$mid] le $head) { $at = $mid + 1 }
      else { $end = $mid }
    }
    last if length $head < $size || @$urls <= $at || !begins($urls->[$at], $head);
    $size *= 2;
  }
  $at--;
  $at = $inner->[$at] while -1 < $at && !begins($head, $urls->[$at]);
  return -1 < $at ? $urls->[$at] : undef;
}

# A search from the first place backwards tries that place alone.
# (Str $text, Str $start) -> Bool
sub begins {
  return 0 == rindex($_[0], $_[1], 0) ? 1 : 0;
}

# (HashRef|undef $cleanopts) -> HashRef
sub make_config {
  my ($cleanopts) = @_;
  my $o = Voxgig::Struct::ismap($cleanopts) ? $cleanopts : {};
  my $min = count($o->{min}, 4);
  return {
    'active' => ProjectNameHelpers::is_false($o->{active}) ? 0 : 1,
    'keys' => clean_keys($o->{keys}),
    'values' => [],
    'mask' => (defined $o->{mask} && !ref $o->{mask}) ? "$o->{mask}" : '[redacted]',
    'hint' => count($o->{hint}, 0),
    'min' => ($min < 1 ? 1 : $min),
  };
}

# A text as bytes, its characters as UTF-8.
# (Any $text) -> Str
sub bytes_of {
  my $text = "$_[0]";
  utf8::encode($text) if utf8::is_utf8($text);
  return $text;
}

# A text in characters: its bytes decoded, unless it holds characters already.
# (Str|undef $text) -> Str|undef
sub characters {
  my ($text) = @_;
  utf8::decode($text) if defined $text && !utf8::is_utf8($text);
  return $text;
}

# The bytes that stand for a value in a text: its characters as UTF-8, and as
# they are where each is one byte, since either may be joined to the other.
# (Any $value) -> List of Str
sub byte_forms {
  my ($bytes, $raw) = ("$_[0]", "$_[0]");
  utf8::encode($bytes);
  return utf8::downgrade($raw, 1) && $raw ne $bytes ? ($bytes, $raw) : ($bytes);
}

# The encoded forms a value travels in: Basic and Bearer both carry base64,
# a query credential is percent-encoded, and a JSON dump escapes it.
# (Any $value) -> List of Str
sub forms {
  my ($value) = @_;
  my @own = byte_forms($value);
  my %met;
  return grep { !$met{$_}++ } @own, MIME::Base64::encode_base64(bytes_of($value), ''),
    ProjectNameHelpers::escurl($value), map { between(quote($_)) } @own;
}

# Longest first, so a prefix of one value cannot break another.
# (Str @values) -> List of Str
sub longest_first {
  my @values = sort { length($b) <=> length($a) } @_;
  return @values;
}

# Idempotent; shorter than `min` is not a secret the SDK can mask without
# blanking ordinary text.
# (ArrayRef $values, Int $min, Any $value) -> undef
sub register {
  my ($values, $min, $value) = @_;
  return unless defined $value && !ref $value && length("$value") >= $min;
  my %held = map { ($_ => 1) } @$values;
  my @added = grep { length($_) >= $min && !$held{$_} } forms($value);
  @$values = longest_first(@$values, @added) if @added;
  return;
}

# (ProjectNameContext|undef $ctx, Any $value) -> undef
sub add {
  my ($ctx, $value) = @_;
  my $cfg = config($ctx);
  register($cfg->{values}, $cfg->{min}, $value);
  return;
}

# For a value that is a secret of this call alone, which ends with it: a client
# that kept each would hold and search more with every download.
# (ProjectNameContext|undef $ctx, Any $value) -> undef
sub add_call {
  my ($ctx, $value) = @_;
  my $cfg = config($ctx);
  my $out = Voxgig::Struct::ismap($ctx) ? $ctx->{out} : undef;
  register(Voxgig::Struct::ismap($out) ? $out->{clean} //= [] : $cfg->{values}, $cfg->{min}, $value);
  return;
}

sub mask_value {
  my ($cfg, $value) = @_;
  my $hint = $cfg->{hint};
  return $cfg->{mask} . substr($value, -$hint) if $hint > 0 && length($value) > 2 * $hint;
  return $cfg->{mask};
}

# As mask_value, for bytes out of a text.
# (HashRef $cfg, Str $bytes) -> Str
sub mask_bytes {
  my ($cfg, $bytes) = @_;
  return bytes_of(ProjectNameHelpers::as_text(mask_value($cfg, characters($bytes))));
}

# A text is read as bytes, so that a place in it is found without counting its
# characters, and given back in what it came in. The scalar comes back
# untouched when nothing matches, so a number stays a number.
# (HashRef $cfg, Any $text) -> Any
sub clean_string {
  my ($cfg, $text) = @_;
  my $bytes = bytes_of($text);
  my $out = clean_bytes($cfg, $bytes, 0);
  return $text if $out eq $bytes;
  utf8::decode($out) if utf8::is_utf8($text) || $bytes !~ /[^\x00-\x7f]/;
  return $out;
}

# (HashRef $cfg, Str $text, Int $nest) -> Str
sub clean_bytes {
  my ($cfg, $text, $nest) = @_;
  my $links = $cfg->{links};
  return mask_bytes($cfg, $text) if $links && $links->{alone}{$text};
  my @spans = index($text, '"') < 0 ? () : field_spans($cfg, \$text, $nest);
  push @spans, link_spans($cfg, $links, \$text) if $links;
  my $out = mask_spans($cfg, \$text, \@spans);
  for my $value (@{ $cfg->{values} }) {
    next if index($out, $value) < 0;
    my $masked = mask_bytes($cfg, $value);
    $out =~ s/\Q$value\E/$masked/g;
  }
  return $out;
}

# The secrets of a text are masked at once: a mask could hide a name or a link
# from the next search. A registered value that holds a field, as a key file
# does, is masked whole. A span is where it stands, from one place to another,
# and what to write there.
# (HashRef $cfg, ScalarRef $text, ArrayRef $spans) -> Str
sub mask_spans {
  my ($cfg, $text, $spans) = @_;
  return $$text unless @$spans;

  for my $value (@{ $cfg->{values} }) {
    my $size = length $value;
    for (my $at = index($$text, $value); -1 < $at; $at = index($$text, $value, $at + $size)) {
      push @$spans, [$at, $at + $size, mask_bytes($cfg, $value)];
    }
  }

  # Of two that stand in one place, the first found is written.
  my @order = sort {
    $spans->[$a][0] <=> $spans->[$b][0] || $spans->[$b][1] <=> $spans->[$a][1] || $a <=> $b
  } 0 .. $#$spans;
  my ($out, $last) = ('', [0, 0, '']);
  for my $span (@{$spans}[@order]) {
    if ($last->[1] <= $span->[0]) {
      $out .= $last->[2] . substr($$text, $last->[1], $span->[0] - $last->[1]);
      $last = $span;
    }
    elsif ($last->[1] < $span->[1]) {
      $last = [$last->[0], $span->[1], mask_bytes($cfg, '')];
    }
  }
  return $out . $last->[2] . substr($$text, $last->[1]);
}

# (HashRef $cfg, HashRef $links, ScalarRef $text) -> List of ArrayRef
sub link_spans {
  my ($cfg, $links, $text) = @_;
  my @spans;
  pos($$text) = 0;
  while ($$text =~ /$URL_START/g) {
    my $at = $-[0];
    my $link = link_at($links, $text, $at);
    push @spans, [$at, $at + length $link, mask_bytes($cfg, $link)] if defined $link;
  }
  return @spans;
}

# JSON inside a text: what stands under a sensitive name, and each string that
# holds JSON or a link in turn. A text need not begin where a string does, so
# each quote may open one: every second quote belongs to the same reading,
# which masks a value within another once.
# (HashRef $cfg, ScalarRef $text, Int $nest) -> List of ArrayRef
sub field_spans {
  my ($cfg, $text, $nest) = @_;
  my $alone = $cfg->{links} ? $cfg->{links}{alone} : {};
  my (@spans, %named);
  my @masked = (0, 0);
  my $reading = 0;
  my $at = index($$text, '"');
  while (-1 < $at) {
    my $next = string_end($text, $at);
    my $token = substr($$text, $at, $next - $at);
    my $from = field_value($text, $next);
    if ($masked[$reading] <= $from) {
      $named{$token} = sensitive_key($cfg, characters(unquote($token))) unless exists $named{$token};
      if ($named{$token}) {
        my $to = $masked[$reading] = value_end($text, $from);
        my $value = substr($$text, $from, $to - $from);
        push @spans, [$from, $to, quote(mask_bytes($cfg, unquote($value) // ''))]
          if '' ne $value && 'null' ne $value;
      }
    }
    my $held = $token =~ $ESCAPED ? unquote_cut($token) : undef;
    my $clear = !defined $held ? undef
      : $nest < $MAXNEST ? clean_bytes($cfg, $held, $nest + 1) : mask_bytes($cfg, '');
    push @spans, [$at, $next, quote($clear)] if defined $held && $held ne $clear;
    my $link = %$alone ? between($token) : '';
    push @spans, [$at + 1, $at + 1 + length $link, mask_bytes($cfg, $link)] if $alone->{$link};
    $reading = 1 - $reading;
    $at = index($$text, '"', $at + 1 < $next - 1 ? $next - 1 : $at + 1);
  }
  return @spans;
}

# Where the value of a JSON field begins, for a name that ends at a place; -1
# where no value follows it.
# (ScalarRef $text, Int $at) -> Int
sub field_value {
  my ($text, $at) = @_;
  my $colon = past_space($text, $at);
  return $colon < length $$text && ':' eq substr($$text, $colon, 1) ? past_space($text, $colon + 1) : -1;
}

# (ScalarRef $text, Int $at) -> Int
sub past_space {
  my ($text, $at) = @_;
  return $at if length $$text <= $at || ' ' lt substr($$text, $at, 1);
  pos($$text) = $at;
  return $$text =~ /[^\x00-\x20]/g ? $-[0] : length $$text;
}

# What a text states, as JSON does, for each field of these names, however it
# spells them.
# (ScalarRef $text, Str @names) -> List of Str
sub field_texts {
  my ($text, @names) = @_;
  my %named = map { bytes_of($_) => 1 } @names;
  my @out;
  my $at = index($$text, '"');
  while (-1 < $at) {
    my $next = string_end($text, $at);
    my $from = field_value($text, $next);
    push @out, unquote_cut(substr($$text, $from, string_end($text, $from) - $from))
      if -1 < $from && '"' eq substr($$text, $from, 1) && $named{ unquote(substr($$text, $at, $next - $at)) // '' };
    $at = index($$text, '"', $at + 1 < $next - 1 ? $next - 1 : $at + 1);
  }
  return grep { defined $_ } @out;
}

# Past the JSON string that begins at a place: a quote ends it unless an odd
# run of backslashes stands before that quote.
# (ScalarRef $text, Int $at) -> Int
sub string_end {
  my ($text, $at) = @_;
  while (1) {
    my $quote = index($$text, '"', $at + 1);
    return length $$text if $quote < 0;
    return $quote + 1 if '\\' ne substr($$text, $quote - 1, 1);
    my $held = substr($$text, $at, $quote - $at);
    $held =~ /.*[^\\]/s;
    return $quote + 1 unless (length($held) - $+[0]) % 2;
    $at = $quote;
  }
}

# Past the JSON value that begins at a place, a list or a map whole.
# (ScalarRef $text, Int $at) -> Int
sub value_end {
  my ($text, $at) = @_;
  my $depth = 0;
  while (1) {
    my $sought = $depth ? $NESTED : $VALUE;
    pos($$text) = $at;
    return length $$text unless $$text =~ /$sought/g;
    my ($from, $size) = ($-[0], $+[0] - $-[0]);
    my $found = substr($$text, $from, 1);
    if ('"' eq $found) {
      $at = string_end($text, $from);
      return $at unless $depth;
    }
    elsif ('[' eq $found || '{' eq $found) {
      $depth += $size;
      $at = $from + $size;
    }
    elsif ($depth <= $size) {
      return $from + $depth;
    }
    else {
      $depth -= $size;
      $at = $from + $size;
    }
  }
}

# What a JSON string says; undef where the text is no whole one. By hand, as
# JSON::PP refuses half of a surrogate pair.
# (Str $token) -> Str|undef
sub unquote {
  my ($token) = @_;
  return undef unless 1 < length $token && '"' eq substr($token, 0, 1) && '"' eq substr($token, -1);
  my $inside = substr($token, 1, -1);
  return $inside if index($inside, '\\') < 0;
  my $whole = 1;
  $inside =~ s{$ESCAPE}{
    my $said = defined $1 ? $SAID{$1} : defined $4 ? chr hex $4
      : defined $2 ? chr(0x10000 + ((hex($2) - 0xD800) << 10) + hex($3) - 0xDC00) : undef;
    $whole = 0 unless defined $said;
    utf8::encode($said //= '');
    $said;
  }ge;
  return $whole ? $inside : undef;
}

# A JSON string as JSON.stringify writes it.
# (Str $text) -> Str
sub quote {
  my ($text) = @_;
  $text =~ s/($UNSAFE)/$ESCAPES{$1} || sprintf('\\u%04x', ord characters($1))/ge;
  return qq("$text");
}

# What stands between a string's quotes, the last of which a cut text lacks.
# (Str $token) -> Str
sub between {
  my ($token) = @_;
  return 1 < length $token && '"' eq substr($token, -1) ? substr($token, 1, -1) : substr($token, 1);
}

# As unquote, for a string that may run past the end of its text.
# (Str $token) -> Str|undef
sub unquote_cut {
  my ($token) = @_;
  return unquote($token) // unquote($token . '"') // unquote($token =~ s/$CUT//r . '"');
}

sub sensitive_key {
  my ($cfg, $key) = @_;
  return 0 unless defined $key && !ref $key;
  my $nk = normkey($key);
  for my $k (@{ $cfg->{keys} }) {
    return 1 if index($nk, $k) >= 0;
  }
  return 0;
}

# The request body of a point the model marks binary, and a response body
# that is bytes, each with its type. A response read as text does not say
# how many bytes it was, so it is not sized.
sub binary_bodies {
  my ($ctx) = @_;
  return [] unless Voxgig::Struct::ismap($ctx);
  # A string shorter than the registry accepts is not told from ordinary text.
  my $min = config($ctx)->{min};
  my $known = sub { [ grep { defined $_ && (ref $_ || length($_) >= $min) } @_ ] };
  my @bodies;

  my $body = ProjectNameHelpers::gp($ctx->{point}, 'body');
  my $kind = ProjectNameHelpers::gp($body, 'kind');
  if (defined $kind && 'raw' eq $kind
    && ProjectNameHelpers::is_true(ProjectNameHelpers::gp($body, 'binary'))) {
    my $media = ProjectNameHelpers::gp($body, 'media');
    my $raw = ProjectNameHelpers::gp($ctx->{sources}, $ProjectNameUtilities::RAW_BODY)
      // ProjectNameHelpers::gp($ctx->{reqdata}, $ProjectNameUtilities::RAW_BODY);
    push @bodies, {
      'live' => $known->(ProjectNameHelpers::gp($ctx->{spec}, 'body'), $raw,
        (ProjectNameUtilities::in_memory($raw) ? $raw->data : undef)),
      'type' => (defined $media && !ref $media ? $media : undef),
      'sized' => 1,
    };
  }

  # An encoded multipart body, and a form body that carries a file.
  my $fields = ProjectNameHelpers::gp($body, 'fields');
  my $files = Voxgig::Struct::islist($fields)
    && grep { ProjectNameHelpers::is_true(ProjectNameHelpers::gp($_, 'binary')) } @$fields;
  if (defined $kind && ('multipart' eq $kind || ('form' eq $kind && $files))) {
    my $type = ProjectNameUtilities::header_value(
      ProjectNameHelpers::gp($ctx->{spec}, 'headers'), 'content-type');
    push @bodies, {
      'live' => $known->(ProjectNameHelpers::gp($ctx->{spec}, 'body')),
      'type' => (length $type ? $type : undef),
      'sized' => 1,
    };
  }

  my $response = $ctx->{response};
  if (Voxgig::Struct::ismap($response)) {
    my $type = ProjectNameUtilities::header_value($response->{headers}, 'content-type');
    if (untaken_link($ctx) || ProjectNameUtilities::is_binary_response($ctx->{point}, $type)) {
      my $text = ref $ctx->{result} ? $ctx->{result}{text} : undef;
      push @bodies, { 'live' => $known->($response->{body}, $text),
        'type' => (length $type ? $type : undef), 'sized' => 0 };
    }
  }

  return [ grep { @{ $_->{live} } } @bodies ];
}

# What a link states for itself is a secret of its call once the link is taken, so
# the text of the answer that holds the link is not shown before.
sub untaken_link {
  my ($ctx) = @_;
  return defined((ProjectNameUtilities::call_transfer($ctx) || {})->{answered})
    && ref $ctx->{result} && !defined $ctx->{result}{body} ? 1 : 0;
}

# The same reference, or a scalar equal to it.
sub same_body {
  my ($live, $val) = @_;
  if (ref $live && ref $val) {
    return Scalar::Util::refaddr($live) == Scalar::Util::refaddr($val) ? 1 : 0;
  }
  return (!ref $live && !ref $val && $live eq $val) ? 1 : 0;
}

# A filehandle, open or closed, or an object that reads like one.
sub is_stream {
  my ($val) = @_;
  return 0 unless ref $val;
  my $type = Scalar::Util::reftype($val) // '';
  return 1 if 'GLOB' eq $type || 'IO' eq $type;
  return (Scalar::Util::blessed($val) && $val->can('read')) ? 1 : 0;
}

# The bytes a string is sent as: a character string goes as UTF-8.
sub byte_length {
  my ($text) = @_;
  return length $text unless utf8::is_utf8($text);
  my $bytes = "$text";
  utf8::encode($bytes);
  return length $bytes;
}

# Bytes are described, never copied (ADR-006): the kind, and the size and
# media type where they are known. A string is bytes only as a live body;
# a filehandle is read once, so it is a stream.
sub describe_binary {
  my ($val, $bins) = @_;
  my ($live, $bin);
  for my $one (@$bins) {
    ($live) = grep { same_body($_, $val) } @{ $one->{live} };
    if (defined $live) { $bin = $one; last }
  }
  my $desc;
  if (!ref $val) {
    if (defined $live) {
      $desc = { $BINARY => 'bytes' };
      $desc->{size} = byte_length($live) if $bin->{sized};
    }
  }
  elsif (is_stream($val)) {
    $desc = { $BINARY => 'stream' };
  }
  $desc->{type} = $bin->{type} if $desc && defined $live && defined $bin->{type};
  return $desc;
}

# A plain-data copy of what is about to leave: TO_JSON is honoured (an
# entity gives its data, a context its record), coderefs are dropped,
# cycles are cut, and no live object is shared with the copy - masking the
# copy must never mask the pipeline's own spec. Any other blessed hash
# copies as its fields; the error keeps its context out of them.
sub snapshot {
  my ($cfg, $bin, $val, $key, $depth, $seen) = @_;
  return $val unless defined $val;

  if (!ref $val) {
    return mask_value($cfg, "$val") if sensitive_key($cfg, $key);
    return describe_binary($val, $bin) // clean_string($cfg, $val);
  }

  if (Voxgig::Struct::is_jbool($val) || Voxgig::Struct::is_jnull($val) || Voxgig::Struct::is_none($val)) {
    return sensitive_key($cfg, $key) ? $cfg->{mask} : $val;
  }

  if (is_stream($val)) {
    return sensitive_key($cfg, $key) ? $cfg->{mask} : describe_binary($val, $bin);
  }

  my $type = Scalar::Util::reftype($val) // '';
  return $DROP unless 'HASH' eq $type || 'ARRAY' eq $type;

  my $addr = Scalar::Util::refaddr($val);
  return $CIRCULAR if $depth >= $MAXDEPTH || $seen->{$addr};
  return $cfg->{mask} if sensitive_key($cfg, $key);

  $seen->{$addr} = 1;
  my $out;
  if ('ARRAY' eq $type) {
    $out = [];
    for (my $i = 0; $i < @$val; $i++) {
      my $v = snapshot($cfg, $bin, $val->[$i], "$i", $depth + 1, $seen);
      push @$out, $v unless _dropped($v);
    }
  }
  elsif (Scalar::Util::blessed($val) && $val->isa('ProjectNameError')) {
    $out = plain($cfg, $bin, $val, $depth, $seen);
    $out->{message} = clean_string($cfg, defined $val->{msg} ? "$val->{msg}" : '');
  }
  elsif (Scalar::Util::blessed($val) && $val->can('TO_JSON')) {
    my $json = eval { $val->TO_JSON };
    $out = $@ ? plain($cfg, $bin, $val, $depth, $seen)
      : snapshot($cfg, $bin, $json, $key, $depth + 1, $seen);
  }
  else {
    $out = plain($cfg, $bin, $val, $depth, $seen);
  }
  delete $seen->{$addr};
  return $out;
}

sub plain {
  my ($cfg, $bin, $val, $depth, $seen) = @_;
  my $out = {};
  for my $k (sort keys %$val) {
    my $v = snapshot($cfg, $bin, $val->{$k}, $k, $depth + 1, $seen);
    $out->{ clean_name($cfg, $out, $k) } = $v unless _dropped($v);
  }
  return $out;
}

# A registered value used as a property name is masked like any other
# string; names that mask alike take a counter, so none is lost. Callers
# visit keys sorted, so the counters are stable.
sub clean_name {
  my ($cfg, $out, $key) = @_;
  my $name = clean_string($cfg, $key);
  return $name if $name eq $key || !exists $out->{$name};
  my $i = 1;
  $i++ while exists $out->{"$name#$i"};
  return "$name#$i";
}

# Clean a value on its way out. A string is redacted; an SDK error is
# redacted IN PLACE (it is about to be thrown, and its identity matters to
# the caller); anything else comes back as a masked plain-data copy.
# (ProjectNameContext|undef $ctx, Any $val) -> Any
sub clean {
  my ($ctx, $val) = @_;
  return $val unless defined $val && config($ctx)->{active};

  my $cfg = call_config($ctx);
  return clean_string($cfg, $val) unless ref $val;

  my $bin = binary_bodies($ctx);

  if (Scalar::Util::blessed($val) && $val->isa('ProjectNameError')) {
    $val->{msg} = clean_string($cfg, "$val->{msg}") if defined $val->{msg};
    for my $k (sort keys %$val) {
      next if 'msg' eq $k;
      my $v = $val->{$k};
      if (defined $v && !ref $v) {
        $v = sensitive_key($cfg, $k) ? mask_value($cfg, "$v") : clean_string($cfg, $v);
      }
      elsif (ref $v && ((Scalar::Util::reftype($v) // '') =~ /\A(?:HASH|ARRAY)\z/ || is_stream($v))) {
        $v = snapshot($cfg, $bin, $v, $k, 1, {});
      }
      my $name = clean_string($cfg, $k);
      delete $val->{$k} if $name ne $k;
      $val->{ $name eq $k ? $k : clean_name($cfg, $val, $k) } = $v;
    }
    return $val;
  }

  my $out = snapshot($cfg, $bin, $val, undef, 0, {});
  return _dropped($out) ? undef : $out;
}

# Every scalar under a sensitive name, at any depth and of any shape: a
# credential mistyped as a map or a number is still a credential, and the
# validation error that rejects it quotes it.
# (ProjectNameContext|undef $ctx, Any $val, Str|undef $under, Int|undef $depth, HashRef|undef $seen) -> undef
sub add_sensitive {
  my ($ctx, $val, $under, $depth, $seen) = @_;
  $depth //= 0;
  $seen //= {};
  return if !defined $val || $depth >= $MAXDEPTH;
  if (!ref $val) {
    $under and add($ctx, $_) for "$val", ProjectNameHelpers::wire_text($val);
    return;
  }
  my $type = Scalar::Util::reftype($val) // '';
  return unless 'HASH' eq $type || 'ARRAY' eq $type;
  return if $seen->{ Scalar::Util::refaddr($val) }++;
  if ('HASH' eq $type) {
    add_sensitive($ctx, $val->{$_}, $under || key($ctx, $_), $depth + 1, $seen) for keys %$val;
  }
  else {
    add_sensitive($ctx, $_, $under, $depth + 1, $seen) for @$val;
  }
  return;
}

# A feature's name is not a field name: only the sensitive names inside its
# settings count, so `secrets` does not make every setting a secret. The test
# feature's entity data holds no credential, and nor do rbac's rules, keyed by
# entity and operation names.
# (ProjectNameContext|undef $ctx, HashRef $opts) -> undef
sub add_options {
  my ($ctx, $opts) = @_;
  my %scan = %$opts;
  my $feature = delete $scan{feature};
  add_sensitive($ctx, \%scan);
  my @blocks = Voxgig::Struct::ismap($feature)
    ? map { [$_, $feature->{$_}] } sort keys %$feature
    : Voxgig::Struct::islist($feature)
    ? map { [Voxgig::Struct::ismap($_) ? $_->{name} : undef, $_] } @$feature
    : ([undef, $feature]);
  add_sensitive($ctx, plain_settings($_->[1], $_->[0])) for @blocks;
  return;
}

sub plain_settings {
  my ($block, $name) = @_;
  return $block unless Voxgig::Struct::ismap($block);
  my %copy = %$block;
  delete $copy{entity};
  delete $copy{rules} if defined $name && 'rbac' eq $name;
  return \%copy;
}

# Is this key name sensitive under the context's clean configuration?
# (ProjectNameContext|undef $ctx, Any $key) -> Bool
sub key {
  my ($ctx, $key) = @_;
  return sensitive_key(config($ctx), $key);
}

# Whether a named value is a secret: by its name, or since clean would mask what
# it holds. Answered with clean off too: a redirect asks, not a diagnostic.
# (ProjectNameContext|undef $ctx, Any $key, Any $value) -> Bool
sub secret {
  my ($ctx, $key, $value) = @_;
  my $cfg = call_config($ctx);
  return 1 if sensitive_key($cfg, $key);
  return defined $value && !ref $value && "$value" ne clean_string($cfg, $value) ? 1 : 0;
}

package ProjectNameUtilities;

our %REGISTRY;

# (ProjectNameContext|undef $ctx, Any $val) -> Any
$REGISTRY{clean} = sub {
  my ($ctx, $val) = @_;
  return ProjectNameCleanSupport::clean($ctx, $val);
};

# (ProjectNameContext|undef $ctx, Any $value) -> undef
$REGISTRY{clean_add} = sub {
  my ($ctx, $value) = @_;
  return ProjectNameCleanSupport::add($ctx, $value);
};

# (ProjectNameContext|undef $ctx, Any $value) -> undef
$REGISTRY{clean_add_call} = sub {
  my ($ctx, $value) = @_;
  return ProjectNameCleanSupport::add_call($ctx, $value);
};

# (ProjectNameContext|undef $ctx, Any $key, Any $value) -> Bool
$REGISTRY{clean_secret} = sub {
  my ($ctx, $key, $value) = @_;
  return ProjectNameCleanSupport::secret($ctx, $key, $value);
};

1;
