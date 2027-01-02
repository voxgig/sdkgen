# ProjectName SDK binary feature: resume plugin
#
# A save() that survives a broken body, and the token that resumes a kept
# partial in another call. What it needs of the feature it is handed as code
# references, so neither requires the other.

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use Scalar::Util ();
use JSON::PP ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../../../../utility/transfer.pm"));


package ProjectNameBinaryResume;

my $ATTEMPTS = 5;

# Failures another attempt cannot mend.
my %FINAL = map { ($_ => 1) } qw(binary_truncated binary_too_large binary_digest_mismatch
  binary_type_unexpected binary_changed binary_range_ignored binary_resume_invalid
  binary_path_refused binary_exists request_aborted request_status
  binary_link_refused binary_link_missing binary_link_expired binary_link_failed);

my $CANONICAL = JSON::PP->new->canonical->allow_nonref->allow_blessed->convert_blessed;

sub _code {
  my ($err) = @_;
  return Scalar::Util::blessed($err) && $err->can('code') ? ($err->code // '') : '';
}

# Only a strong validator names one version of a file.
sub strong {
  my ($etag) = @_;
  return defined $etag && !ref $etag && $etag =~ /\A\s*"[^"]*"\s*\z/ ? 1 : 0;
}

sub _trim {
  my ($text) = @_;
  $text = defined $text ? "$text" : '';
  $text =~ s/\A\s+|\s+\z//g;
  return $text;
}

