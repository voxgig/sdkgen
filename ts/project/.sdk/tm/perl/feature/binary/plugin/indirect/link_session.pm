# ProjectName SDK binary feature: an upload session at a link
#
# A session reached at the URL that an answer hands out, the token that takes
# one up again, and the request that ends one.

use strict;
use warnings;

use File::Basename ();
use Cwd ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../../../../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../../../../core/helpers.pm"));
require(Cwd::abs_path("$__dir/../../../../utility/binary.pm"));
require(Cwd::abs_path("$__dir/../../../../utility/make_fetch_def.pm"));
require(Cwd::abs_path("$__dir/../../../../utility/media.pm"));
require(Cwd::abs_path("$__dir/../../../../utility/op_key.pm"));
require(Cwd::abs_path("$__dir/../../../../utility/option.pm"));
require(Cwd::abs_path("$__dir/../../../../utility/result_body.pm"));
require(Cwd::abs_path("$__dir/../../../../utility/transfer.pm"));
require(Cwd::abs_path("$__dir/../../binary_session.pm"));
require(Cwd::abs_path("$__dir/link_request.pm"));


package ProjectNameBinaryLinkSession;

my $OCTET_MEDIA = 'application/octet-stream';
# The most that is read of the JSON in a far end's answer.
my $ANSWER_MAX = 65536;
# What a session that is no more answers a request to end it. A 499 is the
# answer of one that has just been cancelled.
my %ENDED = map { ($_ => 1) } 404, 410, 499;

sub invalid {
  my ($ctx, $why) = @_;
  return $ctx->make_error('binary_resume_invalid', "The resume token does not fit this upload: $why.");
}

