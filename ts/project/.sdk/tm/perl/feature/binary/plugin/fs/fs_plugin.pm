# ProjectName SDK binary feature: fs plugin
#
# The only code in the SDK that opens a file: path sources, and the
# destinations of save() and saveInto().

use strict;
use warnings;

use File::Basename ();
use File::Spec ();
use Cwd ();
use Fcntl ();
use IO::Handle ();
use Scalar::Util ();
use Errno ();
use Digest::SHA ();
use MIME::Base64 ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../../../../utility/binary.pm"));


# A local file the caller named in their own code. The only reader of a path
# in the SDK: a string anywhere else is content.
package ProjectNameBinaryPathSource;

our @ISA = ('ProjectNameBinarySourceBase');

my $CHUNK = 65536;

# Windows has no such flag: there the source's size is what binds the file.
my $NONBLOCK = eval { Fcntl::O_NONBLOCK() } // 0;

sub new {
  my ($class, $ctx, $path, $opts) = @_;
  $opts = {} unless ref $opts eq 'HASH';
  die $ctx->make_error('binary_source_refused', 'binary->path() takes the path of a file.')
    unless defined $path && !ref $path && '' ne $path;
  my @stat = stat($path);
  die $ctx->make_error('binary_source_refused', 'The file given to binary->path() cannot be read.')
    unless @stat && -r _;
  die $ctx->make_error('binary_source_refused', 'The path given to binary->path() is not a file.')
    unless -f _;
  my $self = bless { kind => 'path', path => $path, size => $stat[7], dev => $stat[0],
    ino => $stat[1] }, $class;
  return $self->_named({ name => $opts->{name} // File::Basename::basename($path),
    type => $opts->{type} });
}

sub size { $_[0]->{size} }
sub replayable { 1 }

# A source serialised anywhere is described: never the path or its name.
sub TO_JSON {
  my ($self) = @_;
  my $desc = { 'binary$' => 'path', size => $self->{size} };
  $desc->{type} = $self->{type} if defined $self->{type};
  return $desc;
}

sub open {
  my ($self, $ctx) = @_;
  return $self->open_at($ctx, 0);
}

# Opened without blocking, so a FIFO put in its place cannot hold the
# process; the open handle is what is checked.
sub open_at {
  my ($self, $ctx, $offset) = @_;
  $offset //= 0;
  my $changed = sub {
    $ctx->make_error('binary_source_refused', 'The file given to binary->path() changed size '
      . 'since it was named.');
  };
  my $fh;
  sysopen($fh, $self->{path}, Fcntl::O_RDONLY() | $NONBLOCK)
    or die ProjectNameFeaturePlugins::_failed($ctx, 'binary_source_refused',
      'The file given to binary->path() cannot be opened');
  binmode($fh);
  my @stat = stat($fh);
  unless (@stat && -f _ && ProjectNameFeaturePlugins::_same_file(\@stat, [$self->{dev}, $self->{ino}])) {
    close $fh;
    die $ctx->make_error('binary_source_refused', 'The path given to binary->path() is no longer '
      . 'the file it named.');
  }
  if ($stat[7] != $self->{size}) {
    close $fh;
    die $changed->();
  }
  unless (defined sysseek($fh, $offset, 0)) {
    my $err = ProjectNameFeaturePlugins::_failed($ctx, 'binary_source_refused',
      'The file given to binary->path() cannot be read');
    close $fh;
    die $err;
  }
  my $left = $self->{size} - $offset;
  return sub {
    if (0 >= $left) {
      close $fh if $fh;
      $fh = undef;
      return undef;
    }
    my $n = sysread($fh, my $buf, $left < $CHUNK ? $left : $CHUNK);
    unless (defined $n) {
      my $err = ProjectNameFeaturePlugins::_failed($ctx, 'binary_source_refused',
        'The file given to binary->path() cannot be read');
      close $fh;
      $fh = undef;
      die $err;
    }
    unless ($n) {
      close $fh;
      $fh = undef;
      die $changed->();
    }
    $left -= $n;
    return $buf;
  };
}


package ProjectNameFeaturePlugins;

