# ProjectName SDK binary feature: indirect plugin
#
# Files that move by a link: a URL that an operation's answer states, or that
# the caller holds.

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use MIME::Base64 ();
use Scalar::Util ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../../../../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../../../../core/helpers.pm"));
require(Cwd::abs_path("$__dir/../../../../core/control.pm"));
require(Cwd::abs_path("$__dir/../../../../core/response.pm"));
require(Cwd::abs_path("$__dir/../../../../core/result.pm"));
require(Cwd::abs_path("$__dir/../../../../utility/binary.pm"));
require(Cwd::abs_path("$__dir/../../../../utility/make_fetch_def.pm"));
require(Cwd::abs_path("$__dir/../../../../utility/media.pm"));
require(Cwd::abs_path("$__dir/../../../../utility/option.pm"));
require(Cwd::abs_path("$__dir/../../../../utility/plain.pm"));
require(Cwd::abs_path("$__dir/../../../../utility/prepare_body.pm"));
require(Cwd::abs_path("$__dir/../../../../utility/prepare_headers.pm"));
require(Cwd::abs_path("$__dir/../../../../utility/transfer.pm"));
require(Cwd::abs_path("$__dir/../../binary_session.pm"));
require(Cwd::abs_path("$__dir/link_request.pm"));
require(Cwd::abs_path("$__dir/link_session.pm"));


# What a link states, read and shown.
package ProjectNameBinaryIndirect;

# This near its end, in milliseconds, a link that has been used, or that a
# record held, is asked for again.
my $MARGIN = 60_000;
# Another link would be answered the same: too large, a wrong range, too often.
our %STANDING = map { ($_ => 1) } 413, 416, 429;
our %GONE = map { ($_ => 1) } 401, 403, 410;
# The methods that move a file, by its direction.
our %METHODS = (read => ['GET'], write => ['PUT', 'POST', 'PATCH']);
my $FORM_FILE = 'file';
# A URL, or a path from the root of its server: any other text is relative to
# the path of the answer that it stands in.
our $ROOTED = qr{\A\s*(?:[a-z][a-z0-9+.-]*:)?[/\\]}i;
our $OCTET_MEDIA = 'application/octet-stream';
my %HEX = (64 => 'sha-256', 128 => 'sha-512');
my %BASE64 = (43 => 'sha-256', 86 => 'sha-512');

