# ProjectName SDK binary feature: digest plugin

use strict;
use warnings;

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

sub binaryDigest {
  return { name => 'digest', hasher => \&_hasher };
}

1;