# Where a hard link cannot be made: the rename fallback.
my %NO_LINK = map { ($_ => 1) } qw(EPERM ENOTSUP EOPNOTSUPP EXDEV ENOSYS EACCES);

sub _errname {
  my ($name) = grep { $!{$_} } sort keys %!;
  return $name // '';
}

# A file system failure as the SDK's own error, named by its errno alone: a
# platform message can hold the path. Read `$!` at once.
sub _failed {
  my ($ctx, $code, $what) = @_;
  my $errno = _errname() || 'Error';
  return $ctx->make_error($code, "$what ($errno).");
}

# Where the platform reports no inode, any file is the same one.
sub _same_file {
  my ($a, $b) = @_;
  return !$a->[1] || !$b->[1] || ($a->[0] == $b->[0] && $a->[1] == $b->[1]) ? 1 : 0;
}

sub _os_path {
  my ($path) = @_;
  my $bytes = "$path";
  utf8::encode($bytes) if utf8::is_utf8($bytes);
  return $bytes;
}

# The caller's destination, checked before any request: a link or a directory
# there is refused, and an existing file is kept unless overwrite.
sub _fs_target {
  my ($ctx, $path, $opts) = @_;
  die $ctx->make_error('binary_path_refused', 'save() takes the path of the file to write.')
    unless defined $path && !ref $path && '' ne $path;
  my $file = File::Spec->rel2abs(_os_path($path));
  my ($vol, $dirs) = File::Spec->splitpath($file);
  stat(File::Spec->catpath($vol, $dirs, ''))
    or die _failed($ctx, 'binary_path_refused', "The destination's directory cannot be used");
  die $ctx->make_error('binary_path_refused', "The destination's directory is not a directory.")
    unless -d _;
  my @stat = lstat($file);
  unless (@stat) {
    return $file if $!{ENOENT};
    die _failed($ctx, 'binary_path_refused', 'The destination cannot be inspected');
  }
  if (-l _ || !-f _) {
    die $ctx->make_error('binary_path_refused', 'The destination is a '
      . (-l _ ? 'link' : -d _ ? 'directory' : 'special file')
      . ', which a download never writes through.');
  }
  die $ctx->make_error('binary_exists', 'The destination exists; pass overwrite: true to '
    . 'replace it.') unless ref $opts eq 'HASH' && ProjectNameHelpers::is_true($opts->{overwrite});
  return $file;
}

sub _fs_directory {
  my ($ctx, $dir) = @_;
  my $real = defined $dir && !ref $dir ? Cwd::realpath(_os_path($dir)) : undef;
  return $real if defined $real && -d $real;
  die $ctx->make_error('binary_path_refused', 'saveInto() takes an existing directory.');
}

# A name joined to the directory, which the result must stay inside.
sub _fs_inside {
  my ($ctx, $dir, $name) = @_;
  my $base = _os_path($name);
  die $ctx->make_error('binary_path_refused', 'The file name does not stay inside the directory.')
    if '' eq $base || $base =~ m{[/\\]} || '.' eq $base || '..' eq $base;
  return File::Spec->catfile($dir, $base);
}

sub _random_hex {
  my $bytes = '';
  if (CORE::open(my $fh, '<:raw', '/dev/urandom')) {
    read($fh, $bytes, 8);
    close $fh;
  }
  $bytes = pack('N2', int(rand(2**32)), int(rand(2**32))) if 8 != length $bytes;
  return unpack('H*', $bytes);
}

# The start of every partial of a destination; the rest is the random part.
sub _part_prefix {
  my ($file) = @_;
  my (undef, undef, $base) = File::Spec->splitpath($file);
  return '.' . ProjectNameBinary::cut_utf8($base, 232) . '.';
}

my $PART_TAIL = qr/\A[0-9a-f]{16}\.part\z/;

# Windows has no such flag: there the name is held to the opened file.
my $NOFOLLOW = eval { Fcntl::O_NOFOLLOW() } // 0;

sub _sha256_of {
  my ($sha) = @_;
  return MIME::Base64::encode_base64($sha->clone->digest, '');
}

