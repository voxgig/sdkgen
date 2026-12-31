# ProjectName SDK utility: plain

use strict;
use warnings;

use B ();
use File::Basename ();
use Cwd ();
use Scalar::Util ();
use overload ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));
require(Cwd::abs_path("$__dir/media.pm"));
require(Cwd::abs_path("$__dir/binary.pm"));
require(Cwd::abs_path("$__dir/make_url.pm"));

package ProjectNameUtilities;

# A program may nest its values deeper than Perl expects calls to go.
no warnings 'recursion';

# The struct library's own booleans, null and marks.
my %OWN = map { ("Voxgig::Struct::$_" => 1) } qw(Bool Null None Sentinel);

# A number's text as JSON has it.
my $NUMBER = qr/\A-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][-+]?[0-9]+)?\z/;

# An object can give a new one of its kind without end.
my $DEEPEST = 10_000;

# Stands where a value holds itself, so that no later walk runs on and on.
my $LOOP = Voxgig::Struct::_make_sentinel('a circular reference');

# What a program passes, as the values JSON has, or the same reference where
# nothing in it changes. A value JSON has no form for stays, and so does what a
# file slot takes, but in a body an object with a `read` is what it holds.
# (Any $val, Bool $body) -> Any
sub plain {
  my ($val, $body) = @_;
  return ref $val ? _plain_in($val, { body => $body, depth => 0, loops => 0 }) : $val;
}

# A program's options, with the booleans of a JSON module as the struct library's.
# An object among them, such as a logger, stays.
# (Any $val) -> Any
sub own_bools {
  my ($val) = @_;
  return ref $val ? _plain_in($val, { bools => 1, depth => 0, loops => 0 }) : $val;
}

# Whether JSON has a value as it is, a few levels of maps and lists included.
# Most of a body is that, so a walk need not remember one.
# (Any $val, Int $levels) -> Bool
sub settled {
  my ($val, $levels) = @_;
  my $type = ref $val;
  return 1 if '' eq $type || ($OWN{$type} && !_same($val, $LOOP));
  $levels //= 4;
  return 0 if 0 == $levels || ('HASH' eq $type ? tied %$val : 'ARRAY' ne $type);
  for my $item (grep { ref } 'HASH' eq $type ? values %$val : @$val) {
    return 0 unless settled($item, $levels - 1);
  }
  return 1;
}

# `met` holds each reference reached with its form: the mark until that is known,
# and from then on where the form holds a mark, so what a walk gives never
# outgrows what it was given. `odd` says that a value without a form was reached.
# (Ref $val, HashRef $walk) -> Any
sub _plain_in {
  my ($val, $walk) = @_;
  return $val if settled($val);
  my $addr = Scalar::Util::refaddr($val);
  my $met = $walk->{met}{$addr};
  my $known = $met ? $met->[1] : $DEEPEST < $walk->{depth} || _same($val, $LOOP) ? $LOOP : undef;
  if (_same($known, $LOOP)) {
    $walk->{loops}++;
    $walk->{odd} = 1;
  }
  return $known if $met || ref $known;
  my $node = 'HASH' eq ref $val ? \&_plain_map : 'ARRAY' eq ref $val ? \&_plain_list : undef;
  if (!$node && _kept($val, $walk->{body})) {
    $walk->{odd} = 1;
    return $val;
  }
  $met = $walk->{met}{$addr} = [$val, $LOOP];
  my $before = $walk->{loops};
  $walk->{depth}++ unless $node;
  my $form = ($node || \&_plain_object)->($val, $walk);
  $walk->{depth}-- unless $node;
  $met->[1] = $form if $before == $walk->{loops};
  return $form;
}

sub _plain_object {
  my ($val, $walk) = @_;
  my $form = $walk->{bools} ? json_bool($val) // $val : _form($val);
  return $form unless ref $form;
  return _plain_in($form, $walk) unless _same($form, $val);
  $walk->{odd} = 1;
  return $val;
}

sub _plain_list {
  my ($val, $walk) = @_;
  my $out;
  for my $at (grep { ref $val->[$_] } 0 .. $#$val) {
    my $form = _plain_in($val->[$at], $walk);
    ($out ||= [@$val])->[$at] = $form unless _same($form, $val->[$at]);
  }
  return $out || $val;
}

