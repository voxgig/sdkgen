# ProjectName SDK binary feature: the uploads in numbered parts that this SDK has
#
# What the requests of a shared case hold, by the model of each upload.

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use List::Util ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/corpus_support.pm"));

package ProjectNameBinaryUploads;

my $CONFIG = $ProjectNameBinarySupport::CONFIG;
our $ACCESSOR = ProjectNameBinarySupport::accessors($ProjectNameBinarySupport::PROBE);

# Whether the API's own signature holds a hash of the body, which a form has none of.
my @signed = @{ (($CONFIG->{schemes} || [])->[0] || {})->{hmac} || {} }{qw(sign value)};
our $HASHES = grep { 'bodyhash' eq ($_ // '') } map { ref $_ ? @$_ : $_ } @signed;

our @ROLES = qw(part complete abort held);

sub entity_of {
  my ($client, $entity) = @_;
  my $accessor = $ACCESSOR->{$entity};
  return $client->$accessor();
}

sub facts_of { return $CONFIG->{entity}{ $_[0] }{session} }

sub texts_of {
  my ($item) = @_;
  return ref $item ? map { $item->{$_} } sort keys %$item : grep { defined } $item;
}

sub inside {
  my ($from, $path) = @_;
  $from = Voxgig::Struct::ismap($from) ? $from->{$_} : undef for split /\./, $path;
  return $from;
}

sub part_size { return $_[0]{file}{part} // $_[0]{file}{parts}[0] }

sub arguments_of {
  my ($point) = @_;
  return map { @{ ($point->{args} || {})->{$_} || [] } } qw(params query header cookie);
}

# The names of what a load is to be given, which the model's facts leave out.
sub arguments_for {
  my ($entity, $role) = @_;
  return () if 'load' ne $role;
  return map { $_->{name} } map { arguments_of($_) } points_of($entity, { op => $role });
}

sub key_of {
  my $id = $CONFIG->{entity}{ $_[0] }{id} || {};
  my $name = $id->{name} // 'id';
  return { name => $name, field => $id->{field} // $name };
}

sub operations {
  my @ops = @{ facts_of($_[0]) }{@ROLES};
  return grep { defined } @ops;
}

sub points_of {
  my ($own, $op) = @_;
  my $points = ($CONFIG->{entity}{ $op->{entity} // $own }{op}{ $op->{op} } || {})->{points} || [];
  return grep { ($op->{action} // '') eq (ProjectNameBinarySupport::action_of($_) // '') } @$points;
}

sub kind_of {
  my ($entity) = @_;
  my ($part, $complete, $abort, $held, $loads) = @{ facts_of($entity) }{qw(part complete abort held loads)};
  my $stated = join ',', texts_of($part->{fields}), texts_of(($complete || {})->{item}),
    texts_of(($complete || {})->{fields});
  my $linked = 'link' eq $part->{bytes}{kind};
  return {
    bytes => $part->{bytes}{kind}, reads => 'load' eq $part->{op}, loads => ProjectNameHelpers::is_true($loads),
    apart => defined $part->{entity} || $part->{op} !~ /\A(?:create|load)\z/,
    complete => defined $complete, made => defined(($complete || {})->{entity}),
    list => defined(($complete || {})->{list}), held => defined $held, abort => defined $abort,
    ranged => 0 <= index($stated, '{range}'),
    plugins => [($stated =~ /\{(?:md5|sha\d+)/ ? 'digest' : ()), ($linked ? 'indirect' : ())],
  };
}

# What the words of a case stand for, beside a signature.
sub words_of {
  my ($entity) = @_;
  my ($part, $complete, $abort) = @{ facts_of($entity) }{qw(part complete abort)};
  my $key = sub {
    my ($op) = @_;
    return ($op->{entity} // $entity) . ".$op->{op}" . (defined $op->{action} ? ":$op->{action}" : '');
  };
  my $first = $part->{first} // 1;
  return {
    API => $ProjectNameBinaryCorpus::ORIGIN{api}, FAR => $ProjectNameBinaryCorpus::ORIGIN{far}, NO => "$first",
    MADE => ($complete || {})->{entity} // $entity, PARTOP => $key->($part),
    WRITEOP => $key->('load' eq $part->{op} ? { %$part, op => 'update' } : $part),
    ENDOP => $key->($complete || { op => 'create' }), OPENOP => $key->({ op => 'create' }),
    LOADOP => $key->({ op => 'load' }), GIVEUP => ($abort || {})->{op}, GIVEACT => ($abort || {})->{action} // '',
    KEY => key_of($entity)->{name}, FIELD => key_of($entity)->{field},
    (map { ("NO$_" => '' . ($first + $_)) } 0 .. 9),
  };
}

# What opens an upload: what its endpoint needs, the size of its parts where the API
# says that, and what of this body another operation requires as well.
sub opening_of {
  my ($entity, $kase) = @_;
  my @ops = operations($entity);
  my %declared = map { ($_->{name} => 1) } map { arguments_of($_) } map { points_of($entity, $_) } @ops;
  my (undef, $opening) = ProjectNameBinarySupport::needs((points_of($entity, { op => 'create' }))[0]);
  $opening->{$_} = "$_-1" for grep { !$declared{$_} } map { @{ $_->{args} || [] } } @ops;
  state_part($entity, $kase, $opening);
  return $opening;
}

# Puts the size of the parts where the API states it, in the session's record.
sub state_part {
  my ($entity, $kase, $record) = @_;
  my $part = (facts_of($entity)->{size} || {})->{part};
  ProjectNameBinarySupport::place($record, $part, part_size($kase)) if ($part // '') =~ /\D/;
  return;
}

# The API's record of an upload.
sub record_of {
  my ($entity, $kase, $id, $given) = @_;
  my $record = {};
  for my $path (grep { !/\{/ } map { texts_of($_->{fields}) } operations($entity)) {
    ProjectNameBinarySupport::place($record, $path, "$id-" . $path =~ s/\W/-/gr);
  }
  state_part($entity, $kase, $record);
  return { %$record, key_of($entity)->{field} => $id, %{ $given || {} } };
}

# What the braces stand for in the nth part, or in the whole file after the last.
sub values_of {
  my ($entity, $kase, $n) = @_;
  my ($size, $parts, $hash) = @{ $kase->{file} }{qw(size parts hash)};
  my ($from, $length) = $n < @$parts ? (List::Util::sum0(@$parts[0 .. $n - 1]), $parts->[$n]) : (0, $size);
  return {
    number => (facts_of($entity)->{part}{first} // 1) + $n, offset => $from, size => $length,
    range => "bytes $from-" . ($from + $length - 1) . "/$size",
    (map { ($_ => $hash->{$_}[$n]) } keys %{ $hash || {} }),
  };
}

# What a text of the model stands for: a value alone in braces keeps its type, and a
# text without braces is a path.
sub value_of {
  my ($text, $values, $from) = @_;
  return inside($from, $text) if $text !~ /\{/;
  my $value = $text =~ /\A\{(\w+)\}\z/ ? $values->{$1} : $text =~ s/\{([\w:]+)\}/$values->{$1} \/\/ '#ANY'/ger;
  return ($value // '#ANY') =~ /#ANY/ ? '#ANY' : $value;
}

# The bytes of the file that a form has under a name.
sub file_in {
  my ($body, $field) = @_;
  my $from = 4 + index $body, "\r\n\r\n", index $body, qq{; name="$field"};
  my $mark = substr $body, 0, index $body, "\r\n";
  return substr $body, $from, index($body, "\r\n$mark", $from) - $from;
}

sub escaped { return $_[0] =~ s/([^A-Za-z0-9_.~-])/sprintf '%%%02X', ord $1/ger }

sub searched {
  my ($query) = @_;
  return { map { my ($name, $value) = split /=/, $_, 2; ($name => $value // '') }
    map { s/\+/ /gr =~ s/%([0-9A-Fa-f]{2})/chr hex $1/ger } split /&/, $query // '' };
}

# Runs with the facts of a case. An operation takes each value whose name begins with `x-`,
# which only a case gives it, in a header, and there each of the case's own arguments too.
sub stating {
  my ($entity, $kase, $what) = @_;
  my $model = $CONFIG->{entity}{$entity};
  my ($session, $id) = @$model{qw(session id)};
  my ($name, $field) = @{ key_of($entity) }{qw(name field)};
  my $given = $kase->{session} || {};
  my $fixed = (($session->{size} || {})->{part} // '') =~ /\D/ ? $session->{size} : { part => part_size($kase) };
  my $facts = { slot => { action => 'whole' }, %{ ProjectNameBinaryCorpus::changed($session, $given) } };
  $facts->{size} = exists $kase->{size} ? $kase->{size} : $fixed;
  delete $facts->{slot} if exists $given->{slot} && !defined $given->{slot};
  delete @$facts{ grep { !defined $facts->{$_} } keys %$facts };
  my @undo;
  for my $role (qw(open load), @ROLES) {
    my $op = $facts->{$role};
    my $fields = ($op || {})->{fields} || {};
    my $args = $kase->{args} || {};
    my %added = map { ($_ => $args->{$_}{$role}) } grep { defined $args->{$_}{$role} } keys %$args;
    # The model names the key of the record, which a case can spell otherwise.
    $facts->{$role} = { %$op, args => [@{ $op->{args} || [] }, sort keys %added],
      fields => { map { ($_ => $fields->{$_} eq $field ? $kase->{key} // $field : $fields->{$_}) } keys %$fields },
    } if $op;
    my %header = ((map { ($_ => $ProjectNameBinarySupport::FALSE) } grep { /\Ax-/ } keys %$fields), %added);
    my @stated = map { +{ name => $_, orig => $_, type => '`$STRING`', kind => 'header', reqd => $header{$_} } }
      sort keys %header;
    for my $point (points_of($entity, $op || { op => 'open' eq $role ? 'create' : $role })) {
      my $held = $point->{args};
      push @undo, sub { $point->{args} = $held };
      $point->{args} = { %{ $held || {} }, header => [@{ ($held || {})->{header} || [] }, @stated] };
    }
  }
  $model->{session} = $facts;
  $model->{id} = { name => $name, field => $kase->{key} // $field };
  my @out;
  my $done = eval { @out = $what->(); 1 };
  my $err = $@;
  $_->() for reverse @undo;
  @$model{qw(session id)} = ($session, $id);
  die $err unless $done;
  return @out;
}

sub uploads_for {
  my ($kase) = @_;
  my $upload = $kase->{upload} || {};
  my @out;
  for my $entity (grep { 'parts' eq ((facts_of($_) || {})->{dialect} // '') } sort keys %$ACCESSOR) {
    my $kind = kind_of($entity);
    next if grep { !ProjectNameBinarySupport::has($_) } @{ $kind->{plugins} };
    push @out, $entity unless grep {
      my ($name, $want) = ($_, $upload->{$_});
      my $is = $kind->{$name};
      !grep { Voxgig::Struct::is_jbool($_) ? ProjectNameHelpers::is_true($_) == ($is ? 1 : 0) : "$_" eq ($is // '') }
        'ARRAY' eq ref $want ? @$want : $want;
    } keys %$upload;
  }
  return @out;
}

1;