# The partial a resume token names, opened before any request and checked
# on the open handle: this destination's own, never through a link, a
# regular file with one name, of the process's user, holding exactly the
# bytes the token binds. Everything after uses the handle.
sub _fs_resume_part {
  my ($ctx, $file, $token) = @_;
  my $refused = sub {
    $ctx->make_error('binary_resume_invalid', "The resume token does not fit this download: $_[0].");
  };
  my $name = ref $token eq 'HASH' ? $token->{part} : undef;
  my $prefix = _part_prefix($file);
  my $bytes = defined $name && !ref $name ? _os_path($name) : undef;
  die $refused->('it names no partial file of this destination')
    unless defined $bytes && 0 == index($bytes, $prefix)
      && substr($bytes, length $prefix) =~ $PART_TAIL;
  my ($vol, $dirs) = File::Spec->splitpath($file);
  my $part = File::Spec->catpath($vol, $dirs, $bytes);
  my $fh;
  unless (sysopen($fh, $part, Fcntl::O_RDWR() | $NOFOLLOW)) {
    my $errno = _errname() || 'Error';
    die $refused->("its partial file cannot be opened ($errno)");
  }
  binmode($fh);
  my $open = 1;
  my $close = sub { return 1 unless $open; $open = 0; return close($fh) };
  my $kept = eval {
    my @stat = stat($fh);
    die $refused->('its partial file is not a file of this download alone')
      unless @stat && -f _ && 1 == $stat[3] && ($^O eq 'MSWin32' || $stat[4] == $<);
    my @named = lstat($part);
    die $refused->('its partial file is not a file of this download alone')
      unless @named && !-l _ && _same_file(\@named, \@stat);
    die $refused->("its partial file holds $stat[7] bytes, not $token->{offset}")
      unless defined $token->{offset} && $stat[7] == $token->{offset};
    my $sha = Digest::SHA->new(256);
    sysseek($fh, 0, 0);
    for (my $at = 0; $at < $stat[7];) {
      my $n = sysread($fh, my $buf, $stat[7] - $at < $CHUNK ? $stat[7] - $at : $CHUNK);
      last unless $n;
      $sha->add($buf);
      $at += $n;
    }
    die $refused->('its partial file does not hold the bytes it was kept with')
      unless defined $token->{sha256} && _sha256_of($sha) eq $token->{sha256};
    +{ part => $part, fh => $fh, id => [$stat[0], $stat[1]], size => $stat[7], hash => $sha,
      close => $close };
  };
  unless ($kept) {
    my $err = $@;
    $close->();
    die $err;
  }
  return $kept;
}

