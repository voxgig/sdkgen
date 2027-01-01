# ProjectName SDK binary feature: digest plugin

use strict;
use warnings;

use Digest::MD5 ();
use Digest::SHA ();
use MIME::Base64 ();

package ProjectNameFeaturePlugins;

# Digest field algorithm names, as Digest::SHA's. MD5 is not one.
my %ALGORITHMS = ('sha-256' => 256, 'sha-512' => 512);

# A hash fed chunk by chunk, read once as padded base64.
sub _hasher {
  my ($algorithm) = @_;
  my $sha = Digest::SHA->new($ALGORITHMS{$algorithm});
  return {
    update => sub { $sha->add($_[0]) },
    digest => sub { MIME::Base64::encode_base64($sha->digest, '') },
  };
}

my %CHECKSUMS = (md5 => sub { Digest::MD5->new }, sha1 => sub { Digest::SHA->new(1) },
  sha256 => sub { Digest::SHA->new(256) }, sha512 => sub { Digest::SHA->new(512) });

# A hash that an upload in parts states, by its name in the model. SHA-1 and MD5
# are for an API that asks for one, and verify no file.
sub _checksum {
  my ($name) = @_;
  my $hash = $CHECKSUMS{$name}->();
  return {
    update => sub { $hash->add($_[0]) },
    digest => sub {
      my ($hex) = @_;
      my $raw = $hash->clone->digest;
      return $hex ? unpack('H*', $raw) : MIME::Base64::encode_base64($raw, '');
    },
  };
}

sub binaryDigest {
  return { name => 'digest', hasher => \&_hasher, checksum => \&_checksum };
}

1;