# How the upload session that an entity is ends, by the operation that its API has for it.
sub ending {
  my ($ctx, $token) = @_;
  my $name = ref $token eq 'HASH' ? $token->{entity} : undef;
  my $session = ProjectNameHelpers::gp(ProjectNameHelpers::gpath($ctx->{config}, 'entity'), $name // '');
  $session = ProjectNameHelpers::gp($session, 'session') || {};
  return 'call its remove() to end it' if $ProjectNameBinarySession::PARTS ne ($session->{dialect} // '');
  my ($op, $action) = @{ $session->{abort} || {} }{qw(op action)};
  return 'its API has no operation that gives it up' unless defined $op;
  return "call its $op(" . (defined $action ? "{ '\$action' => '$action' }" : '') . ') to give it up';
}

# A slot's own session token; `$rather` is what to do with an entity's.
sub slot_token {
  my ($ctx, $given, $rather) = @_;
  my $token = ref $given eq 'HASH' ? { %$given } : {};
  die invalid($ctx, "it is not an upload session's")
    if $ProjectNameBinarySession::TOKEN ne ($token->{'binary$'} // '');
  die invalid($ctx, "it is of an entity that is itself a session: $rather")
    if !defined $token->{slot} || ref $token->{slot};
  return $token;
}

sub token_url {
  my ($ctx, $token) = @_;
  my $url = ProjectNameBinaryLinkRequest::parsed($token->{url});
  die invalid($ctx, 'its URL is not one of http or https') unless ($url // '') =~ m{\Ahttps?://};
  my ($user) = $url =~ m{\A[^:]*://([^/?#]*)@};
  die invalid($ctx, 'its URL holds a user name or a password') if ($user // '') =~ /[^:]/;
  return $url;
}

# A token the caller kept, checked against the call that would use it.
sub resumed {
  my ($ctx, $given, $call) = @_;
  my $token = slot_token($ctx, $given, "give it to that entity's resume()");
  my ($entity, $slot, $dialects) = @$call{qw(entity slot dialects)};
  die invalid($ctx, 'it is for another entity or slot')
    if $entity->get_name ne ($token->{entity} // '') || $slot ne $token->{slot};
  die invalid($ctx, @$dialects ? 'it is for another kind of upload session'
    : 'what it is given to is not written in an upload session')
    unless grep { $_ eq ($token->{dialect} // '') } @$dialects;
  die invalid($ctx, 'it is for another record')
    unless ProjectNameUtilities::same_match($ctx, $token->{match}, $entity->match_get);
  my ($offset, $size) = @$token{qw(offset size)};
  die invalid($ctx, 'it holds no whole offset within a whole size') unless ProjectNameBinarySession::whole($offset)
    && ProjectNameBinarySession::whole($size) && $offset <= $size;
  my $sha = $token->{sha256};
  die invalid($ctx, 'it holds a digest that is no SHA-256')
    if defined $sha && (ref $sha || $sha !~ $ProjectNameBinarySession::DIGEST);
  my $url = token_url($ctx, $token);
  die invalid($ctx, 'it is of a session at another link')
    if $url ne (ProjectNameBinaryFeature::_url_of($entity) // $url);
  my $ends = ProjectNameBinaryLinkRequest::end_of($token->{expires});
  if ($ends && $ends->{at} <= ProjectNameHelpers::now_ms()) {
    $ctx->{client}{_binary}->_drop_session($url);
    die $ctx->make_error('binary_session_expired', 'The upload session ended at '
      . ProjectNameBinaryLinkRequest::iso_time($ends->{at}) . ': open a new one.');
  }
  return { %$token, url => $url };
}

# The link that a token stands for, with the headers that the model states:
# what an answer stated is no part of a token.
sub token_link {
  my ($token, $fact, $from) = @_;
  return {
    url => $token->{url}, from => $from, fact => $fact, used => 0,
    headers => ProjectNameBinaryLinkRequest::header_texts(($fact->{send} || {})->{headers}),
    completes => (ref $token->{completes} eq 'HASH' ? { %{ $token->{completes} } } : undef),
  };
}

# What an upload session's dialect puts on the wire at a URL, by its plugin.
# It is asked for before any request, so that a file which it cannot take opens
# no session. The source is undef where the call was given up on.
sub session_dialect {
  my ($feature, $ctx, $fact, $source, $size) = @_;
  my $link = $feature->_plugin($ctx, $ProjectNameBinarySession::PLUGIN{ $fact->{session} },
    'This upload session')->{link};
  return $link unless defined $source;
  my $why = !$source->can('open_at')
    ? 'put() sends bytes or a source built by $client->binary to an upload session.'
    : !defined $size && $link->{sized}
    ? 'put() needs the size of what it sends to this upload session: give a source that knows it, or '
      . 'the size option.'
    : defined $size && 0 == $size && !($link->{empty} // 1)
    ? 'This upload session takes no empty file.' : undef;
  die $ctx->make_error('binary_source_refused', $why) if defined $why;
  return $link;
}

# One request at a session's URL, with a transfer record of its own: the call's
# is the whole upload's, and `retry` reads here which request is an append.
sub request {
  my ($ctx, $link, $asked, $source, $size) = @_;
  ProjectNameBinaryLinkRequest::admit($ctx, $link, $asked->{method});
  my $append = defined $source ? 1 : 0;
  my $transfer = {
    slot => ($ctx->{transfer} || {})->{slot} // '', direction => 'write', via => 'link', link => $link->{fact},
    leg => 1, append => $append, size => $size, count => 0, attempt => 0,
  };
  my $headers = { ($append ? ('content-type' => $OCTET_MEDIA) : ()), %{ $link->{headers} } };
  delete $headers->{'content-length'};
  my $given = { method => $asked->{method}, transfer => $transfer, headers => { %$headers, %{ $asked->{headers} } } };
  $given->{signal} = $ctx->{ctrl}{signal} if defined $ctx->{ctrl}{signal};

  my $plan;
  my $response = eval {
    if ($append) {
      $plan = ProjectNameBodyPlan->new([$source], $given->{headers}{'content-type'});
      ProjectNameUtilities::plan_body((bless { %$ctx, transfer => $transfer }, ref $ctx), $plan, $given);
    }
    ProjectNameBinaryLinkRequest::answered($ctx, ProjectNameBinaryLinkRequest::ask($ctx, $link, $given));
  };
  my $err = $@;
  $plan->release if $plan;
  # A source that failed as it was read says why; the transport names itself.
  die(($plan ? $plan->failure : undef) // $err) unless $response;
  ProjectNameBinaryLinkRequest::noted($ctx, $link, $response);
  return $response;
}

# The JSON of an answer as data, or undef where it holds none, or more than is
# read of one.
sub json_of {
  my ($response) = @_;
  my $type = ProjectNameUtilities::header_value($response->{headers}, 'content-type');
  return undef unless '' eq $type || ProjectNameUtilities::is_json_media($type);
  my $read = $response->{json_func};
  return scalar eval { $read ? $read->() : undef } if $response->{json_only} && !$response->{stream};
  my $text = ProjectNameUtilities::json_text(ProjectNameUtilities::bounded_text($response, $ANSWER_MAX));
  # Text that is no JSON is not worth a warning.
  local $SIG{__WARN__} = sub { };
  return $text =~ /\S/ ? scalar eval { Voxgig::Struct::parse_json($text) } : undef;
}

# The link that a token's session was handed out by, and the point that states
# it. A session has no operation of its own to end it: one that hands it out
# says whether it may be.
sub handed_by {
  my ($ctx, $token) = @_;
  my ($name, $slot, $dialect) = map { $token->{$_} // '' } qw(entity slot dialect);
  my $ops = (($ctx->{config}{entity} || {})->{$name} || {})->{op} || {};
  my @ways;
  for my $op (sort keys %$ops) {
    for my $point (@{ $ops->{$op}{points} || [] }) {
      my $action = ($point->{select} || {})->{'$action'};
      push @ways, map { { op => $op, action => $action, fact => $_, point => $point } }
        grep { 'write' eq $_->{dir} && $slot eq $_->{slot} && $dialect eq ($_->{session} // '') }
        @{ $point->{links} || [] };
    }
  }
  unless (@ways) {
    die invalid($ctx, 'it is of no slot that this SDK writes in an upload session')
      unless 'link' eq $name && '' eq $slot && $ProjectNameBinarySession::PLUGIN{$dialect};
    ProjectNameBinaryLinkRequest::direct_allowed($ctx);
    return { fact => { url => '', slot => '', dir => 'write', session => $dialect } };
  }
  my $allowed = ProjectNameOption::option($ctx, $ProjectNameOption::DERIVED{allowop});
  my $called = bless { %$ctx, op => { entity => $name } }, ref $ctx;
  my ($held) = grep {
    grep { ProjectNameOption::allows($allowed, $_) } ProjectNameUtilities::op_keys($called, $_)
  } @ways;
  return $held if $held;
  my $option = $ProjectNameOption::OPTION{'allow.op'};
  my @named = @{ $ways[0] }{qw(op action)};
  die $ctx->make_error('point_op_allow', 'Operation "' . join(':', grep { defined } @named)
    . "\" not allowed by SDK option $option->{path} value: \""
    . ProjectNameOption::listed(ProjectNameOption::option($ctx, $option)) . '"');
}

# Ends an upload session at its URL, by a request of no operation.
sub abandon {
  my ($root, $given, $ctrl) = @_;
  my $feature = $root->{client}{_binary};
  my $transfer = { slot => '', direction => 'write', count => 0 };
  ProjectNameBinaryLinkRequest::hookless($root, $ctrl, $transfer, sub {
    my ($ctx) = @_;
    die $feature->_denied($ctx, 'write') if $feature->_option_off('write');
    my $token = slot_token($ctx, $given, ending($ctx, $given));
    my $held = handed_by($ctx, $token);
    $ctx->{point} = $held->{point};
    my $base = ProjectNameBinaryLinkRequest::parsed(
      ProjectNameOption::option($ctx, $ProjectNameOption::OPTION{base}));
    my $link = token_link({ %$token, url => token_url($ctx, $token) }, $held->{fact}, $base);
    my $dialect = session_dialect($feature, $ctx, $held->{fact});
    my $response = request($ctx, $link, $dialect->{abandon}->());
    my $status = $response->{status};
    die ProjectNameBinaryLinkRequest::failed($ctx, $response, 'The upload session could not be ended')
      unless (200 <= $status && $status < 300) || $ENDED{$status};
    ProjectNameUtilities::cancel_body($response);
    $feature->_drop_session($link->{url});
  });
  return;
}


# A session reached at the URL that an answer hands out. The dialect's plugin
# says what each request is and reads what it is answered.
package ProjectNameBinaryLinkWay;

our @ISA = ('ProjectNameBinarySessionWay');

# `last` is the answer by which the upload is complete, and `answer` the JSON
# that it held.
sub new {
  my ($class, $feature, $ctx, $call, $link, $dialect, $size, $token) = @_;
  my $ends = $token ? ProjectNameBinaryLinkRequest::end_of($token->{expires}) : $link->{ends};
  return ProjectNameBinarySessionWay::new($class, {
    feature => $feature, ctx => $ctx, call_name => 'put()', signals => $dialect->{signals},
    call => $call, link => $link, dialect => $dialect, size => $size,
    match => ($token ? $token->{match} : $call->{entity}->match_get),
    # Whether this call opened the session, and has not asked it a thing yet.
    opened => ($token ? 0 : 1),
    ends => ($ends ? $ends->{at} : undef),
    registered => 0, last => undef, answer => undef,
  });
}

sub grain { $_[0]->{dialect}{grain} // 1 }
sub most { $_[0]->{dialect}{most} }
sub empty { $_[0]->{dialect}{empty} // 1 }

sub offset {
  my ($self) = @_;
  my $said = $self->_ask('offset', $self->{dialect}{offset}->($self->{size}));
  die $said->{err} if defined $said->{err};
  my ($offset, $size, $limit, $complete) = @{ $said->{told} }{qw(offset size limit complete)};
  die ProjectNameBinarySession::unfit($self->{ctx})
    if !defined $offset || grep { $ProjectNameUtilities::UNFIT eq ($_ // '') } $offset, $size;
  $self->_begun($offset, $size // $self->{size}, $complete) if $self->{opened} && 0 < $offset;
  $self->{opened} = 0;
  $self->{size} //= $size;
  return { offset => $offset, size => $size, limit => $limit, complete => $complete };
}

sub append {
  my ($self, $cursor, $offset, $length, $final) = @_;
  my $said = $self->_ask('append', $self->{dialect}{append}->($offset, $length, $self->{size}, $final),
    $cursor->slice($offset, $length));
  my $told = $said->{told};
  # An answer that does not say how far it got is as good as lost.
  return { err => ProjectNameBinarySession::unfit($self->{ctx}) }
    if !defined $said->{err} && $ProjectNameUtilities::UNFIT eq ($told->{offset} // '');
  return { offset => $told->{offset}, complete => $told->{complete}, err => $said->{err}, after => $said->{after} };
}

# The slot's token from now on. It outlives the call, so its URL is masked
# for as long as the client lives.
sub keep {
  my ($self, $state, $begun) = @_;
  my ($ctx, $call, $link) = @$self{qw(ctx call link)};
  my $url = $link->{url};
  unless ($self->{registered}) {
    $self->{registered} = 1;
    my $add = $ctx->{utility}{clean_add};
    if (ref $add eq 'CODE') {
      $add->($ctx, $_) for ProjectNameUtilities::capability_forms($ctx, $url);
    }
  }
  my $entity = $call->{entity};
  my $completes = $link->{completes} || {};
  my $token = {
    'binary$' => $ProjectNameBinarySession::TOKEN, entity => $entity->get_name, slot => $call->{slot},
    dialect => $link->{fact}{session}, match => $self->{match}, url => $url,
    size => $state->{size}, offset => $state->{offset}, sha256 => $state->{sha256},
    expires => (defined $self->{ends} ? ProjectNameBinaryLinkRequest::iso_time($self->{ends}) : undef),
    completes => (%$completes ? $completes : undef),
  };
  $self->{feature}->_keep_session($entity, $call->{slot},
    { map { ($_ => $token->{$_}) } grep { defined $token->{$_} } keys %$token }, $begun);
  return;
}

# A session that the API hands out with bytes in it. Nothing shows whose they
# are, so this file follows them only where the caller resumes it.
sub _begun {
  my ($self, $offset, $size, $complete) = @_;
  die ProjectNameBinarySession::conflict($self->{ctx}, 'held a whole file before this call sent any of its '
    . 'own: ask the API for another session') if $complete || (defined $size && $size <= $offset);
  # No token goes without a size, and neither does the upload.
  return unless defined $size;
  $self->keep({ size => $size, offset => $offset }, 1);
  die ProjectNameBinarySession::conflict($self->{ctx}, "held $offset bytes before this call sent any: give "
    . 'token() as the resume option to go on from there, or end it with $client->binary->abort() and ask the '
    . 'API for another');
}

# What an answer says of the session, with its refusal as `err`. A refusal of
# the SDK's own ends the upload.
sub _ask {
  my ($self, $phase, $asked, $source) = @_;
  my ($ctx, $dialect) = @$self{qw(ctx dialect)};
  my $response = eval { ProjectNameBinaryLinkSession::request($ctx, $self->{link}, $asked, $source, $self->{size}) };
  unless ($response) {
    my $err = $@;
    die $err if ProjectNameBinarySession::code_of($err) =~ $ProjectNameBinarySession::REFUSAL;
    return { told => {}, err => $err };
  }

  my $status = $response->{status};
  my $headers = ProjectNameBinarySession::header_map($response->{headers});
  my $taken = (200 <= $status && $status < 300) || grep { $_ == $status } @{ $dialect->{partial} || [] };
  my $record = $taken && $dialect->{bodied} ? ProjectNameBinaryLinkSession::json_of($response) : undef;
  my $told = $dialect->{told}->({
    phase => $phase, status => $status, headers => $headers, record => $record, size => $self->{size} });
  return { told => $told, after => $headers->{'retry-after'}, err => ProjectNameBinaryLinkRequest::failed(
    $ctx, $response, 'The file could not be written in its upload session') } unless $taken;
  if ($told->{complete} // ($told->{offset} // '') eq ($self->{size} // 'unknown')) {
    $self->{last} = $response;
    $self->{answer} = $dialect->{bodied} ? $record : ProjectNameBinaryLinkSession::json_of($response);
  }
  ProjectNameUtilities::cancel_body($response);
  my $ends = ProjectNameBinaryLinkRequest::end_of($told->{expires});
  $self->{ends} = $ends->{at} if $ends;
  return { told => $told };
}

1;