# A partial answer that continues a partial file: the same strong
# validator, from the offset, to the end of the file. The file's length, or
# undef where it does not continue; one not yet known is the answer's.
sub continues {
  my ($env, $res, $offset, $total, $etag) = @_;
  return undef unless ref $res && 206 == ($res->{status} // 0) && strong($etag);
  my $range = ProjectNameUtilities::content_range($env->{header_value}->($res->{headers},
    'content-range'));
  return undef unless _trim($env->{header_value}->($res->{headers}, 'etag')) eq $etag
    && $range && $range->{first} == $offset;
  my $end = $total // $range->{total} // $range->{last} + 1;
  return (!defined $total || (defined $range->{total} && $range->{total} == $total))
    && $range->{last} == $end - 1 ? $end : undef;
}

sub _plain { JSON::PP->new->decode($CANONICAL->encode([$_[0]]))->[0] }

sub _invalid {
  my ($ctx, $why) = @_;
  return $ctx->make_error('binary_resume_invalid', "The resume token does not fit this download: $why.");
}

# A link signed anew names its file by another query. The token an error
# carries holds the masked text of its URL.
sub _same_link {
  my ($ctx, $held, $url) = @_;
  return defined $held || defined $url ? 0 : 1 unless defined $held && defined $url;
  return 1 if $held eq $url || $held eq $ctx->{utility}{clean}->($ctx, $url);
  my ($from, $to) = map { ProjectNameUtilities::parse_url($_) } $held, $url;
  return $from && $to && $from->{path} eq $to->{path}
    && ProjectNameUtilities::_url_origin($from) eq ProjectNameUtilities::_url_origin($to) ? 1 : 0;
}

# A token the caller kept, checked against the call that would use it.
sub check {
  my ($ctx, $token, $call) = @_;
  die _invalid($ctx, 'it is not a resume token')
    unless ref $token eq 'HASH' && 'resume' eq ($token->{'binary$'} // '');
  die _invalid($ctx, 'it is for another entity or slot')
    unless defined $token->{entity} && !ref $token->{entity} && $token->{entity} eq ($call->{entity} // '')
      && defined $token->{slot} && !ref $token->{slot} && $token->{slot} eq ($call->{slot} // '');
  die _invalid($ctx, 'it is for another record')
    unless ProjectNameUtilities::same_match($ctx, $token->{match}, $call->{match});
  die _invalid($ctx, 'it is for a file at another link') unless _same_link($ctx, $token->{url}, $call->{url});
  die _invalid($ctx, 'it holds no strong validator') unless strong($token->{etag});
  my ($offset, $size) = ($token->{offset}, $token->{size});
  die _invalid($ctx, 'its offset is not within its size')
    unless ProjectNameUtilities::safe_digits($offset) && ProjectNameUtilities::safe_digits($size)
      && 1 <= $offset && $offset < $size;
  die _invalid($ctx, "it does not bind its partial file's content")
    unless defined $token->{sha256} && !ref $token->{sha256}
      && $token->{sha256} =~ m{\A[A-Za-z0-9+/]{43}=\z};
  return {
    'binary$' => 'resume', entity => $token->{entity}, match => _plain($token->{match} // {}),
    slot => $token->{slot}, part => (defined $token->{part} && !ref $token->{part}
      ? "$token->{part}" : ''),
    offset => 0 + $offset, size => 0 + $size, etag => $token->{etag}, sha256 => $token->{sha256},
  };
}

# A download into a file that survives a broken body: asked again from the
# verified offset with If-Range, appended where the answer is the same
# version, restarted from zero where it is not, and never a file that joins
# one version to another. Runs in the receive step, so the operation is still
# one. Perl reads a body synchronously: the answer a failure leaves behind
# is cancelled before the next request.
sub receive {
  my ($feature, $env, $ctx, $response, $transfer, $expect, $out) = @_;
  my $opts = $feature->{options};
  my $from = $transfer->{resumeFrom};
  # A range the caller asked for is one answer, never resumed.
  my $attempts = defined $transfer->{range} && !$from ? 1
    : ProjectNameUtilities::numeric_option($opts->{attempts}, $ATTEMPTS, 1);
  my $restart = !ProjectNameHelpers::is_false($opts->{restart});
  my $identity = !ProjectNameHelpers::is_false($opts->{identity});
  my $digests = $feature->{plugins}{digest};
  my $hasher = sub { $_[0] && $digests ? $digests->{hasher}->($_[0]{algorithm}) : undef };
  my $header = $env->{header_value};
  my $signal = $ctx->{ctrl} ? $ctx->{ctrl}{signal} : undef;
  my %shorts;

  my $res = $response;
  my $etag = _trim($header->($res->{headers}, 'etag'));
  my $total = $expect->{length};
  my $digest = $expect->{digest};
  my $offset = 0;
  # A continuation's own digest: of its part, never of the file.
  my $part;
  my $owner = $transfer->{owner} || $ctx->{entity};

  # An answer is let go once, whoever asks for it first.
  my @gone;
  my $let_go = sub {
    my ($answer) = @_;
    my $at = Scalar::Util::refaddr($answer);
    return if !defined $at || grep { $at == Scalar::Util::refaddr($_) } @gone;
    push @gone, $answer;
    $env->{cancel_body}->($answer);
  };

  my $fail = sub {
    my ($failure) = @_;
    my $err = ProjectNameUtilities::body_failure($ctx, $failure, $offset, $total);
    $let_go->($res);
    # A partial is kept only while it holds exactly the bytes its token binds.
    my $keep = $transfer->{keepPartial} && 0 < $offset && $offset == $out->{size}->()
      && strong($etag) && defined $total && $offset < $total
      && 'binary_digest_mismatch' ne _code($err);
    if ($keep) {
      $out->{keep}->();
      my $token = {
        'binary$' => 'resume', entity => $owner->get_name, match => _plain($owner->match_get // {}),
        slot => $transfer->{slot}, part => $out->{part}, offset => $offset, size => $total,
        etag => $etag, sha256 => $out->{sha256}->(),
      };
      my $url = ProjectNameBinaryFeature::_url_of($owner);
      if (defined $url) {
        $token->{url} = $url;
        $ctx->{utility}{clean_add}->($ctx, $_) for ProjectNameUtilities::capability_forms($ctx, $url);
      }
      $feature->_keep_token($owner, $transfer->{slot}, $token);
      $err->{resume} = _plain($token) if Scalar::Util::blessed($err) && Scalar::Util::reftype($err) eq 'HASH';
    }
    else {
      $out->{abort}->();
      $feature->_drop_token($owner, $transfer->{slot}, $out->{part});
    }
    die $err;
  };

  # The Content-Digest a continuation offers, checked over its own bytes.
  my $part_of = sub {
    my ($answer) = @_;
    my $offered = '' ne ProjectNameUtilities::content_coding($answer->{headers}) || !$digests
      ? undef : $env->{offered_digest}->($header->($answer->{headers}, 'content-digest'));
    $fail->($ctx->make_error('binary_digest_mismatch', "The server's $offered->{algorithm} digest "
      . 'is not a base64 value.')) if $offered && $offered->{invalid};
    $part = $offered ? { digest => $offered, hash => $hasher->($offered) } : undef;
  };

  # A whole answer (a 200) replaces whatever the partial held.
  my $whole = sub {
    my ($answer, $ex) = @_;
    $out->{truncate}->();
    $offset = 0;
    $total = $ex->{length};
    $digest = $ex->{digest};
    $etag = _trim($header->($answer->{headers}, 'etag'));
  };

  # A token's partial takes only its continuation, or a whole file where a
  # restart is allowed; anything else leaves it as it was.
  if ($from) {
    if (defined continues($env, $res, $from->{offset}, $from->{size}, $from->{etag})) {
      $offset = $from->{offset};
      $total = $from->{size};
      $digest = $expect->{coded} ? undef
        : $transfer->{digest} // $env->{offered_digest}->($header->($res->{headers}, 'repr-digest'));
      $fail->($ctx->make_error('binary_digest_mismatch', "The server's $digest->{algorithm} digest "
        . 'is not a base64 value.')) if $digest && $digest->{invalid};
      $digest = undef unless $digests;
      # Only a digest of the whole file can stand for it.
      if (!$digest && ProjectNameHelpers::is_true($opts->{requireDigest})) {
        $let_go->($res);
        $out->{keep}->();
        die $ctx->make_error('binary_digest_required', 'The server offered no digest of the whole '
          . 'file with the rest of it, and this SDK requires one (option '
          . ProjectNameOption::feature_path('binary', 'requireDigest') . ').');
      }
      $part_of->($res);
      $transfer->{restarted} = 0;
    }
    elsif (206 == $res->{status} || !$restart) {
      $let_go->($res);
      $out->{keep}->();
      die _invalid($ctx, 'the server answered a range other than the rest of the file')
        if 206 == $res->{status};
      die $ctx->make_error('binary_changed', 'The file changed since the partial was kept.')
        if $etag ne $from->{etag};
      die _invalid($ctx, 'the server answered the whole file where the rest was asked for');
    }
    else {
      eval { $whole->($res, $expect); 1 } or $fail->($@);
      $transfer->{restarted} = 1;
    }
  }

  my $hash = $hasher->($digest);
  if ($hash && 0 < $offset) {
    my $reader = $out->{read}->();
    while (defined(my $chunk = $reader->())) {
      $hash->{update}->($chunk);
    }
  }
  $transfer->{total} = $total;
  $transfer->{count} = $offset;

  # One answer's body appended to the partial: undef when it is whole. The
  # answer is let go however its body ends, before the rest is asked for.
  my $drain = sub {
    my $answer = $res;
    my $next = $env->{body_chunks}->($answer);
    my $ok = eval {
      while (1) {
        die $ctx->make_error('request_aborted', 'request aborted')
          if ProjectNameHelpers::cancelled($signal);
        my $chunk = $next->();
        last unless defined $chunk;
        $chunk = ProjectNameBinary::to_bytes($chunk);
        my $len = length $chunk;
        next unless $len;
        die $ctx->make_error('binary_truncated', "The server sent more than the $total bytes it "
          . 'declared.') if defined $total && $total < $offset + $len;
        die $ctx->make_error('binary_too_large', "response: body is longer than "
          . "$expect->{capname} ($expect->{cap} bytes)")
          if defined $expect->{cap} && $expect->{cap} < $offset + $len;
        $hash->{update}->($chunk) if $hash;
        $part->{hash}{update}->($chunk) if $part && $part->{hash};
        $out->{write}->($chunk);
        $offset += $len;
        $transfer->{count} = $offset;
        $transfer->{tick}->();
      }
      1;
    };
    my $err = $@;
    $let_go->($answer);
    # A read the signal interrupted fails as the cancel it was.
    return ProjectNameHelpers::cancelled($signal)
      ? $ctx->make_error('request_aborted', 'request aborted') : $err // 'body failed' unless $ok;
    if (defined $total && $offset != $total) {
      my $short = $ctx->make_error('binary_truncated', "The server sent $offset of the $total bytes "
        . 'it declared.');
      $shorts{ Scalar::Util::refaddr($short) } = 1;
      return $short;
    }
    return undef;
  };

  my $resumable = sub {
    my ($err) = @_;
    return defined $err && (ref $err && $shorts{ Scalar::Util::refaddr($err) }
      || !$FINAL{ _code($err) }) && !ProjectNameHelpers::cancelled($signal) ? 1 : 0;
  };

  # The rest of the file asked again, from what is verified so far: by its
  # link where it has one.
  my $again = sub {
    my $range = "bytes=$offset-" . (defined $total ? $total - 1 : '');
    if (ref $transfer->{again} eq 'CODE') {
      my $answer = eval { $transfer->{again}->($ctx, { range => $range, 'if-range' => $etag }) };
      return $answer // $@;
    }
    my $step = $ctx->{spec} ? $ctx->{spec}{step} : undef;
    my ($def, $err) = $ctx->{utility}{make_fetch_def}->($ctx);
    $ctx->{spec}{step} = $step if $ctx->{spec};
    return $err if $err;
    my $was = ref $def->{headers} eq 'HASH' ? $def->{headers} : {};
    my %headers = map { ($_ => $was->{$_}) } grep { 'range' ne lc $_ && 'if-range' ne lc $_ } keys %$was;
    $headers{range} = $range;
    $headers{'if-range'} = $etag;
    $def->{headers} = \%headers;
    my ($got, $gerr);
    my $ok = eval {
      ($got, $gerr) = $feature->_ready($ctx, $transfer, $def->{method},
        sub { $ctx->{utility}{fetcher}->($ctx, $def->{url}, $def) });
      1;
    };
    return $@ // 'request failed' unless $ok;
    if (defined $gerr) {
      ProjectNameUtilities::cancel_body($got);
      return $gerr;
    }
    return ref $got eq 'HASH' ? ProjectNameResponse->new($got) : Scalar::Util::blessed($got) ? $got
      : 'no response';
  };

  my $attempt = 1 + ($transfer->{attempt} || 0);
  $transfer->{attempt} = $attempt;
  for (my $failure = $drain->(); defined $failure; $failure = $drain->()) {
    $fail->($failure) if !$resumable->($failure) || 0 == $offset || !strong($etag)
      || $attempts <= $attempt;

    while (1) {
      $transfer->{attempt} = 1 + $attempt;
      my $next = $again->();
      $attempt = $transfer->{attempt};
      unless (Scalar::Util::blessed($next) && $next->isa('ProjectNameResponse')) {
        $fail->($next) if $attempts <= $attempt || !$resumable->($next);
        next;
      }

      if (206 == $next->{status}) {
        $res = $next;
        my $end = continues($env, $next, $offset, $total, $etag);
        $fail->($ctx->make_error('binary_truncated', 'The server answered a resume with a range '
          . 'other than the rest of the file.')) unless defined $end;
        $total = $end;
        $transfer->{total} = $total;
        eval { ProjectNameUtilities::answered_file($ctx, $next->{headers}, $identity, $transfer->{media}); 1 }
          or $fail->($@);
        $part_of->($next);
        $transfer->{restarted} = 0;
        last;
      }

      if (200 == $next->{status}) {
        my $answered = _trim($header->($next->{headers}, 'etag'));
        if (!$restart && $answered ne $etag) {
          $res = $next;
          $fail->($ctx->make_error('binary_changed', 'The file changed during the download, and '
            . 'this SDK does not restart one (option restart: false).'));
        }
        my $asked = $transfer->{range};
        $transfer->{range} = undef;
        my $ex = eval { $feature->_expect($ctx, $next, $transfer, 'sink') };
        my $err = $@;
        $transfer->{range} = $asked;
        $res = $next;
        $fail->($err) unless $ex;
        $part = undef;
        unless (eval { $whole->($next, $ex); 1 }) {
          my $err = $@;
          # Raised as it is, past fail(): the answer in hand and the partial
          # are still let go, and a token naming the partial goes too.
          $let_go->($res);
          $out->{abort}->();
          $feature->_drop_token($owner, $transfer->{slot}, $out->{part});
          die $err;
        }
        $expect = $ex;
        $hash = $hasher->($digest);
        $transfer->{total} = $total;
        $transfer->{count} = 0;
        $transfer->{restarted} = 1;
        last;
      }

      $res = $next;
      $fail->($ctx->make_error('binary_truncated', "The download broke at $offset"
        . (defined $total ? " of $total" : '') . " bytes, and a resume was answered with status "
        . "$next->{status}."));
    }
  }

  $fail->($ctx->make_error('binary_digest_mismatch', 'The rest of the file does not match its '
    . "$part->{digest}{algorithm} digest."))
    if $part && $part->{hash} && $part->{hash}{digest}->() ne $part->{digest}{value};

  if ($hash) {
    $fail->($ctx->make_error('binary_digest_mismatch', 'The file does not match its '
      . "$digest->{algorithm} digest.")) if $hash->{digest}->() ne $digest->{value};
    $transfer->{info} = { %{ $transfer->{info} || {} },
      digest => { algorithm => $digest->{algorithm}, verified => Voxgig::Struct::JTRUE() } };
  }
  elsif ($digest) {
    $transfer->{info} = { %{ $transfer->{info} || {} },
      digest => { algorithm => $digest->{algorithm}, verified => Voxgig::Struct::JFALSE() } };
  }

  unless (eval { $out->{commit}->(); 1 }) {
    my $err = $@;
    eval { $out->{abort}->() };
    die $err;
  }
  $feature->_drop_token($owner, $transfer->{slot}, $out->{part});
  return;
}


package ProjectNameFeaturePlugins;

sub binaryResume {
  return {
    name => 'resume',
    check => \&ProjectNameBinaryResume::check,
    receive => \&ProjectNameBinaryResume::receive,
  };
}

1;
