# ProjectName SDK control

use strict;
use warnings;

package ProjectNameControl;

sub new {
  my ($class, $opts) = @_;
  $opts = {} unless defined $opts && ref($opts) eq 'HASH';
  return bless {
    throw_err => $opts->{throw_err},
    err       => undef,
    explain   => $opts->{explain},
    # Per-call audit actor (used by the audit feature).
    actor     => $opts->{actor},
    # Per-call paging override (read by the paging feature when it is active).
    paging    => $opts->{paging},
    # Set by an entity's binary handle: the slot and the direction its bytes move.
    transfer  => $opts->{transfer},
    # Called as a binary transfer moves, at most every 100 ms and once at the end.
    progress  => $opts->{progress},
    # Cancels the request: a code ref of no arguments, true once cancelled.
    signal    => $opts->{signal},
    # One of the point's declared response types, sent as Accept.
    accept    => $opts->{accept},
    # Headers for this call alone, over the client's headers option.
    headers   => $opts->{headers},
  }, $class;
}

1;
