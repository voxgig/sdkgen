#!perl
# ProjectName SDK binary feature: the shared cases of a file that an entity sends in numbered parts
#
# Each runs on every upload of this SDK that it is for, with what it states in place of
# the model's facts.

use strict;
use warnings;
use Test::More;
use FindBin;
use Cwd ();
use Time::HiRes ();

BEGIN { require(Cwd::abs_path("$FindBin::Bin/parts_uploads.pm")) }

my $CORPUS = ProjectNameBinaryCorpus::corpus();
plan skip_all => 'test.json corpus not found' unless defined $CORPUS;

sub missing {
  my ($kase) = @_;
  return ProjectNameBinaryCorpus::lacks_of($kase, 'session-parts')
    // (ProjectNameBinaryUploads::uploads_for($kase) ? undef
      : 'an upload like ' . ProjectNameBinaryCorpus::shown($kase->{upload} || {}));
}

sub run {
  my ($raw) = @_;
  my $stated = ProjectNameBinaryCorpus::filled_in($raw, 0, {});
  return map {
    my $entity = $_;
    my @found = ProjectNameBinaryUploads::stating($entity, $stated, sub {
      my $words = ProjectNameBinaryUploads::words_of($entity);
      my $kase = { %{ ProjectNameBinaryCorpus::filled_in($raw, int(Time::HiRes::time()), $words) },
        origin => \%ProjectNameBinaryCorpus::ORIGIN };
      return ProjectNameBinaryPartsWorld->on($kase, $entity)->run;
    });
    map { "$_ ($entity)" } @found;
  } ProjectNameBinaryUploads::uploads_for($stated);
}

ProjectNameBinaryCorpus::run_section($CORPUS, 'parts', missing => \&missing, run => \&run);
done_testing();


package ProjectNameBinaryPartsWorld;

BEGIN {
  our @ISA = ('ProjectNameBinaryCorpusWorld');
  no strict 'refs';
  *$_ = \&{"ProjectNameBinaryCorpus::$_"} for qw(differs changed shown);
}

# A case on one upload. `uploads` is how many the API has opened, `records` its record of each
# by its key, and `record` that of the one which the entity stands for. `entries` is what a
# completion is to list of each part, `asked` how many parts were asked for, and `url` the
# link of the last. `before` is what the upload's entity held before a send, and `made`
# what it is to hold, or answer, after it.
sub on {
  my ($class, $kase, $entity) = @_;
  my $form = 'form' eq ProjectNameBinaryUploads::kind_of($entity)->{bytes};
  return $class->new($kase, entity => $entity, open => $form && $ProjectNameBinaryUploads::HASHES,
    opening => ProjectNameBinaryUploads::opening_of($entity, $kase), uploads => 0, records => {}, record => undef,
    entries => [], asked => 0, url => '', before => undef, made => undef);
}