# A tied hash keeps its order, and one whose names the struct library cannot
# ask for is copied into one it can. Another is read in the order of its names, so
# that a refusal names the same value each time.
sub _plain_map {
  my ($val, $walk) = @_;
  my $tie = tied %$val;
  my @names = $tie ? keys %$val : sort keys %$val;
  my %news;
  for my $name (grep { ref $val->{$_} } @names) {
    my $form = _plain_in($val->{$name}, $walk);
    $news{$name} = $form unless _same($form, $val->{$name});
  }
  return $val unless %news || ($tie && !$tie->can('Keys'));
  return { %$val, %news } unless $tie;
  return Voxgig::Struct::jm(map { ($_ => exists $news{$_} ? $news{$_} : $val->{$_}) } @names);
}

# Compared by address, since an object may overload the comparison.
sub _same {
  my ($one, $two) = @_;
  return ref $one && ref $two && Scalar::Util::refaddr($one) == Scalar::Util::refaddr($two) ? 1 : 0;
}

# Whether a value goes on as it is: one of the struct library's own, a handle, a
# source, or, outside a body, an object to read from.
# (Ref $val, Bool $body) -> Bool
sub _kept {
  my ($val, $body) = @_;
  return 1 if $OWN{ ref $val } || is_source($val);
  return is_stream_value($val) && !($body && Voxgig::Struct::isnode($val)) ? 1 : 0;
}

# One step from a value towards JSON's, or the same reference where there is none.
# (Ref $val) -> Any
sub _form {
  my ($val) = @_;
  my $bool = json_bool($val);
  return $bool if defined $bool;
  return $val unless Scalar::Util::blessed($val);

  if ($val->can('TO_JSON')) {
    my $json = $val->TO_JSON;
    return $json unless _same($json, $val);
  }
  return _number($val) if _is_number($val);
  return _iso_text($val) if _is_date($val);
  return [sort { "$a" cmp "$b" } $val->members]
    if grep { $val->isa($_) } qw(Set::Object Set::Scalar Set::Tiny);
  my $text = _own_text($val);
  return $text if defined $text;
  if (my $number = overload::Method($val, '0+')) {
    return 0 + $number->($val, undef, '');
  }
  my $type = Scalar::Util::reftype($val);
  return [@$val] if overload::Method($val, '@{}');
  return { %$val } if 'HASH' eq $type || overload::Method($val, '%{}');
  return 'ARRAY' eq $type ? [@$val] : $val;
}

