# ProjectName SDK hmac feature

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use Digest::SHA ();
use MIME::Base64 ();
use POSIX ();
use Scalar::Util ();
use Time::HiRes ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));
require(Cwd::abs_path("$__dir/../utility/media.pm"));
require(Cwd::abs_path("$__dir/../utility/clean.pm"));
require(Cwd::abs_path("$__dir/../utility/transfer.pm"));
require(Cwd::abs_path("$__dir/../utility/option.pm"));
require(Cwd::abs_path("$__dir/../utility/origin.pm"));
require(Cwd::abs_path("$__dir/base_feature.pm"));

# Each attempt that reaches the base transport is signed afresh, with a new
# nonce and timestamp, so a retry is never a replay; a response that never
# reaches the transport is never signed.
package ProjectNameHmacFeature;

our @ISA = ('ProjectNameBaseFeature');

sub new {
  my ($class) = @_;
  my $self = ProjectNameBaseFeature::new($class);
  $self->{version} = '0.0.1';
  $self->{name} = 'hmac';
  $self->{active} = 0;
  $self->{client} = undef;
  $self->{options} = {};
  $self->{format} = undef;
  return $self;
}

sub init {
  my ($self, $ctx, $options) = @_;
  $self->{client} = $ctx->{client};
  $self->{options} = Voxgig::Struct::ismap($options) ? $options : {};
  $self->{active} = ProjectNameHelpers::is_true($self->{options}{active});

  return unless $self->{active};

  $self->{client}{_hmac} //= { 'signed' => 0, 'refused' => 0 };

  $self->{format} = signing_format($ctx);
  return unless defined $self->{format};

  # The signature's header is masked by its name, as a credential header is.
  my $header = $self->{format}{header};
  my $cfg = $ctx->{cleancfg};
  if (Voxgig::Struct::ismap($cfg) && !$ctx->{utility}{clean_secret}->($ctx, $header, '')) {
    push @{ $cfg->{keys} }, ProjectNameCleanSupport::normkey($header);
  }

  my $feature = $self;
  my $utility = $ctx->{utility};
  my $inner = $utility->{fetcher};

  $utility->{fetcher} = sub {
    my ($fctx, $fullurl, $fetchdef) = @_;
    my ($signed, $err) = $feature->sign($fctx, $fullurl, $fetchdef);
    return (undef, $err) if defined $err;
    return $inner->($fctx, $fullurl, $signed);
  };

  # The base transport asks it to sign each redirect hop it follows itself.
  $self->{client}{_signer} = sub { $feature->sign(@_) };
  return;
}