sub _facts { return ProjectNameBinaryUploads::facts_of($_[0]{entity}) }
sub _key { return ProjectNameBinaryUploads::key_of($_[1] // $_[0]{entity}) }
sub _values { return ProjectNameBinaryUploads::values_of(@{ $_[0] }{qw(entity kase)}, $_[1]) }

# What a request is to give its endpoint, by the model's names.
sub args_of {
  my ($self, $role, $n) = @_;
  my ($opening, $record) = @$self{qw(opening record)};
  my $op = $self->_facts->{$role} || {};
  my $key = $self->_key;
  my @names = $op->{args} ? @{ $op->{args} } : ProjectNameBinaryUploads::arguments_for($self->{entity}, $role);
  my %args = map { ($_ => $opening->{$_}) } 'open' eq $role ? keys %$opening : @names;
  my %text = map { ($_ => 1) } @{ $op->{text} || [] };
  for my $name (keys %{ $op->{fields} || {} }) {
    my $value = ProjectNameBinaryUploads::value_of($op->{fields}{$name}, $self->_values($n), $record);
    $args{$name} = defined $value && $text{$name} ? "$value" : $value;
  }
  $args{ $key->{name} } = ($record || {})->{ $key->{field} } if !defined $op->{entity} && 'open' ne $role;
  my $count = @{ $self->{kase}{file}{parts} };
  $args{ $op->{list} } = [grep { defined } @{ $self->{entries} }[0 .. $count - 1]]
    if 'complete' eq $role && defined $op->{list};
  return { map { ($_ => $args{$_}) } grep { defined $args{$_} } keys %args };
}

# The endpoint that a request is for: the one that asks for the most of what it is given.
sub point_of {
  my ($self, $role, $args) = @_;
  my $op = $self->_facts->{$role} || { op => 'open' eq $role ? 'create' : $role };
  my $asks = sub { @{ ($_[0]{select} || {})->{exist} || [] } };
  my ($point) = sort { $asks->($b) <=> $asks->($a) } grep { !grep { !defined $args->{$_} } $asks->($_) }
    ProjectNameBinaryUploads::points_of($self->{entity}, $op);
  return $point;
}

sub check {
  my ($self, $want, $got) = @_;
  my $role = 'ask' eq $want->{op} ? 'part' : $want->{op};
  my $n = $want->{part} // @{ $self->{kase}{file}{parts} };
  my $values = $self->_values($n);
  my $is_part = sub {
    my ($bytes) = @_;
    $self->note(wire => 'its ' . length($bytes) . " byte(s) are not part $n")
      if $bytes ne $self->bytes_of({ from => $values->{offset}, size => $values->{size} });
  };
  if ('leg' eq $role) {
    $self->note(wire => differs({ url => $got->{url}, method => $got->{method} },
      { url => $self->{url}, method => 'PUT' }, 'it'));
    $is_part->($got->{body});
    return 1;
  }
  my $args = $self->args_of($role, $n);
  my $point = $self->point_of($role, $args) || {};
  my @parts = @{ $point->{parts} || [] };
  my ($url, $query) = split /\?/, $got->{url}, 2;
  my @path = map { /\A\{(.+)\}\z/ ? ProjectNameBinaryUploads::escaped($args->{$1} // '') : $_ } @parts;
  $self->note(wire => differs({ method => $got->{method}, url => $url }, { method => $point->{method},
    url => join '/', $ProjectNameBinaryCorpus::ORIGIN{api}, @path }, 'it'));

  my ($kind, $field) = @{ $self->_facts->{part}{bytes} }{qw(kind field)};
  $is_part->('raw' eq $kind ? $got->{body} : ProjectNameBinaryUploads::file_in($got->{body}, $field)) if 'part' eq $want->{op};
  my $typed = '' ne $got->{body} && ($got->{headers}{'content-type'} // '') =~ m{\Aapplication/json};
  my $json = $typed ? Voxgig::Struct::parse_json($got->{body}) : {};
  my $searched = ProjectNameBinaryUploads::searched($query);
  my %placed = map { ($_ => 1) } @parts;
  for my $name (grep { !$placed{"{$_}"} } sort keys %$args) {
    my ($asked, $header) = map {
      my ($arg) = grep { $name eq $_->{name} } @{ ($point->{args} || {})->{$_} || [] };
      $arg;
    } qw(query header);
    my $is = $asked ? $searched->{ $asked->{orig} // $name }
      : $header ? $got->{headers}{ lc($header->{orig} // $name) } : $json->{$name};
    my $value = $args->{$name};
    next if !ref $value && '#ANY' eq "$value" ? defined $is
      : defined $is && shown($is) eq shown($asked || $header ? "$value" : $value);
    $self->note(wire => "its $name is " . shown($is) . ', not ' . shown($value));
  }
  return 0;
}

# The headers that state a part's tag, which the completion is to list.
sub _tags {
  my ($self, $n) = @_;
  return { map { (substr($_, 7) => qq{"tag-$n"}) } grep { /\Aheader:/ }
    ProjectNameBinaryUploads::texts_of(($self->_facts->{complete} || {})->{item}) };
}

# What the API answers, where the case does not say it: a part with values for the
# completion to list, which a link's bytes are answered with in part.
sub reply {
  my ($self, $req, $res) = @_;
  my ($given, $status, $body) = @$res{qw(record status body)};
  return $res if !defined $given && (defined $status || defined $body);
  my ($entity, $kase) = @$self{qw(entity kase)};
  my $role = 'ask' eq $req->{op} ? 'part' : $req->{op};
  return { headers => $self->_tags($self->{asked}) } if 'leg' eq $role;

  my $point = $self->point_of($role, 'open' eq $role ? $self->{opening} : $self->args_of($role, $req->{part} // 0));
  my $headers = $res->{headers} || {};
  if ('open' eq $role) {
    @$self{qw(entries made)} = ([], undef);
    $self->{record} = ProjectNameBinaryUploads::record_of($entity, $kase, 'up-' . ++$self->{uploads}, $given);
  }
  elsif ('load' eq $role) {
    my $key = $self->{record}{ $self->_key->{field} };
    $self->{record} = { %{ $self->{opening} },
      %{ ProjectNameBinaryUploads::record_of($entity, $kase, $key, $given) } };
  }
  elsif ('complete' eq $role) {
    my $other = $self->_facts->{complete}{entity};
    my $made = defined $other ? { $self->_key($other)->{field} => 'made-1' } : $self->{record};
    $self->{made} = changed({ %$made, title => 'finished' }, $given || {});
    return { %$res, %{ ProjectNameBinaryCorpus::recorded($point, $self->{made}, $headers) } };
  }
  return $self->_part_reply($req, $point) if 'part' eq $role;
  my $told = 'held' eq $role ? $given // $self->_listed($res->{parts}) : $self->{record};
  return ProjectNameBinaryCorpus::recorded($point, $told, $headers);
}

# The API lists its parts in records of its own, with their tags bare of quotes. It
# gives the number of each only where the completion lists nothing.
sub _listed {
  my ($self, $parts) = @_;
  my $lists = defined(($self->_facts->{complete} || {})->{list});
  my $bare = sub { defined $_[0] && !ref $_[0] && $_[0] =~ /\A"(.*)"\z/s ? $1 : $_[0] };
  return [map {
    my $entry = $self->{entries}[$_];
    !$lists ? +{ no => $self->_values($_)->{number} }
      : 'HASH' eq ref $entry ? +{ map { ($_ => $bare->($entry->{$_})) } keys %$entry } : +{ tag => $bare->($entry) };
  } @$parts];
}

sub _part_reply {
  my ($self, $req, $point) = @_;
  my ($part, $complete) = @{ $self->_facts }{qw(part complete)};
  my $item = ($complete || {})->{item};
  my $ends = !$complete && !defined $part->{entity};
  my $n = ++$self->{asked};
  my $record = { ($ends ? %{ $self->{record} } : (id => "part-$n")), note => "n$n" };
  ProjectNameBinarySupport::place($record, $_, "value-$n")
    for grep { !/[{:]/ && 'id' ne $_ } ProjectNameBinaryUploads::texts_of($item);
  my $headers = $self->_tags($n);
  my $at = sub {
    my ($path) = @_;
    return $path =~ /\Aheader:(.*)\z/s ? $headers->{$1}
      : ProjectNameBinaryUploads::value_of($path, $self->_values($req->{part}), $record);
  };
  $self->{entries}[ $req->{part} ] = !defined $item ? { %$record }
    : ref $item ? { map { ($_ => $at->($item->{$_})) } keys %$item } : $at->($item);
  $self->{made} = $record if $ends;
  if ('ask' eq $req->{op}) {
    my ($fact) = grep { 'write' eq $_->{dir} && $part->{bytes}{slot} eq $_->{slot} } @{ $point->{links} };
    $self->{url} = "$ProjectNameBinaryCorpus::ORIGIN{far}/parts/$n?sig=" . ProjectNameBinarySupport::signature($n);
    ProjectNameBinarySupport::place($record, $fact->{url}, $self->{url});
    ProjectNameBinarySupport::place($record, $fact->{expires}, ProjectNameBinarySupport::in_future(3600))
      if defined $fact->{expires};
  }
  return ProjectNameBinaryCorpus::recorded($point, $record, $headers);
}

sub _entity {
  my ($self) = @_;
  return ProjectNameBinaryUploads::entity_of(@$self{qw(client entity)});
}

# A new client's entity stands for the upload that there is.
sub start {
  my ($self) = @_;
  $self->{ent} = $self->_entity;
  $self->{ent}->data_set({ %{ $self->{opening} }, %{ $self->{record} } }) if $self->{record};
  return;
}

# In test mode a mock holds records of each entity that an upload's file can go to.
sub mocked {
  my ($self, $one) = @_;
  my @others = ProjectNameHelpers::is_true($one->{empty}) ? ()
    : grep { defined } map { ($_ || {})->{entity} } @{ $self->_facts }{qw(complete slot)};
  return { (map { ($_ => $one->{$_}) } grep { 'empty' ne $_ } keys %$one),
    entity => { map { ($_ => { p1 => {}, p2 => {} }) } @others } };
}

sub call {
  my ($self, $step, $ctrl) = @_;
  my ($do, $give, $match, $data) = @$step{qw(do give match data)};
  my ($opening, $records) = @$self{qw(opening records)};
  my $abort = $self->_facts->{abort};
  my ($name, $field) = @{ $self->_key }{qw(name field)};
  my $named = sub { map { ($_ => $opening->{$_}) } grep { defined $opening->{$_} } @_ };
  $self->{before} = undef;
  # A step can name another upload, by what it loads or by its match.
  my $key = { %{ $give || {} }, %{ $match || {} } }->{$name};
  $self->{record} = { %{ $records->{$key} || {} }, $field => $key } if defined $key && 'open' ne $do;
  my $ent = $self->{ent};
  if ('open' eq $do) {
    $self->{record} = undef;
    $ent->create(changed($opening, $give || {}), $ctrl);
    my $record = $self->{record} ||= $ent->data_get;
    $records->{ $record->{$field} } = $record;
    return undef;
  }
  if ('load' eq $do) {
    my @names = ProjectNameBinaryUploads::arguments_for($self->{entity}, 'load');
    $ent->load({ $named->(@names), $name => $self->{record}{$field}, %{ $give || {} } }, $ctrl);
    return undef;
  }
  if ('give up' eq $do) {
    my ($op, $action, $args) = @$abort{qw(op action args)};
    return $ent->$op({ $named->(@{ $args || [] }), (defined $action ? ('$action' => $action) : ()) }, $ctrl);
  }
  return $self->{client}->binary->abort($self->{token}, $ctrl) if 'abort' eq $do;
  $ent = $self->{ent} = $self->_entity->resume(changed($self->{token}, $step->{token})) if defined $step->{token};
  $ent->match_set({ %$opening, %{ $ent->match_get || {} }, %$match }) if defined $match;
  $ent->data_set(changed($ent->data_get, $data)) if defined $data;
  return $self->_send_file($step, $ctrl);
}

# A link is asked for each part before its bytes go, and nothing completes an upload
# that its last part ends.
sub _send_file {
  my ($self, $step, $ctrl) = @_;
  my ($part, $complete) = @{ $self->_facts }{qw(part complete)};
  my $linked = 'link' eq $part->{bytes}{kind};
  my $file = $self->{kase}{file};
  $file->{parts} = $step->{parts} if defined $step->{parts};
  $self->{wire} = [map {
    my ($req, $res) = @$_{qw(req res)};
    my $op = $req->{op};
    my $leg = { req => { op => 'leg', part => $req->{part}, headers => { 'content-type' => '#ANY' } }, res => $res };
    'leg' eq $op ? $leg
      : $linked && 'part' eq $op ? ({ req => { %$req, op => 'ask' } }, $leg)
      : { req => { %$req, op => $linked || 'ask' ne $op ? $op : 'part' }, res => $res };
  } grep { $complete || 'complete' ne $_->{req}{op} } @{ $self->{wire} }];
  my $held = $self->{ent}->data_get;
  my %given = %{ $step->{source} || {} };
  my %named = map { ($_ => delete $given{$_}) } grep { defined $given{$_} } qw(name type);
  my $source = $self->bytes_of({ size => $file->{size}, %given });
  $source = $self->{client}->binary->bytes($source, \%named) if defined $named{name};
  my $answer = $self->{ent}->send($source, $step->{opts}, $ctrl);
  $self->{before} = $held;
  return $answer;
}

sub token { return $_[0]{ent}->token }

# What send() leaves: the token, the entity that it answers, and in test mode the file.
sub outcome {
  my ($self, $out, $got, $token) = @_;
  my ($ent, $entries, $before) = @$self{qw(ent entries before)};
  my ($part, $complete, $slot) = @{ $self->_facts }{qw(part complete slot)};
  my ($sizes, $size) = @{ $self->{kase}{file} }{qw(parts size)};
  my @wrong = exists $out->{token} ? differs($token, $out->{token}, 'the token') : ();
  my $is = sub {
    my ($what, $value, $want) = map { ref $_ ? shown($_) : $_ } @_;
    push @wrong, "$what is " . ($value // 'undef') . ', not ' . ($want // 'undef') if ($value // '') ne ($want // '');
  };
  if (defined(($out->{token} || {})->{offset}) && @$entries) {
    my $went = grep { !$size || $self->_values($_)->{offset} < $token->{offset} } 0 .. $#$sizes;
    my $lists = $went && defined(($complete || {})->{list});
    $is->('what the token lists', $token->{parts}, $lists ? [@$entries[0 .. $went - 1]] : undef);
  }
  if ($before) {
    my $other = ($complete || {})->{entity};
    $is->('the entity that send() answers', $got->get_name, $other // $self->{entity});
    $is->('the record of the upload', $ent->data_get, $before) if defined $other;
    push @wrong, 'send() does not answer its own entity' unless defined $other || $got == $ent;
    my $record = $got->data_get;
    # The entity keeps its record where nothing that it sends answers one.
    my $own = defined $other ? $record : !$complete && defined $part->{entity} ? $before
      : $self->{records}{ $record->{ $self->_key->{field} } // '' };
    if (defined $out->{made}) { $is->('the key of the file', $record->{ $self->_key($other)->{field} }, $out->{made}) }
    else { $is->('the record of the file', $record, $self->{made} || $own) }
  }
  return exists $out->{slot} ? (@wrong, $self->_filed($slot || {}, $out->{slot})) : @wrong;
}

sub _filed {
  my ($self, $slot, $want) = @_;
  my ($mock) = grep { 'test' eq $_->{name} } @{ $self->{client}{features} };
  my $of = $slot->{entity} // $self->{entity};
  my $id = ($want || {})->{id} // ($of eq $self->{entity} ? $self->{ent}->data_get->{ $self->_key->{field} } : 'p1');
  my $held = $mock->slots->{$of}{$id}{ $slot->{action} // '' };
  return defined $held ? ('the slot holds a file') : () unless defined $want;
  return differs($held, { map { ($_ => $want->{$_}) } grep { 'id' ne $_ } keys %$want }, 'the file in the slot');
}
