#!perl
# ProjectName SDK binary feature: the shared cases of a file that goes by a link
#
# A file that goes by a link which an answer hands out, and one sent in an upload
# session at such a link: calls on a slot's handle.

use strict;
use warnings;
use Test::More;
use FindBin;
use Cwd ();
use Time::HiRes ();

BEGIN { require(Cwd::abs_path("$FindBin::Bin/corpus_support.pm")) }

my $CONFIG = $ProjectNameBinarySupport::CONFIG;
my %SESSION_PLUGIN = (graph => 'session-graph', google => 'session-google', ietf => 'session-rufh',
  tus => 'session-tus');
my @SLOTS = ProjectNameBinarySupport::link_slots(sort keys %SESSION_PLUGIN);
# A link's form takes the encoder that only an SDK with such a body has.
my $FORMS = 'CODE' eq ref(($ProjectNameBinarySupport::PROBE->get_utility->{codec} || {})->{multipart});

my $CORPUS = ProjectNameBinaryCorpus::corpus();
plan skip_all => 'test.json corpus not found' unless defined $CORPUS;

# What the words of a case stand for: `#FAR` for an origin and `#FARHOST` for its host,
# `#SLOTOP` for the key of the slot's own operation, `#LINKOP` for that of the one that
# hands its link out, and `#ENDOP` for that of the one that completes a write.
sub words_of {
  my ($ref, $origin) = @_;
  my %words;
  for my $name (keys %$origin) {
    $words{ uc $name } = $origin->{$name};
    ($words{ uc($name) . 'HOST' }) = $origin->{$name} =~ m{\A[^:]+://([^/:?#]+)};
  }
  my $key = sub {
    my ($op, $action) = @_;
    return "$ref->{entity}." . ($op // '') . ('' eq ($action // '') ? '' : ":$action");
  };
  my $writes = (grep { $ref->{op} eq $_ } qw(create update patch)) ? $ref->{op} : 'update';
  return { %words, SLOTOP => $key->('read' eq $ref->{way} ? 'load' : $writes, $ref->{slot}),
    LINKOP => $key->(@$ref{qw(op action)}), ENDOP => $key->(@{ $ref->{complete} || {} }{qw(op action)}) };
}

# The slot that a case runs on: the first of its kind, by default of one whose link can be
# asked for again, which no operation moves the bytes of. `apart` says whether its own
# operation has another key than the one that hands out its link.
sub slot_of {
  my ($want) = @_;
  for my $ref (@SLOTS) {
    my $words = words_of($ref, {});
    my $apart = $words->{SLOTOP} ne $words->{LINKOP} ? 1 : 0;
    my @direct = ProjectNameBinarySupport::direct_ops(@$ref{qw(entity slot way)});
    return $ref if $want->{way} eq $ref->{way}
      && (defined $want->{kind} ? $want->{kind} eq $ref->{kind} : 'record' ne $ref->{kind})
      && (!defined $want->{method} || $want->{method} eq ($ref->{point}{method} // ''))
      && (defined $want->{direct} ? @direct : !@direct)
      && (!ProjectNameHelpers::is_true($want->{complete}) || $ref->{complete})
      && (!ProjectNameHelpers::is_true($want->{form}) || $FORMS)
      && (!defined $want->{apart} || $apart == (ProjectNameHelpers::is_true($want->{apart}) ? 1 : 0));
  }
  return undef;
}

sub missing {
  my ($kase) = @_;
  my $want = $kase->{slot};
  return ProjectNameBinaryCorpus::lacks_of($kase, 'indirect', $SESSION_PLUGIN{ $want->{session} // '' } // 'indirect')
    // (slot_of($want) ? undef : 'a slot like ' . ProjectNameBinaryCorpus::shown($want));
}

sub run {
  my ($raw) = @_;
  my $origin = { %ProjectNameBinaryCorpus::ORIGIN, %{ $raw->{origin} || {} } };
  my $ref = slot_of($raw->{slot});
  my $now = 1 + int(Time::HiRes::time());
  my $kase = { %{ ProjectNameBinaryCorpus::filled_in($raw, $now, words_of($ref, $origin)) }, origin => $origin };
  my $want = $kase->{slot};
  my @facts = map {
    my $fact = { url => 'link.href', slot => $ref->{slot}, dir => $ref->{way}, session => $want->{session},
      complete => (ProjectNameHelpers::is_true($want->{complete}) ? $ref->{complete} : undef), %$_ };
    +{ map { ($_ => $fact->{$_}) } grep { defined $fact->{$_} } keys %$fact };
  } 'ARRAY' eq ref $kase->{fact} ? @{ $kase->{fact} } : $kase->{fact} || {};
  return ProjectNameBinarySupport::stating($ref, \@facts,
    sub { ProjectNameBinaryLinkWorld->new($kase, ref => $ref, facts => \@facts)->run });
}

for my $name (qw(link session)) {
  ProjectNameBinaryCorpus::run_section($CORPUS, $name, missing => \&missing, run => \&run);
}
done_testing();


# A case runs on a slot of this SDK, with what the model is to say of its links. `links`
# is how many the API gave, and `url` the URL of the last.
package ProjectNameBinaryLinkWorld;

BEGIN { our @ISA = ('ProjectNameBinaryCorpusWorld') }

sub differs { return ProjectNameBinaryCorpus::differs(@_) }

# The point that a request calls: of the link, of a completion, or of the slot's own operation.
sub point_of {
  my ($self, $which) = @_;
  my $ref = $self->{ref};
  return $ref->{point} if 'link' eq ($which // 'link');
  return ProjectNameBinarySupport::completing($ref) if 'complete' eq $which;
  my ($op) = ProjectNameBinarySupport::direct_ops(@$ref{qw(entity slot way)});
  my ($point) = grep { $ref->{slot} eq (ProjectNameBinarySupport::action_of($_) // '') }
    @{ $CONFIG->{entity}{ $ref->{entity} }{op}{$op}{points} };
  return $point;
}

# What the API answers with a record: the case's own, and in it each part of a link where
# the model says that it stands, as the operation's answer holds it.
sub reply {
  my ($self, $req, $res, $got) = @_;
  my ($link, $given) = @$res{qw(link record)};
  return $res unless defined $link || defined $given;
  my $ref = $self->{ref};
  my $point = $self->point_of($req->{op});
  my ($match) = ProjectNameBinarySupport::needs($point);
  my $record = { %$match, id => 'p1', %{ $given || {} } };
  my $headers = {};
  if (defined $link) {
    my $signed = ProjectNameBinarySupport::signature(++$self->{links});
    my $parts = { url => "$self->{kase}{origin}{far}/files/take?sig=$signed", %$link };
    $self->{url} = absolute($parts->{url}, $got->{url});
    $headers = ProjectNameBinarySupport::linked($record, $self->{facts}[0], $parts);
  }
  my $listed = 'list' eq $ref->{op} && $point == $ref->{point};
  return { %{ ProjectNameBinaryCorpus::recorded($point, $listed ? [$record] : $record, $headers) },
    status => $res->{status} };
}

# Holds a request against the one expected, and says whether it leaves the API's origin.
sub check {
  my ($self, $want, $got) = @_;
  my $api = $self->{kase}{origin}{api};
  if ('api' eq $want->{to} && !defined $want->{url} && 'file' ne ($want->{op} // '')) {
    my $point = $self->point_of($want->{op});
    my @parts = @{ $point->{parts} };
    my ($path) = $got->{url} =~ m{\A\Q$api\E/([^?]*)};
    my @path = split m{/}, $path // '', -1;
    $self->note(wire => "it goes to $got->{url}, not to " . join '/', @parts)
      if !defined $path || @path != @parts || grep { $parts[$_] !~ /\A\{/ && $parts[$_] ne $path[$_] } 0 .. $#parts;
    $self->note(wire => differs($got->{method}, $want->{method} // $point->{method}, 'its method'));
  }
  else {
    $self->note(wire => differs($got->{url}, $want->{url} // $self->{url}, 'its url'));
    $self->note(wire => differs($got->{method}, $want->{method}, 'its method')) if defined $want->{method};
  }
  my $bare = exists $want->{bare} ? ProjectNameHelpers::is_true($want->{bare}) : 'api' ne $want->{to};
  my $body = $want->{body} // ($bare ? '' : '#ANY');
  $self->note(wire => 'its body of ' . length($got->{body}) . ' byte(s) is not ' . ProjectNameBinaryCorpus::shown($body))
    unless '#ANY' eq $body || $got->{body} eq $self->bytes_of($body);
  return $bare;
}

# In test mode a mock holds a record of the slot's entity, and a file in the slot.
sub mocked {
  my ($self, $one) = @_;
  my $ref = $self->{ref};
  my ($file, $record) = @$one{qw(file record)};
  my ($match) = ProjectNameBinarySupport::needs($ref->{point});
  my $at = sub { +{ $ref->{entity} => { p1 => $_[0] } } };
  my $slot = '' eq $ref->{slot} ? '$body' : $ref->{slot};
  return { (map { ($_ => $one->{$_}) } grep { 'file' ne $_ && 'record' ne $_ } keys %$one),
    entity => $at->({ %$match, %{ $record || {} } }),
    binary => ($file ? $at->({ $slot => { type => $file->{type}, data => $self->bytes_of($file->{body}) } }) : {}) };
}

# The entity is one that names its record: that of a token, where there is one.
sub start {
  my ($self) = @_;
  my ($ref, $token) = @$self{qw(ref token)};
  my $accessor = $ref->{accessor};
  $self->{handle} = undef;
  my $ent = $self->{ent} = $self->{client}->$accessor();
  if ($token) { $ent->match_set($token->{match} || {}) }
  elsif ('record' ne $ref->{kind}) {
    $ent->data_set(ProjectNameBinarySupport::held($ref));
    $ent->match_set(ProjectNameBinarySupport::held($ref));
  }
  return;
}

# The handle that a step calls: a link of the caller's own, by default the last, or the
# slot by its link alone, but where the case is about one that an operation writes as well.
sub handle_of {
  my ($self, $step) = @_;
  my $ref = $self->{ref};
  if (my $own = $step->{own}) {
    $self->{url} = $own->{url} if exists $own->{url};
    return $self->{client}->binary->link($self->{url}, { map { ($_ => $own->{$_}) } grep { 'url' ne $_ } keys %$own });
  }
  my ($session, $direct) = @{ $self->{kase}{slot} }{qw(session direct)};
  my $link = { op => $ref->{op}, action => $ref->{action} // '', (defined $session ? (session => [$session]) : ()) };
  my $slot = { action => $ref->{slot}, link => { map { ($_->{dir} => $link) } @{ $self->{facts} } } };
  (@$slot{ $ref->{way}, 'max' }) = ((ProjectNameBinarySupport::direct_ops(@$ref{qw(entity slot way)}))[0], $direct)
    if defined $direct;
  return ProjectNameBinaryHandle->new($self->{ent}, { $ref->{slot} => $slot }, $ref->{slot});
}

sub call {
  my ($self, $step, $ctrl) = @_;
  my ($do, $source, $opts) = @$step{qw(do source opts)};
  # The last token, or else the last link's URL.
  my $token = ProjectNameBinaryCorpus::changed({ url => $self->{url}, %{ $self->{token} || {} } },
    exists $step->{token} ? $step->{token} : {});
  return $self->{client}->binary->abort($token, $ctrl) if 'abort' eq $do;
  if ('call' eq $do) {
    my $op = $self->{ref}{op};
    my (undef, $data) = ProjectNameBinarySupport::needs($self->{ref}{point});
    my $answered = $self->{ent}->$op($data, $ctrl);
    $self->{ent} = 'ARRAY' eq ref $answered ? $answered->[0] : $answered;
    return undef;
  }
  my $handle = $self->{handle} = $self->handle_of($step);
  if ('link' eq $do) {
    my $link = $handle->link($self->{ref}{way}, $opts, $ctrl);
    $self->{url} = $link->{url} if defined $link;
    return $link;
  }
  return $handle->bytes($opts, $ctrl) if 'put' ne $do;
  my $given = $self->bytes_of($source // {});
  $given = $self->{client}->binary->bytes($given, { type => $source->{type} })
    if ref $source && defined $source->{type};
  return $handle->put($given, (exists $step->{token} ? { %{ $opts || {} }, resume => $token } : $opts), $ctrl);
}

sub token { return $_[0]{handle} ? $_[0]{handle}->token : undef }

# A link's URL as it is sent: '' where it is none.
sub absolute {
  my ($url, $base) = @_;
  return '' unless defined $url;
  my ($scheme, $origin, $path) = $base =~ m{\A(([a-z]+)://[^/?#]+)([^?#]*)} ? ($2, $1, $3) : ();
  my $whole = $url =~ m{\A[a-z][a-z0-9+.-]*:}i ? $url : $url =~ m{\A//} ? "$scheme:$url" : $url =~ m{\A/} ? "$origin$url"
    : $url =~ /\A\?/ ? "$origin$path$url" : $origin . ($path =~ s{[^/]*\z}{}r) . $url;
  return $whole =~ m{\A[a-z]+://[^/?#]+\z} ? "$whole/" : $whole;
}

sub outcome {
  my ($self, $out, $got, $token) = @_;
  my %held = (link => $got, token => $token, info => ($self->{handle} ? $self->{handle}->info : undef),
    record => $self->{ent}->data_get);
  my @wrong = map { differs($held{$_}, $out->{$_}, $_) } grep { exists $out->{$_} } sort keys %held;
  push @wrong, 'the ' . length($got // '') . ' byte(s) read are not ' . ProjectNameBinaryCorpus::shown($out->{bytes})
    if exists $out->{bytes} && ($got // '') ne $self->bytes_of($out->{bytes});
  return @wrong;
}
