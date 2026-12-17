# VENDORED: @voxgig/omni 0.1.0 (perl/lib/Voxgig/Omni.pm)
# Source: https://github.com/voxgig/omni @ f9c0720177a8c52ee5316ea1f1afca81b2d2e097  [tag: sdk-20261216-1154-0]
# License: MIT (c) voxgig - see repository LICENSE. Do not edit: resync from upstream.
package Voxgig::Omni;

# voxgig omni - shared multi-language test runner.

use strict;
use warnings;

use Voxgig::Omni::Util;
use Voxgig::Omni::Runner;

use Exporter 'import';
our @EXPORT_OK = qw(makeRunner);

our $VERSION = '0.1.0';

sub makeRunner {
    my ( $specref, $provider ) = @_;
    return Voxgig::Omni::Runner::makeRunner( $specref, $provider );
}

1;