# The form that a link takes its file in: the fields it states, then the file.
# Undef where the link states no field, and names none for the file.
sub form_of {
  my ($stated, $named) = @_;
  my $file = '' eq ($named // '') ? $FORM_FILE : $named;
  my $map = ProjectNameHelpers::given($stated) ? ProjectNameUtilities::name_map($stated) || {} : {};
  my $fields = Voxgig::Struct::jm(map { ($_ => $map->{$_}) }
    grep { $file ne $_ && ProjectNameHelpers::given($map->{$_}) } Voxgig::Struct::_map_keys($map));
  return !defined $named && !%$fields ? undef : { fields => $fields, file => $file };
}

# A SHA-256 or SHA-512 as hexadecimal, as base64 or as a digest field.
# Anything else counts as none.
sub digest_of {
  my ($stated) = @_;
  my $text = defined $stated && !ref $stated ? "$stated" : '';
  $text =~ s/\A\s+|\s+\z//g;
  my ($field) = $text =~ m{\Asha-(?:256|512)=:([A-Za-z0-9+/]+={0,2}):\z}i;
  return { algorithm => $HEX{ length $text }, value => MIME::Base64::encode_base64(pack('H*', $text), '') }
    if !defined $field && $text =~ /\A[0-9A-Fa-f]+\z/ && $HEX{ length $text };
  (my $bare = $field // $text) =~ s/=+\z//;
  my $algorithm = $bare =~ m{\A[A-Za-z0-9+/]+\z} ? $BASE64{ length $bare } : undef;
  return undef if !defined $algorithm || (defined $field && 0 != index(lc $text, $algorithm));
  return { algorithm => $algorithm, value => $bare . '=' x ((4 - length($bare) % 4) % 4) };
}

sub url_of {
  my ($ctx, $given, $base) = @_;
  return ProjectNameBinaryLinkRequest::parsed($given, $base)
    // die $ctx->make_error('binary_link_refused', 'The file transfer does not use its link: it is not a URL.');
}

# Whether a link the entity's record held can still be used: it states no end,
# or a time that is not near. A lifetime counts from an answer long past, and an
# end in a header went with that answer.
sub fresh {
  my ($link, $record) = @_;
  return $link->{ends}{lasting} || due($link) ? 0 : 1 if $link->{ends};
  my $expires = $link->{fact}{expires};
  return 0 if 0 == index($expires // '', $ProjectNameBinarySession::HEADER);
  return ProjectNameHelpers::given(ProjectNameBinarySession::value_at($expires, $record)) ? 0 : 1;
}

sub due {
  my ($link) = @_;
  return $link->{ends} && $link->{ends}{at} - ProjectNameHelpers::now_ms() < $MARGIN ? 1 : 0;
}

sub shown {
  my ($link) = @_;
  my ($fact, $form, $ends) = @$link{qw(fact form ends)};
  return {
    url => $link->{url},
    (defined $fact->{session} ? (session => $fact->{session}) : (method => $link->{method})),
    headers => { %{ $link->{headers} } },
    ($form ? (fields => Voxgig::Struct::clone($form->{fields}), file => $form->{file}) : ()),
    ($ends ? (expires => ProjectNameBinaryLinkRequest::iso_time($ends->{at})) : ()),
    ('write' eq $fact->{dir} && $fact->{complete} ? (complete => end_args($link)) : ()),
  };
}

# What the operation that ends a write takes beside the arguments of the match.
sub end_args {
  my ($link) = @_;
  my $action = $link->{fact}{complete}{action};
  return { (defined $action ? ('$action' => $action) : ()), %{ $link->{completes} || {} } };
}

# A server that honours the first request's key would answer it again, with
# the link that has just been refused.
sub rekey {
  my ($ctx) = @_;
  my $spec = $ctx->{spec};
  my $name = lc ProjectNameBinarySession::key_header($ctx);
  my ($sent) = grep { $name eq lc $_ } keys %{ $spec->{headers} || {} };
  return unless defined $sent;
  $spec->{headers} = { %{ $spec->{headers} } };
  ProjectNameUtilities::drop_headers($spec->{headers}, $name);
  $_->PreRequest($ctx) for grep { 'idempotency' eq ($_->{name} // '') } @{ $ctx->{client}{features} || [] };
  $spec->{headers}{$sent} = ProjectNameHelpers::random_hex(12)
    if '' eq ProjectNameUtilities::header_value($spec->{headers}, $name);
  return;
}

# The form that a link takes its file in, by the encoder that the SDK's own
# multipart bodies have.
sub encode_form {
  my ($ctx, $form, $source, $media) = @_;
  my $codec = $ctx->{utility}{codec};
  my $encode = ref $codec eq 'HASH' ? $codec->{multipart} : undef;
  die $ctx->make_error('body_codec_missing', 'This SDK was generated without a multipart encoder.')
    unless ref $encode eq 'CODE';
  my $fields = [(map { { name => $_ } } Voxgig::Struct::_map_keys($form->{fields})),
    { name => $form->{file}, binary => 1, media => $media }];
  my $at = bless { %$ctx, point => { body => { kind => 'multipart', fields => $fields } } }, ref $ctx;
  my ($encoded, $err) = $encode->($at, $form->{fields}, { $form->{file} => $source });
  die $err if defined $err;
  return $encoded;
}


# One call by a link: the operation that hands the link out, and within its
# run the leg, the request at the link's URL, or the requests of the upload
# session that it opens.
package ProjectNameBinaryLinkCall;

# (ProjectNameBinaryFeature $feature, HashRef $call, HashRef $transfer, Bool $peek)
sub new {
  my ($class, $feature, $call, $transfer, $peek) = @_;
  return bless {
    feature => $feature, call => $call, transfer => $transfer, peek => $peek, link => undef,
    # Whether the link is one the entity's record held before the call.
    held => 0,
    links => 0, legs => 0,
    # What a write was given for an upload session: its options, and the token of
    # one that it takes up again.
    opts => undef, token => undef,
  }, $class;
}

sub run {
  my ($self, $opts, $ctrl) = @_;
  $self->{opts} = ref $opts eq 'HASH' ? $opts : {};
  return $self->{call}{entity}->isa('ProjectNameBinaryLink') ? $self->_alone($ctrl) : $self->_operate($ctrl);
}

sub send_source {
  my ($self, $source, $opts, $ctrl) = @_;
  my $transfer = $self->{transfer};
  $self->{opts} = ref $opts eq 'HASH' ? $opts : {};
  my $held = $self->_source_of($source, ref $ctrl eq 'HASH' ? $ctrl->{signal} : undef);
  @$transfer{qw(source total)} = ($held, $held ? $held->size : undef);
  my $done = eval { $self->_sessions; $self->run($opts, $ctrl); 1 };
  my $err = $@;
  # A stream that no request came to read is let go all the same.
  eval { $held->release; 1 } if $held && $held->can('release');
  die $err unless $done;
  return;
}

sub _root { $_[0]->{call}{entity}{_entctx}{client}->get_root_ctx }

# What a write was handed, checked before a link to it is asked for. Undef
# where the call is given up on as its stream is read: its run then says so.
sub _source_of {
  my ($self, $given, $signal) = @_;
  my $root = $self->_root;
  die $root->make_error('binary_link_refused', 'The digest option sends a header, and a file sent to a link '
    . 'goes with none but those that the link states.') if defined $self->{opts}{digest};
  my $held = $given;
  if (ref $given && !ProjectNameUtilities::is_source($given) && ProjectNameUtilities::chunk_reader($given)) {
    my $reading = bless { %$root, ctrl => { signal => $signal } }, ref $root;
    my $read = eval { ($held, my $err) = ProjectNameUtilities::stream_bytes($reading, $given); die $err if $err; 1 };
    my $err = $@;
    return undef if ProjectNameHelpers::cancelled($signal);
    die $err unless $read;
  }
  my $source = ProjectNameUtilities::as_source($held);
  die $root->make_error('binary_source_refused', 'put() takes bytes, a stream or a source built by '
    . '$client->binary.') unless $source;
  die $root->make_error('binary_source_spent', 'A stream source is read once, and this one has been: build a '
    . 'new one to send it again.') if $source->spent;
  return $source;
}

# What the upload sessions that this call may open ask of it, checked before
# any request: a file that none of its links takes is refused at once.
sub _sessions {
  my ($self) = @_;
  my $call = $self->{call};
  my $stated = sub { map { $self->_facts($_) } $self->_points };
  if (defined $self->{opts}{resume}) {
    $self->{token} = ProjectNameBinaryLinkSession::resumed($self->_root, $self->{opts}{resume}, {
      entity => $call->{entity}, slot => $call->{slot},
      dialects => [grep { defined } map { $_->{session} } $stated->()] });
  }
  my $refusal;
  for my $fact ($stated->()) {
    return if !defined $fact->{session} || eval { $self->_dialect($fact); 1 };
    my $err = $@;
    die $err unless Scalar::Util::blessed($err) && $err->isa('ProjectNameError');
    $refusal //= $err;
  }
  die $refusal if defined $refusal;
  return;
}

sub _points {
  my ($self) = @_;
  my $call = $self->{call};
  return { links => [$call->{entity}->_fact('write')] } if $call->{entity}->isa('ProjectNameBinaryLink');
  my $action = $call->{select}{'$action'} // '';
  return grep { $action eq (($_->{select} || {})->{'$action'} // '') } $self->_of_entity($call->{op});
}

sub _of_entity {
  my ($self, $op) = @_;
  my $entity = ($self->_root->{config}{entity} || {})->{ $self->{call}{entity}->get_name } || {};
  return @{ (($entity->{op} || {})->{$op} || {})->{points} || [] };
}

sub _dialect {
  my ($self, $fact) = @_;
  return ProjectNameBinaryLinkSession::session_dialect($self->{feature}, $self->_root, $fact,
    $self->{transfer}{source}, $self->_size);
}

sub _size {
  my ($self) = @_;
  my $source = $self->{transfer}{source};
  my ($size) = grep { ProjectNameBinarySession::whole($_) }
    $self->{opts}{size}, $source ? $source->size : undef, ($self->{token} || {})->{size};
  return $size;
}

# The run of the link's own operation, which the leg is a part of.
sub _operate {
  my ($self, $ctrl) = @_;
  my ($call, $transfer, $args) = (@$self{qw(call transfer)}, $self->{opts}{args});
  die $self->_root->make_error('request_args_invalid', 'The args option is a map: the fields that the '
    . 'operation which answers the link takes.') if defined $args && ref $args ne 'HASH';
  # The record's own closures hold this call weakly, so both are freed with it.
  my $held = $self;
  Scalar::Util::weaken($held);
  @$transfer{qw(via filed held linking before answered again)} = ('link', $call->{filed},
    $self->{token} || !$self->_asks ? 1 : 0,
    sub { my ($point) = @_; return $held->_facts($point) ? 1 : 0 },
    sub { $held->_before(@_) },
    sub { $held->_answered(@_) },
    sub { my ($ctx, $headers) = @_; return $held->_fetch($ctx, $held->_asking($headers)) });
  my $passed = { %{ $ctrl || {} }, transfer => $transfer };
  my $heard = $passed->{$ProjectNameControl::HEARD} //= {};
  my $op = $call->{op};
  $call->{entity}->$op({ %{ $args || {} }, %{ $call->{select} } }, $passed);
  $self->_ended if $self->_writes && !$self->{peek} && !defined $heard->{err} && $self->_complete($ctrl);
  return;
}

# A session that has done all it was opened for leaves no token.
sub _ended {
  my ($self) = @_;
  my $link = $self->{link};
  $self->{feature}->_drop_session($link->{url}) if $link && defined $link->{fact}{session};
  return;
}

# The operation that tells the API its bytes have arrived, as any other call
# of it: false where that fails without a raise. The entity takes the answer
# only where that is its own record.
sub _complete {
  my ($self, $ctrl) = @_;
  my $link = $self->{link};
  return 1 unless $link && $link->{fact}{complete};
  my ($entity, $root) = ($self->{call}{entity}, $self->_root);
  my $told = ProjectNameBinarySession::copy_of($entity);
  my $passed = ProjectNameBinarySession::inner_ctrl($root, $ctrl);
  my $heard = $passed->{$ProjectNameControl::HEARD} = {};
  my $op = $link->{fact}{complete}{op};
  $told->$op(ProjectNameBinaryIndirect::end_args($link), $passed);

  my $field = ((($root->{config}{entity} || {})->{ $entity->get_name } || {})->{id} || {})->{field};
  my ($id, $match, $own) = map { ProjectNameHelpers::wire_text(ProjectNameBinarySession::value_at($field, $_)) }
    @$entity{qw(_data _match)}, $told->{_data};
  $id = $match if '' eq $id;
  @$entity{qw(_data _match)} = @$told{qw(_data _match)} if !defined $heard->{err} && '' ne $id && $id eq $own;
  return !defined $heard->{err};
}

# A link the caller gave: no operation, so no hooks, and held by the
# client's allow options as direct() is.
sub _alone {
  my ($self, $ctrl) = @_;
  my ($transfer, $link) = ($self->{transfer}, $self->{call}{entity});
  my $root = $self->_root;
  ProjectNameBinaryLinkRequest::direct_allowed($root);
  my $held = $self;
  Scalar::Util::weaken($held);
  @$transfer{qw(owner again)} = ($link,
    sub { my ($ctx, $headers) = @_; return $held->_fetch($ctx, $held->_asking($headers)) });
  ProjectNameBinaryLinkRequest::hookless($root, $ctrl, $transfer, sub {
    my ($ctx) = @_;
    die $ctx->make_error('binary_link_refused', 'ifMatch and ifNoneMatch go with the request for a link, and '
      . 'none is asked for here.') if defined $transfer->{ifMatch} || defined $transfer->{ifNoneMatch};
    $self->_take($link->_link($ctx, $self->{call}{direction}, $self->{token} ? 1 : 0));
    $self->_move($ctx);
    $self->_ended;
  });
  return;
}

sub _writes { 'write' eq $_[0]->{call}{direction} }

sub _plain { !defined $_[0]->{call}{select}{'$action'} }

# Whether asking again changes nothing at the API: an action hands out
# links, and a plain load reads. A part's operation is asked for each part.
sub _asks {
  my ($self) = @_;
  return $self->_parts || !$self->_plain || 'load' eq $self->{call}{op};
}

sub _parts { $_[0]->{call}{parts} ? 1 : 0 }

# Another link and its leg stay within the attempts a transfer has.
sub _renewable {
  my ($self) = @_;
  my $attempts = ProjectNameUtilities::numeric_option($self->{feature}{options}{attempts},
    $ProjectNameBinarySession::ATTEMPTS, 1);
  return $self->_asks && $self->{links} < $attempts && $self->{legs} < $attempts;
}

# The URL of the operation's own request, which a link in its answer may be
# relative to.
sub _asked_at {
  my ($self, $ctx) = @_;
  my $result = $ctx->{result};
  $ctx->{result} = ProjectNameResult->new({});
  my ($url, $err) = $ctx->{utility}{make_url}->($ctx);
  $ctx->{result} = $result;
  return $url unless defined $err;
  die $ctx->make_error('binary_link_refused', 'The file transfer does not use its link: it is relative to the '
    . 'URL of an answer, and the entity does not hold what that URL is made of.');
}

# Before the operation's request: the entity's record may hold the link, and
# a token does. Then nothing is asked, and the answer the steps after it read
# is empty.
sub _before {
  my ($self, $ctx) = @_;
  return if (!$self->{token} && ($self->_parts || !$self->_plain)) || $ctx->{out}{request};
  return if eval { $self->_use_held($ctx); 1 };
  my $err = $@;
  die $err unless Scalar::Util::blessed($err) && $err->isa('ProjectNameError');
  $ctx->{out}{request} = $err;
  return;
}

sub _use_held {
  my ($self, $ctx) = @_;
  my $transfer = $self->{transfer};
  my $asks = !$self->{token} && $self->_asks;
  if (defined $transfer->{ifMatch} || defined $transfer->{ifNoneMatch}) {
    return if $asks;
    die $ctx->make_error('binary_link_refused', 'ifMatch and ifNoneMatch go with the request for a link, and '
      . 'this link is one the entity holds already.');
  }
  my $record = $ctx->{entity}{_data};
  my $link = $self->_kept_link($ctx, $record, $ctx->{spec}{base});
  # Which answer a record came from is not known: a list's has another URL.
  return if $asks && (!$link || $link->{relative} || !ProjectNameBinaryIndirect::fresh($link, $record));
  die $self->_missing($ctx) unless $link;
  $self->_take($link->{relative} ? $self->_kept_link($ctx, $record, $self->_asked_at($ctx)) : $link);
  $self->{held} = 1;
  $ctx->{result} = ProjectNameResult->new({});
  $ctx->{response} = ProjectNameResponse->new({ status => 200 });
  $ctx->{out}{request} = $ctx->{response};
  return;
}

# The link that the call's token stands for, or that the entity's record holds.
sub _kept_link {
  my ($self, $ctx, $record, $from) = @_;
  return $self->_read($ctx, $record, undef, $from) unless $self->{token};
  my ($fact) = $self->_facts($ctx->{point});
  return ProjectNameBinaryLinkSession::token_link($self->{token}, $fact, ProjectNameBinaryLinkRequest::parsed($from));
}

sub _answered {
  my ($self, $ctx) = @_;
  my $kept = 0;
  my $done = eval {
    $self->_take($self->_given($ctx)) unless $self->{held};
    if ($self->{peek}) {
      $self->{transfer}{stated} = ProjectNameBinaryIndirect::shown($self->{link});
    }
    else {
      $self->_move($ctx);
      # The answer to a plain load is the entity's record, and that to a part's
      # operation the part's.
      $kept = !$self->{held} && ($self->_parts || ($self->_plain && 'load' eq $ctx->{op}{name}));
    }
    1;
  };
  my $err = $@;
  unless ($kept) {
    @{ $ctx->{result} }{qw(body text resdata resmatch)} = ();
    $ctx->{out}{result} = $ctx->{result};
  }
  die $err unless $done;
  return;
}

sub _move {
  my ($self, $ctx) = @_;
  my $transfer = $self->{transfer};
  my $done = eval { defined $self->{link}{fact}{session} ? $self->_session($ctx) : $self->_file($ctx); 1 };
  my $err = $@;
  $transfer->{leg} = 0;
  die $err unless $done;
  return;
}

sub _file {
  my ($self, $ctx) = @_;
  my $transfer = $self->{transfer};
  my $response = $self->_fetch($ctx, $self->_asking);
  if ($self->_writes) {
    ProjectNameUtilities::cancel_body($response);
    $self->{feature}->_stored($transfer, $response);
    return;
  }
  # The reader counts the body it reads as an attempt.
  $transfer->{attempt} = $self->{legs} - 1;
  $transfer->{receive}->($ctx, $response);
  return;
}

# The file goes to an upload session in appends. All of them are this one
# transfer, and one that fails for good leaves the slot its token.
sub _session {
  my ($self, $ctx) = @_;
  my ($feature, $transfer, $link, $token) = @$self{qw(feature transfer link token)};
  my $fact = $link->{fact};
  my $way = ProjectNameBinaryLinkWay->new($feature, $ctx, $self->{call}, $link, $self->_dialect($fact),
    $self->_size, $token);
  my $state = $token ? { resumed => 1, map { ($_ => $token->{$_}) } qw(size offset sha256) } : {};
  @$transfer{qw(link leg)} = ($fact, 1);
  unless (eval { $feature->{sessions}->drive($way, $state, $transfer->{source}, $transfer, $self->{opts},
    { signal => $ctx->{ctrl}{signal} }); 1 }) {
    my $err = $@;
    $ctx->{result}{status} = ProjectNameBinarySession::status_of($err);
    $self->_ended if 'binary_session_expired' eq ProjectNameBinarySession::code_of($err)
      || defined $state->{refused};
    die $err;
  }
  $feature->_stored($transfer, $way->{last});
  $transfer->{info}{answer} = $way->{answer} if defined $way->{answer};
  return;
}

# What a read's leg asks of the file, a resume's own part and validator over
# the call's.
sub _asking {
  my ($self, $over) = @_;
  return $self->_writes ? {} : { %{ $self->{feature}->_file_headers($self->{transfer}) }, %{ $over || {} } };
}

# The link in the answer the operation has just had.
sub _given {
  my ($self, $ctx) = @_;
  my $result = $ctx->{result};
  die $ctx->make_error('request_status', "request: $result->{status}: $result->{status_text}")
    if 300 <= $result->{status};
  $result->{ok} = 1;
  $ctx->{utility}{transform_response}->($ctx);
  $result->{ok} = 0;
  my $record = $result->{resdata};
  $record = $record->[0] if Voxgig::Struct::islist($record);
  return $self->_read($ctx, $record, $result->{headers}, $ctx->{out}{answerUrl} // $ctx->{spec}{url})
    // die $self->_missing($ctx);
}

# The links a point states for this slot, in this direction: to the file,
# then to an upload session that the SDK knows. A token goes by one of its own
# kind alone.
sub _facts {
  my ($self, $point) = @_;
  my ($call, $token) = @$self{qw(call token)};
  my @stated = grep { $call->{slot} eq $_->{slot} && $call->{direction} eq $_->{dir} }
    @{ ($point || {})->{links} || [] };
  my @opened = $self->_writes ? grep { $ProjectNameBinarySession::PLUGIN{ $_->{session} // '' } } @stated : ();
  my @facts = $token ? grep { $token->{dialect} eq $_->{session} } @opened
    : ((grep { !defined $_->{session} } @stated), @opened);
  return @facts;
}

# The first of them that the record holds.
sub _read {
  my ($self, $ctx, $record, $headers, $from) = @_;
  my $stated = sub { ProjectNameBinarySession::value_at($_[0], $record, $headers) };
  my $text = sub { ProjectNameHelpers::wire_text($stated->($_[0])) };
  my $each = sub {
    my %held = map { ($_ => $stated->($_[0]{$_})) } keys %{ $_[0] || {} };
    return { map { ($_ => $held{$_}) } grep { ProjectNameHelpers::given($held{$_}) } keys %held };
  };
  my ($fact) = grep { '' ne $text->($_->{url}) } $self->_facts($ctx->{point});
  return undef unless $fact;
  my $url = $stated->($fact->{url});
  my $base = ProjectNameBinaryLinkRequest::parsed($from);
  my $sent = $fact->{send} || {};
  my $form = $self->_writes && !defined $fact->{session}
    ? ProjectNameBinaryIndirect::form_of($stated->($fact->{fields}), $sent->{file}) : undef;
  my $named = $fact->{headers};
  $named = defined $named && !ref $named ? $stated->($named) : $each->($named);
  my ($method) = grep { '' ne $_ } $text->($fact->{method}), $sent->{method} // '',
    !$self->_writes ? 'GET' : $form ? 'POST' : 'PUT';
  return {
    url => ProjectNameBinaryIndirect::url_of($ctx, $url, $base),
    # The request that answered it, where there was one.
    from => $base,
    relative => ("$url" =~ $ProjectNameBinaryIndirect::ROOTED ? 0 : 1),
    fact => $fact,
    # That of a file's one request. An upload session's have their own.
    method => uc $method,
    headers => { %{ ProjectNameBinaryLinkRequest::header_texts($sent->{headers}) },
      %{ ProjectNameBinaryLinkRequest::header_texts($named) } },
    form => $form,
    # What the operation that ends a write takes from the link's answer.
    completes => $each->(($fact->{complete} || {})->{fields}),
    digest => ProjectNameBinaryIndirect::digest_of($stated->($fact->{digest})),
    ends => ProjectNameBinaryLinkRequest::end_of($stated->($fact->{expires})),
    used => 0,
  };
}

sub _missing {
  my ($self, $ctx) = @_;
  my ($entity, $slot, $direction, $op, $select) = @{ $self->{call} }{qw(entity slot direction op select)};
  my $places = join ' or ', map { $_->{url} } $self->_facts($ctx->{point});
  return $ctx->make_error('binary_link_missing', "The binary slot \"$slot\" of entity \"" . $entity->get_name
    . '" is ' . ('read' eq $direction ? 'read' : 'written') . ' by a link, and '
    . ($self->_asks ? 'the answer to ' : 'the record that the entity has from ') . $op
    . ($self->_plain ? '' : " ($select->{'$action'})") . ' holds none at '
    . ('' eq $places ? 'the place the model names' : $places) . '.');
}

sub _take {
  my ($self, $link) = @_;
  $self->{links}++;
  $self->{link} = $link;
  my $media = $link->{fact}{media} // '';
  @{ $self->{transfer} }{qw(media digest)} = ('' eq $media ? '*/*' : $media, $link->{digest});
  return;
}

# Asks the link's operation again, for a link under a key of its own.
sub _renew {
  my ($self, $ctx) = @_;
  my ($utility, $result) = @$ctx{qw(utility result)};
  @{ $self->{transfer} }{qw(leg link)} = (0, undef);
  ProjectNameBinaryIndirect::rekey($ctx);
  $ctx->{out}{request} = undef;
  my (undef, $err) = $utility->{make_request}->($ctx);
  # The step that waits on this one holds the call's result.
  %$result = %{ $ctx->{result} };
  $ctx->{result} = $result;
  die ProjectNameBinaryLinkRequest::thrown($err) if defined $err;
  $utility->{$_}->($ctx) for qw(result_basic result_headers result_body graphql_errors);
  die ProjectNameBinaryLinkRequest::thrown($result->{err}) if defined $result->{err};
  $self->{held} = 0;
  $self->_take($self->_given($ctx));
  return;
}

# The answer that carries the file, or takes it, by a new link where one used
# before is about to end or the far end refuses the one in hand: once each.
sub _fetch {
  my ($self, $ctx, $headers) = @_;
  $self->_renew($ctx)
    if $self->{link}{used} && ProjectNameBinaryIndirect::due($self->{link}) && $self->_renewable;
  my $renewed = 0;
  while (1) {
    my $response = $self->_leg($ctx, $headers);
    my $status = $response->{status};
    return $response if 200 == $status || 206 == $status || ($self->_writes && 200 <= $status && $status < 300);
    if (!$renewed && 400 <= $status && $status < 500 && !$ProjectNameBinaryIndirect::STANDING{$status}
      && $self->_renewable && (!$self->_writes || $self->{transfer}{source}->replayable)) {
      ProjectNameUtilities::cancel_body($response);
      $self->_renew($ctx);
      $renewed = 1;
      next;
    }
    die ProjectNameBinaryLinkRequest::failed($ctx, $response, $ProjectNameBinaryIndirect::GONE{$status}
      ? ('The link to the file is no longer accepted', 'binary_link_expired')
      : ('The file could not be ' . ($self->_writes ? 'written' : 'read') . ' by its link'));
  }
}

sub _leg {
  my ($self, $ctx, $headers) = @_;
  my ($link, $transfer) = @$self{qw(link transfer)};
  my $method = $link->{method};
  my $moving = $ProjectNameBinaryIndirect::METHODS{ $self->{call}{direction} };
  ProjectNameBinaryLinkRequest::admit($ctx, $link, $method, (grep { $_ eq $method } @$moving) ? undef
    : "it is for a $method, and a file is " . ($self->_writes ? 'written' : 'read') . ' with '
      . join(' or ', @$moving));

  $link->{used} = 1;
  $self->{legs}++;
  @$transfer{qw(link leg)} = ($link->{fact}, 1);
  $ctx->{result}{status} = -1;

  my $plan;
  my $sent = { method => $method, transfer => $transfer, headers => { %{ $link->{headers} }, %$headers } };
  $sent->{signal} = $ctx->{ctrl}{signal} if defined $ctx->{ctrl}{signal};
  my $response = eval {
    if ($self->_writes) {
      $plan = $self->_load($ctx, $link, $sent);
      my $failed = $plan ? $plan->check_empty($sent->{body}) : undef;
      die $failed if defined $failed;
    }
    else {
      $transfer->{attempt} = $self->{legs};
    }
    ProjectNameBinaryLinkRequest::answered($ctx, $self->{feature}->_ready($ctx, $transfer, $method,
      sub { ProjectNameBinaryLinkRequest::ask($ctx, $link, $sent) }));
  };
  my $err = $@;
  $plan->release if $plan;
  # A source that failed as it was read says why; the transport names itself.
  die(($plan ? $plan->failure : undef) // $err) unless $response;
  $transfer->{count} = $transfer->{total} if $self->_writes && !$plan;
  ProjectNameBinaryLinkRequest::noted($ctx, $link, $response);
  return $response;
}

# Puts the file into a write's request, as it is or in the link's form.
# A source read as it is sent goes by a plan, any other from memory.
sub _load {
  my ($self, $ctx, $link, $sent) = @_;
  my ($source, $headers) = ($self->{transfer}{source}, $sent->{headers});
  my $media = $self->_media_of($link->{fact});
  my $body;
  if ($link->{form}) {
    my $encoded = ProjectNameBinaryIndirect::encode_form($ctx, $link->{form}, $source, $media);
    ($headers->{'content-type'}, $body) = @$encoded{qw(type body)};
  }
  else {
    ($headers->{'content-type'}) = grep { '' ne ($_ // '') } $headers->{'content-type'}, $source->type, $media,
      $ProjectNameBinaryIndirect::OCTET_MEDIA;
    $body = ProjectNameUtilities::in_memory($source) ? ProjectNameBinary::to_bytes($source->data)
      : ProjectNameBodyPlan->new([$source], $headers->{'content-type'});
  }
  delete $headers->{'content-length'};
  if (ref $body) {
    ProjectNameUtilities::plan_body($ctx, $body, $sent);
    return $body;
  }
  $self->{transfer}{attempt}++;
  $self->{transfer}{count} = 0;
  $sent->{body} = $body;
  return undef;
}

# The type the model declares for the slot, where it is one and no pattern:
# that of the operation that writes it directly, else the link's.
sub _media_of {
  my ($self, $fact) = @_;
  my $call = $self->{call};
  my ($direct) = grep {
    'raw' eq (($_->{body} || {})->{kind} // '') && $call->{slot} eq (($_->{select} || {})->{'$action'} // '')
  } defined $call->{filed}{op} ? $self->_of_entity($call->{filed}{op}) : ();
  my ($media) = grep { defined $_ && !ref $_ && '' ne $_ && !/\*/ }
    $direct ? $direct->{body}{media} : undef, $fact->{media};
  return $media;
}


# A file at a URL the caller holds, with a slot handle's methods. There is no
# operation to ask for another link, so its first refusal fails.
package ProjectNameBinaryLink;

sub new {
  my ($class, $root, $url, $opts) = @_;
  my $ctx = $root->{utility}{make_context}->({ opname => 'direct' }, $root);
  my $self = bless { _entctx => $ctx, _client => $root->{client},
    opts => { %{ ref $opts eq 'HASH' ? $opts : {} } } }, $class;
  $self->{url} = ProjectNameBinaryIndirect::url_of($ctx, $url, $self->_base);
  my $session = $self->{opts}{session};
  die $ctx->make_error('binary_link_refused', 'The session option of $client->binary->link() names no upload '
    . 'session that this SDK knows.') if defined $session && !$ProjectNameBinarySession::PLUGIN{$session};
  # A number of seconds counts from here, not from each call.
  my $ends = ProjectNameBinaryLinkRequest::end_of($self->{opts}{expires});
  $self->{ends} = $ends->{at} if $ends;
  ProjectNameUtilities::register_capability($ctx, $self->{url});
  return $self;
}

sub bytes {
  my ($self, $opts, $ctrl) = @_;
  return $self->_feature->bytes($self->_call('read'), $opts, $ctrl);
}

sub put {
  my ($self, $source, $opts, $ctrl) = @_;
  return $self->_feature->put($self->_call('write'), $source, $opts, $ctrl);
}

sub stream {
  my ($self, $opts, $ctrl) = @_;
  return $self->_feature->stream($self->_call('read'), $opts, $ctrl);
}

sub open {
  my ($self, $opts, $ctrl) = @_;
  return $self->stream($opts, $ctrl);
}

sub pipe {
  my ($self, $sink, $opts, $ctrl) = @_;
  return $self->_feature->pipe($self->_call('read'), $sink, $opts, $ctrl);
}

sub save {
  my ($self, $path, $opts, $ctrl) = @_;
  return $self->_feature->save($self->_call('read'), $path, $opts, $ctrl);
}

sub saveInto {
  my ($self, $dir, $opts, $ctrl) = @_;
  return $self->_feature->saveInto($self->_call('read'), $dir, $opts, $ctrl);
}

sub info { $_[0]->_feature->info($_[0], '') }

sub token { $_[0]->_feature->token($_[0], '') }

sub get_name { 'link' }

sub match_get { {} }

# Never the URL, which is a secret.
sub TO_JSON { { 'binary$' => 'link' } }

sub _url { $_[0]->{url} }

sub _fact {
  my ($self, $dir) = @_;
  my ($media, $session) = @{ $self->{opts} }{qw(type session)};
  return { url => '', slot => '', dir => $dir, media => $media, session => $session };
}

# The link as a call uses it, one past the end its caller stated refused: an
# upload that is taken up again goes by the end in its token. The method
# given is that of a write.
sub _link {
  my ($self, $ctx, $dir, $resumes) = @_;
  my ($opts, $ends) = @$self{qw(opts ends)};
  die $ctx->make_error('binary_link_refused', 'The file transfer does not use its link: it opens an upload '
    . 'session, which is written and never read.') if defined $opts->{session} && 'read' eq $dir;
  die $ctx->make_error('binary_link_expired', 'The link to the file ended at '
    . ProjectNameBinaryLinkRequest::iso_time($ends) . '.')
    if !$resumes && defined $ends && $ends <= ProjectNameHelpers::now_ms();
  my $method = '' eq ($opts->{method} // '') ? 'PUT' : $opts->{method};
  return {
    url => $self->{url},
    from => $self->_base,
    fact => $self->_fact($dir),
    method => ('read' eq $dir ? 'GET' : uc $method),
    headers => ProjectNameBinaryLinkRequest::header_texts($opts->{headers}),
    digest => ProjectNameBinaryIndirect::digest_of($opts->{digest}),
    ends => (defined $opts->{session} && defined $ends ? { at => $ends } : undef),
    used => 0,
  };
}

sub _base {
  my ($self) = @_;
  return ProjectNameBinaryLinkRequest::parsed(
    ProjectNameOption::option($self->{_entctx}, $ProjectNameOption::OPTION{base}));
}

sub _feature { $_[0]->{_client}{_binary} }

sub _call {
  my ($self, $direction) = @_;
  return { entity => $self, slot => '', op => 'direct', select => {}, direction => $direction, filed => {} };
}


package ProjectNameFeaturePlugins;

sub binaryIndirect {
  my $call = sub { ProjectNameBinaryLinkCall->new(@_) };
  return {
    name => 'indirect',
    source => sub { ProjectNameBinaryLink->new(@_) },
    read => sub {
      my ($feature, $held, $opts, $ctrl, $transfer) = @_;
      return $call->($feature, $held, $transfer)->run($opts, $ctrl);
    },
    write => sub {
      my ($feature, $held, $source, $opts, $ctrl, $transfer) = @_;
      return $call->($feature, $held, $transfer)->send_source($source, $opts, $ctrl);
    },
    # The link as data; no byte moves.
    show => sub {
      my ($feature, $held, $opts, $ctrl, $transfer) = @_;
      return $call->($feature, $held, $transfer, 1)->run($opts, $ctrl);
    },
    abort => \&ProjectNameBinaryLinkSession::abandon,
  };
}

1;