sub sign {
  my ($self, $ctx, $url, $fetchdef) = @_;
  return ($fetchdef, undef) if defined ProjectNameUtilities::bare_of($ctx, $url, $fetchdef);
  my $fmt = $self->{format};
  my %option = map { ($_ => $ProjectNameOption::OPTION{$_}) } qw(system.now system.nonce);
  my $testmode = ProjectNameHelpers::is_true(
    ProjectNameOption::option($ctx, $ProjectNameOption::DERIVED{testmode}));
  my $scheme = signing_scheme($ctx);
  # Each read as the secrets feature resolved it, where it is on.
  my $secret = ProjectNameOption::held_option($ctx, ProjectNameOption::slot_id($scheme, 'secret'));
  my $ident = ProjectNameOption::held_option($ctx, ProjectNameOption::slot_id($scheme, 'id'));
  unless (filled($ident) && filled($secret)) {
    return ($fetchdef, undef) if $testmode;
    return (undef, $self->refuse($ctx, 'hmac_credential',
      'the hmac scheme signs with the ' . slot_path($scheme, 'id') . ' and '
      . slot_path($scheme, 'secret') . ' options, and '
      . slot_path($scheme, filled($ident) ? 'secret' : 'id') . ' is not set'));
  }

  my $key = key_bytes($secret, $fmt->{decode});
  return (undef, $self->refuse($ctx, 'hmac_secret',
    'the ' . slot_path($scheme, 'secret') . " option is not $fmt->{decode}"))
    unless defined $key;

  my $hashed = grep { 'bodyhash' eq $_ } @{ $fmt->{sign} }, @{ $fmt->{value} };
  my $body = $hashed ? body_bytes($ctx, $fetchdef) : '';
  if (ref $body) {
    return (undef, $self->refuse($ctx, 'hmac_body',
      "the hmac scheme hashes the body it signs, and a $$body body cannot be hashed"
      . ' without buffering it'));
  }

  $fetchdef = with_body_type($fetchdef)
    if grep { 'contenttype' eq $_ } @{ $fmt->{sign} }, @{ $fmt->{value} };

  my $seam = $testmode ? { 'now' => ProjectNameOption::option($ctx, $option{'system.now'}),
    'nonce' => ProjectNameOption::option($ctx, $option{'system.nonce'}) } : {};
  # Without a base, as in a test, the URL is a path alone.
  my ($host, $path, $query) = ("$url" =~ m{^(?:[A-Za-z][A-Za-z0-9+.-]*://([^/?#]*))?([^?#]*)(?:\?([^#]*))?});
  $host //= '';
  $host =~ s/^[^@]*@//;
  $query //= '';
  my $nonce = $seam->{nonce};
  $nonce = encode(random_bytes($fmt->{nonce}{bytes}), $fmt->{nonce}{output})
    unless defined $nonce && !ref $nonce;
  my $now = $seam->{now};
  my $ms = defined $now && !ref $now && Scalar::Util::looks_like_number($now)
    ? $now * 1000 : Time::HiRes::time() * 1000;
  my $headers = Voxgig::Struct::ismap($fetchdef->{headers}) ? $fetchdef->{headers} : {};
  my %values = (
    'method' => uc($fetchdef->{method} // 'GET'),
    'path' => $path . ('path+query' eq $fmt->{path} && '' ne $query ? "?$query" : ''),
    'query' => $query,
    'host' => $host,
    'contenttype' => ProjectNameUtilities::header_value($headers, 'content-type'),
    'nonce' => "$nonce",
    'timestamp' => stamp($ms, $fmt->{time}),
    'bodyhash' => $hashed ? encode(digest($fmt->{body}{digest}, $body), $fmt->{body}{output}) : '',
    'id' => "$ident",
  );
  $values{signature} = encode(hmac($fmt->{digest}, $key, fill($fmt->{sign}, \%values)), $fmt->{output});

  $self->{client}{_hmac}{signed} += 1;
  return ({ %$fetchdef, 'headers' => with_header($headers, $fmt->{header}, fill($fmt->{value}, \%values)) },
    undef);
}

sub refuse {
  my ($self, $ctx, $code, $why) = @_;
  $self->{client}{_hmac}{refused} += 1;
  return $ctx->make_error($code, $why);
}

# The chosen set's signing scheme; undef where the client's set signs nothing.
sub signing_scheme {
  my ($ctx) = @_;
  my $set = ProjectNameOption::auth_set($ctx);
  my ($scheme) = grep { Voxgig::Struct::ismap($_) && 'hmac' eq ($_->{kind} // '') }
    @{ Voxgig::Struct::ismap($set) && Voxgig::Struct::islist($set->{scheme}) ? $set->{scheme} : [] };
  return $scheme;
}

sub signing_format {
  my ($ctx) = @_;
  my $scheme = signing_scheme($ctx);
  return defined $scheme ? $scheme->{hmac} : undef;
}

sub slot_path {
  my ($scheme, $slot) = @_;
  my $id = ProjectNameOption::slot_id($scheme, $slot) // $slot;
  my $entry = $ProjectNameOption::OPTION{$id};
  return ref $entry ? $entry->{path} : $id;
}

sub filled {
  my ($value) = @_;
  return defined $value && !ref $value && '' ne $value;
}

sub utf8_bytes {
  my ($text) = @_;
  my $copy = "$text";
  utf8::encode($copy) if utf8::is_utf8($copy);
  return $copy;
}

# The bytes the transport sends, or a ref to the kind of a body it would have to buffer.
sub body_bytes {
  my ($ctx, $fetchdef) = @_;
  my $body = $fetchdef->{body};
  my $specbody = ref $ctx->{spec} ? $ctx->{spec}{body} : undef;
  return \'stream'
    if ProjectNameUtilities::is_stream_body($body) || ProjectNameCleanSupport::is_stream($specbody);
  return \'multipart'
    if 'multipart' eq (ProjectNameHelpers::gpath($ctx->{point}, 'body.kind') // '')
    || ProjectNameUtilities::header_value($fetchdef->{headers}, 'content-type') =~ m{^multipart/}i;
  return '' unless defined $body;
  return utf8_bytes($body);
}

sub key_bytes {
  my ($secret, $decode) = @_;
  if ('hex' eq $decode) {
    return $secret =~ /\A(?:[0-9a-fA-F]{2})+\z/ ? pack('H*', $secret) : undef;
  }
  if ('base64' eq $decode) {
    return undef unless $secret =~ m{\A(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?\z};
    return MIME::Base64::decode_base64($secret);
  }
  return utf8_bytes($secret);
}

sub random_bytes {
  my ($n) = @_;
  my $out = '';
  if (open(my $fh, '<:raw', '/dev/urandom')) {
    read($fh, $out, $n);
    close($fh);
  }
  $out .= chr(int(rand(256))) while length($out) < $n;
  return $out;
}

sub fill {
  my ($parts, $values) = @_;
  my $i = 0;
  return join '', map { $i++ % 2 ? $values->{$_} : $_ } @$parts;
}

sub encode {
  my ($data, $output) = @_;
  return unpack('H*', $data) if 'hex' eq $output;
  my $b64 = MIME::Base64::encode_base64($data, '');
  if ('base64url' eq $output) {
    $b64 =~ tr{+/}{-_};
    $b64 =~ s/=+\z//;
  }
  return $b64;
}

sub stamp {
  my ($ms, $fmt) = @_;
  $ms = POSIX::floor($ms);
  return sprintf('%d', $ms) if 'unixms' eq $fmt;
  my $secs = POSIX::floor($ms / 1000);
  if ('iso' eq $fmt) {
    return POSIX::strftime('%Y-%m-%dT%H:%M:%S', gmtime($secs)) . sprintf('.%03dZ', $ms - $secs * 1000);
  }
  return sprintf('%d', $secs);
}

sub digest {
  my ($name, $data) = @_;
  return 'sha512' eq $name ? Digest::SHA::sha512($data) : Digest::SHA::sha256($data);
}

sub hmac {
  my ($name, $key, $data) = @_;
  $data = utf8_bytes($data);
  return 'sha512' eq $name
    ? Digest::SHA::hmac_sha512($data, $key) : Digest::SHA::hmac_sha256($data, $key);
}

# The type HTTP::Tiny gives a body sent without one.
sub with_body_type {
  my ($fetchdef) = @_;
  my $body = $fetchdef->{body};
  return $fetchdef unless defined $body && !ref $body && length $body
    && '' eq ProjectNameUtilities::header_value($fetchdef->{headers}, 'content-type');
  my $headers = Voxgig::Struct::ismap($fetchdef->{headers}) ? $fetchdef->{headers} : {};
  return { %$fetchdef, 'headers' => with_header($headers, 'content-type', 'application/octet-stream') };
}

# A copy, so the signature never lands in the spec a later attempt starts from.
sub with_header {
  my ($headers, $name, $value) = @_;
  my %out = map { ($_ => $headers->{$_}) } grep { lc($_) ne lc($name) } keys %$headers;
  $out{$name} = $value;
  return \%out;
}

1;