# A boolean as Perl's JSON modules have it, \1 and \0 among them, as the struct
# library's own. Undef for any other value.
# (Any $val) -> Voxgig::Struct::Bool|undef
sub json_bool {
  my ($val) = @_;
  my $class = Scalar::Util::blessed($val);
  return undef if 'SCALAR' ne (Scalar::Util::reftype($val) // '')
    || (defined $class && $class !~ /(?:\A|::)(?:Boolean|boolean|_Bool)\z/);
  return defined $$val && $$val =~ /\A[01]\z/ ? Voxgig::Struct::jbool($$val) : undef;
}

# The text an object's class gives it. Undef where that is the address Perl gives.
# (Ref $val) -> Str|undef
sub _own_text {
  my ($val) = @_;
  my $text = overload::Method($val, '""') ? "$val" : undef;
  return defined $text && $text ne overload::StrVal($val) ? $text : undef;
}

sub _is_date {
  my ($val) = @_;
  return Scalar::Util::blessed($val) && ($val->isa('Time::Piece') || $val->isa('DateTime')) ? 1 : 0;
}

sub _is_number {
  my ($val) = @_;
  my $class = Scalar::Util::blessed($val);
  return defined $class && overload::Method($val, '""')
    && ($class =~ /\AMath::/ || $val->isa('Math::BigInt') || $val->isa('Time::Seconds')) ? 1 : 0;
}

# A number object as Perl's number, where that holds the same value.
sub _number {
  my ($val) = @_;
  my $text = "$val";
  my $number = $text =~ $NUMBER ? 0 + $text : undef;
  return defined $number && "$number" eq $text ? $number : $val;
}

# ISO 8601 text with seconds, a fraction where there is one, and the offset of a
# date that has one.
sub _iso_text {
  my ($val) = @_;
  my $exact = $val->isa('DateTime');
  return "$val" if $exact && $val->can('formatter') && defined $val->formatter;
  my $text = $val->ymd('-') . 'T' . $val->hms(':');
  if ($exact) {
    (my $part = sprintf '%09d', $val->nanosecond) =~ s/(?:000)+\z//;
    $text .= ".$part" if '' ne $part;
    return $text if $val->time_zone->is_floating;
  }
  my $offset = $exact ? $val->offset : $val->tzoffset->seconds;
  return $text . 'Z' unless $offset;
  my $size = abs $offset;
  return $text . sprintf('%s%02d:%02d', $offset < 0 ? '-' : '+', int($size / 3600), int($size / 60) % 60)
    . ($size % 60 ? sprintf(':%02d', $size % 60) : '');
}

# Whether a plain value is a map or a list: a number too big for Perl's is an
# object that holds its digits.
# (Any $val) -> Bool
sub is_plain_node {
  my ($val) = @_;
  return Voxgig::Struct::isnode($val) && !_is_number($val) ? 1 : 0;
}

# Whether a scalar was given as text: one used as a number stays text.
sub _is_text {
  my ($val) = @_;
  return defined $val && !ref $val && B::svref_2object(\$val)->FLAGS & B::SVf_POK() ? 1 : 0;
}

# The simple style of a path or a header: a list's items, or a map's names and
# values in turn.
# (Any $val) -> Any list
sub simple_items {
  my $val = plain($_[0]);
  return grep { ProjectNameHelpers::given($_) } $val unless is_plain_node($val);
  return grep { ProjectNameHelpers::given($_) } @$val if Voxgig::Struct::islist($val);
  return map { ProjectNameHelpers::given($val->{$_}) ? ($_, $val->{$_}) : () }
    @{ Voxgig::Struct::keysof($val) };
}

# Whether a value is a list that holds no list or map.
# (Any $val) -> Bool
sub is_flat {
  my ($val) = @_;
  return is_plain_node($val) && Voxgig::Struct::islist($val) && !grep { is_plain_node($_) } @$val;
}

# Where the first value in an argument that has no text is, and what it is: an item
# goes out by its own, what is deeper as JSON, and in brackets by its own too. A
# number object may have a text and no JSON form.
# (Any $val, ArrayRef[Str] $path, Bool $item, Bool $deep) -> (ArrayRef[Str] $place, Str $kind)|()
sub textless {
  my ($val, $path, $item, $deep) = @_;
  $val = plain($val) unless $item;
  return if _is_number($val) && "$val" !~ /\A[-+]?(?:nan|inf)/i;
  if ($item || is_source($val) || !is_plain_node($val)) {
    my (undef, $found) = _written($val, @$path);
    return $found ? @$found : ();
  }
  my $islist = Voxgig::Struct::islist($val);
  for my $name ($islist ? 0 .. $#$val : @{ Voxgig::Struct::keysof($val) }) {
    my $held = $islist ? $val->[$name] : $val->{$name};
    my @found = textless($held, [@$path, $name], !$deep, $deep);
    return @found if @found;
  }
  return;
}

# Names with their values, from any form that holds them: a hash, an object based
# on one, or a list of pairs, flat or nested. Undef for anything else.
# (Any $val) -> HashRef|undef
sub name_map {
  my ($val) = @_;
  my $out = plain(Scalar::Util::blessed($val) && !_kept($val) ? _held_names($val) : $val);
  return undef if !is_plain_node($out) || _kept($out);
  return $out if Voxgig::Struct::ismap($out);

  my @pairs = @$out && ref $out->[0]
    ? map { 'ARRAY' eq ref $_ && 2 == @$_ ? @$_ : (undef, undef) } @$out : @$out;
  return undef if @pairs % 2
    || grep { 0 == $_ % 2 && (!defined $pairs[$_] || ref $pairs[$_]) } 0 .. $#pairs;
  return _pairs_map(@pairs);
}

# The names an object of a web library holds: a header or a parameter given
# twice has a list of values.
sub _held_names {
  my ($val) = @_;
  if ($val->can('scan')) {
    my @pairs;
    $val->scan(sub { push @pairs, @_[0, 1] });
    return _pairs_map(@pairs);
  }
  for my $name (grep { $val->can($_) } qw(as_hashref_mixed to_hash)) {
    my $held = $val->$name;
    return $held if Voxgig::Struct::ismap($held);
  }
  return $val;
}

# A name given twice holds the list of its values.
# (Any @pairs) -> HashRef
sub _pairs_map {
  my (@pairs) = @_;
  my %held;
  while (my ($name, $val) = splice @pairs, 0, 2) {
    push @{ $held{$name} }, $val;
  }
  return { map { ($_ => 1 == @{ $held{$_} } ? $held{$_}[0] : $held{$_}) } keys %held };
}

# The names and values of a call's own headers, each as the text that goes out. An
# undef stays, since it drops the client's header of its name, and so does a value
# with no text, for the call to refuse.
# (Any $val) -> HashRef|undef
sub header_map {
  my $map = name_map($_[0]);
  return $map unless defined $map && grep { defined && !_is_text($_) } values %$map;
  return { map {
    my $given = $map->{$_};
    ($_ => ProjectNameHelpers::given($given) && !textless($given, []) ? header_text($_, $given) : $given)
  } keys %$map };
}

# (Str $name, Any $val) -> Str
sub header_text {
  my ($name, $val) = @_;
  return join('cookie' eq lc $name ? '; ' : ',', map { ProjectNameHelpers::wire_text($_) } simple_items($val));
}

# Names with their values as the program gave them, read from an object as from a
# hash. Undef for a value that holds no names.
# (Any $val) -> HashRef|undef
sub held_map {
  my ($val) = @_;
  return Voxgig::Struct::ismap($val) ? $val : undef unless Scalar::Util::blessed($val);
  return $val if is_source($val);
  my $held = _kept($val) ? $val : _form(_held_names($val));
  return $held if !Scalar::Util::blessed($held) && Voxgig::Struct::ismap($held);
  return name_map($held) // (Voxgig::Struct::ismap($val) ? { %$val } : undef);
}

# A call's match or data.
# (Any $val) -> HashRef|undef
sub record {
  my $map = held_map($_[0]);
  return defined $map ? plain($map) : undef;
}

# What a reader gets of a match that a handle sends as a call's data: what a file
# or a whole body in it is, never its content.
# (HashRef $match, Str @files) -> HashRef
sub shown_match {
  my ($match, @files) = @_;
  my $out = Voxgig::Struct::clone($match);
  my %held = map { ($_ => 1) } @files, $ProjectNameUtilities::RAW_BODY;
  $out->{$_} = _shown($out->{$_}, $held{$_}) for keys %$out;
  return $out;
}

# (Any $val, Bool $file) -> Any
sub _shown {
  my ($val, $file) = @_;
  return $file && defined $val ? { 'binary$' => 'bytes', size => length ProjectNameBinary::to_bytes($val) } : $val
    unless ref $val;
  return $val->TO_JSON if is_source($val);
  return { 'binary$' => 'stream' } if read_once($val);
  return $val unless is_plain_node($val);
  return [map { _shown($_, $file) } @$val] if Voxgig::Struct::islist($val);
  $val->{$_} = _shown($val->{$_}) for keys %$val;
  return $val;
}

# A raw request's arguments as the pipeline reads them, given as a hash, an
# object or a list: its headers, query and params as hashes, and its method and
# path as text. A query given as text joins the path. The second answer refuses
# an argument that is none of these.
# (Any @given) -> (HashRef, Str|undef)
sub direct_args {
  my (@given) = @_;
  my $given = 1 < @given && 0 == @given % 2 && defined $given[0] && !ref $given[0] ? { @given } : $given[0];
  my $names = ProjectNameHelpers::given($given) ? held_map($given) : {};
  return ({}, 'raw request: takes a map of arguments, got ' . _type($given)) unless defined $names;

  my %args = %$names;
  $args{$_} = ProjectNameHelpers::wire_text(plain($args{$_})) for qw(method path);
  $args{method} = 'GET' if '' eq $args{method};
  for my $name (qw(headers query params)) {
    my $held = delete $args{$name};
    next unless ProjectNameHelpers::given($held);
    $args{$name} = name_map($held);
    next if defined $args{$name};
    my $text = 'query' eq $name ? plain($held) : undef;
    return ({}, qq{raw request: "$name" takes names with their values, got } . _type($held))
      unless _is_text($text);
    $args{path} = _with_query($args{path}, $text);
  }
  return (\%args, undef);
}

# (Str $path, Str $text) -> Str
sub _with_query {
  my ($path, $text) = @_;
  $text =~ s/\A[?&]//;
  return $path if '' eq $text;
  my ($route, $query, $fragment) = part_url($path);
  my $joint = '' eq $query ? '?' : $query =~ /[?&]\z/ ? '' : '&';
  return "$route$query$joint$text$fragment";
}

sub _type {
  my ($val) = @_;
  return Voxgig::Struct::stringify($val) if _same($val, $LOOP);
  return (ref $val) =~ s/\AProjectName(?=\w)//r if is_source($val);
  return ref $val || (_is_text($val) ? 'string' : 'number');
}

# Whether a whole body goes out as its text: a scalar given as text, or an object
# that is text, which a date is not.
# (Any $body, Any $form) -> Bool
sub is_body_text {
  my ($body, $form) = @_;
  return 0 unless _is_text($form);
  return !ref $body || (overload::Method($body, '""') && !_is_date($body)) ? 1 : 0;
}

# A whole body of a type JSON does not know: the transport that sends it decides.
# (Any $form) -> Bool
sub unknown_body {
  my ($form) = @_;
  return 0 if !ref $form || $OWN{ ref $form } || is_source($form) || is_plain_node($form);
  return _is_number($form) && "$form" =~ $NUMBER ? 0 : 1;
}

# A raw body as the SDK's own transport sends it: a stream that is no handle
# whole. The second answer refuses one JSON has no form for.
# (Any $body) -> (Any, Str|undef)
sub sent_body {
  my ($body) = @_;
  return ($body, undef) if !ref $body || 'CODE' eq ref $body
    || grep { $_ eq Scalar::Util::reftype($body) } qw(GLOB IO);
  my $next = chunk_reader($body);
  return $next ? (read_within($next), undef) : json_body($body);
}

# A body's JSON text. The second answer names the first value without a form.
# (Any $body, Str @path) -> (Str|undef, Str|undef)
sub json_body {
  my ($text, $found) = _written(@_);
  return ($text, undef) unless $found;
  my ($place, $kind) = @$found;
  return (undef, 'request body: the value' . (@$place ? ' of "' . join('.', @$place) . '"' : '')
    . " has no JSON form ($kind)");
}

# A value's JSON text, or the place of the first that JSON has no form for, and
# what it is.
# (Any $body, Str @path) -> (Str|undef, [ArrayRef[Str], Str]|undef)
sub _written {
  my ($body, @path) = @_;
  my $walk = { body => 1, depth => 0, loops => 0, path => \@path };
  my $val = ref $body ? _plain_in($body, $walk) : $body;
  my $text = $walk->{odd} ? _json_in($val, $walk) : Voxgig::Struct::jsonify($val, { indent => 0 });
  return defined $walk->{refused} ? (undef, $walk->{refused}) : (ProjectNameHelpers::as_text($text), undef);
}

# The struct library writes a value without a form as null, and a big number as
# the hash that holds it. A refusal is noted, not died with, since a program's
# handler would hear it.
# (Any $val, HashRef $walk) -> Str
sub _json_in {
  my ($val, $walk) = @_;
  return Voxgig::Struct::jsonify($val, { indent => 0 }) if settled($val);
  return "$val" if _is_number($val) && "$val" =~ $NUMBER;

  my $path = $walk->{path};
  if (is_source($val) || !is_plain_node($val)) {
    $walk->{refused} = [$path, _type($val)];
    return 'null';
  }
  my $listed = Voxgig::Struct::islist($val);
  my @texts;
  for my $name ($listed ? 0 .. $#$val : tied %$val ? keys %$val : sort keys %$val) {
    push @$path, $name;
    my $text = _json_in($listed ? $val->[$name] : $val->{$name}, $walk);
    return 'null' if defined $walk->{refused};
    pop @$path;
    push @texts, $listed ? $text : Voxgig::Struct::jsonify("$name", { indent => 0 }) . ":$text";
  }
  my $text = join(',', @texts);
  return $listed ? "[$text]" : "{$text}";
}

# Whether a value can be read a single time, and so not be a part as it is.
# (Any $val) -> Bool
sub read_once {
  my ($val) = @_;
  return 'CODE' eq ref $val || is_stream_value($val) ? 1 : 0;
}

# Names the first field of a form that holds a value without a text, or undef. In
# place of a file, one that can be read once is the encoder's to refuse.
# (HashRef $fields, Bool $files) -> Str|undef
sub form_refusal {
  my ($fields, $files) = @_;
  for my $name (Voxgig::Struct::ismap($fields) ? sort keys %$fields : ()) {
    my $val = plain($fields->{$name});
    my $listed = Voxgig::Struct::islist($val);
    my @items = $listed ? @$val : ($val);
    for my $at (0 .. $#items) {
      my $item = $items[$at];
      next if !ref $item || is_source($item) || ($files ? read_once($item) : defined _own_text($item));
      my (undef, $refused) = json_body($item, $name, $listed ? $at : ());
      return $refused if defined $refused;
    }
  }
  return undef;
}

1;