# A temporary file beside the destination, created afresh and owner-only, or
# a kept partial already opened, moved into place whole or removed, or kept
# for a later resume. A running SHA-256 of what it holds binds a token.
sub _fs_sink {
  my ($ctx, $file, $opts, $kept) = @_;
  my $part = $kept ? $kept->{part} : File::Spec->catpath((File::Spec->splitpath($file))[0, 1],
    _part_prefix($file) . _random_hex() . '.part');
  my $fh = $kept ? $kept->{fh} : undef;
  # Where the platform has no file modes (Windows) the mode is not applied;
  # the exclusive creation still is.
  unless ($kept) {
    sysopen($fh, $part, Fcntl::O_RDWR() | Fcntl::O_CREAT() | Fcntl::O_EXCL(), 0600)
      or die _failed($ctx, 'binary_path_refused', 'The partial file cannot be created');
    binmode($fh);
  }
  my @stat = $kept ? () : stat($fh);
  my $id = $kept ? $kept->{id} : [$stat[0], $stat[1]];
  # Whatever ends the call, an error or a callback leaving it by a loop exit,
  # the partial goes with the sink unless it was moved into place or kept.
  my $guard = ProjectNamePartGuard->new($part, $id);
  my $writing = sub { _failed($ctx, 'binary_path_refused', 'The download cannot be written') };
  my $placing = sub { _failed($ctx, 'binary_path_refused', 'The download cannot be moved into place') };
  my $open = 1;
  my $close = sub {
    if ($open) {
      $open = 0;
      ($kept ? $kept->{close}->() : close($fh)) or die $writing->();
    }
  };
  my $overwrite = ref $opts eq 'HASH' && ProjectNameHelpers::is_true($opts->{overwrite});
  my $hash = $kept ? $kept->{hash} : Digest::SHA->new(256);
  my $position = $kept ? $kept->{size} : 0;

  my $replaced = sub {
    $ctx->make_error($kept ? 'binary_resume_invalid' : 'binary_path_refused',
      'The partial file was replaced while it was written.');
  };

  my $move = sub {
    if ($overwrite) {
      my @at = lstat($file);
      die $ctx->make_error('binary_path_refused', 'The destination became a link or a directory.')
        if @at && (-l _ || !-f _);
      rename($part, $file) or die $placing->();
      return;
    }
    unless (link($part, $file)) {
      my $err = _errname();
      die $ctx->make_error('binary_exists', 'The destination exists; pass overwrite: true to '
        . 'replace it.') if 'EEXIST' eq $err;
      die $placing->() unless $NO_LINK{$err};
      # No hard links here: check, then rename.
      die $ctx->make_error('binary_exists', 'The destination exists; pass overwrite: true to '
        . 'replace it.') if lstat($file);
      rename($part, $file) or die $placing->();
      return;
    }
    unlink($part);
    return;
  };

  # Only the file this sink wrote is ever moved into place or removed.
  my $place = sub {
    die $replaced->() unless _ours($part, $id);
    $move->();
    unless (_ours($file, $id)) {
      unlink($file);
      die $replaced->();
    }
    return;
  };

  my (undef, undef, $partname) = File::Spec->splitpath($part);
  return {
    part => $partname,
    size => sub { $position },
    write => sub {
      my ($chunk) = @_;
      my $at = 0;
      my $start = $position;
      while ($at < length $chunk) {
        my $n = defined sysseek($fh, $position, 0)
          ? syswrite($fh, $chunk, length($chunk) - $at, $at) : undef;
        unless (defined $n) {
          my $err = $writing->();
          # A chunk is kept whole or not at all; a partial that cannot be cut
          # back keeps the position of what it holds.
          $position = $start if $start < $position && truncate($fh, $start);
          die $err;
        }
        $at += $n;
        $position += $n;
      }
      $hash->add($chunk);
    },
    truncate => sub {
      truncate($fh, 0) or die $writing->();
      $position = 0;
      $hash = Digest::SHA->new(256);
    },
    sha256 => sub { _sha256_of($hash) },
    # The partial's bytes so far, for a digest carried over from a token.
    read => sub {
      my $at = 0;
      return sub {
        return undef unless $at < $position;
        defined sysseek($fh, $at, 0) or return undef;
        my $n = sysread($fh, my $buf, $position - $at < $CHUNK ? $position - $at : $CHUNK);
        return undef unless $n;
        $at += $n;
        return $buf;
      };
    },
    keep => sub {
      eval { $fh->sync };
      eval { $close->() };
      $guard->disarm;
    },
    commit => sub {
      $fh->sync or die $writing->();
      $close->();
      $place->();
      $guard->disarm;
    },
    abort => sub {
      eval { $close->() };
      unlink($part) if _ours($part, $id);
      $guard->disarm;
    },
    guard => $guard,
  };
}

sub _ours {
  my ($path, $id) = @_;
  my @now = lstat($path);
  return @now && !-l _ && -f _ && _same_file(\@now, $id) ? 1 : 0;
}

sub binaryFs {
  return {
    name => 'fs',
    source => sub { ProjectNameBinaryPathSource->new(@_) },
    target => \&_fs_target,
    directory => \&_fs_directory,
    inside => \&_fs_inside,
    sink => \&_fs_sink,
    resumePart => \&_fs_resume_part,
  };
}


package ProjectNamePartGuard;

sub new { bless { part => $_[1], id => $_[2], armed => 1 }, $_[0] }

sub disarm { $_[0]->{armed} = 0; return }

sub DESTROY {
  my ($self) = @_;
  local ($!, $@);
  unlink($self->{part})
    if $self->{armed} && (!$self->{id} || ProjectNameFeaturePlugins::_ours($self->{part}, $self->{id}));
  return;
}

1;
