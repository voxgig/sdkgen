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

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../../../../utility/binary_source.pm"));


# A local file the caller named in their own code. The only reader of a path
# in the SDK: a string anywhere else is content.
package ProjectNameBinaryPathSource;

our @ISA = ('ProjectNameBinarySourceBase');

my $CHUNK = 65536;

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
  my $self = bless { kind => 'path', path => $path, size => $stat[7] }, $class;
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
  my $changed = sub {
    $ctx->make_error('binary_source_refused', 'The file given to binary->path() changed size '
      . 'since it was named.');
  };
  my $fh;
  CORE::open($fh, '<:raw', $self->{path})
    or die $ctx->make_error('binary_source_refused', 'The file given to binary->path() cannot be '
      . 'read.');
  my @stat = stat($fh);
  if ($stat[7] != $self->{size}) {
    close $fh;
    die $changed->();
  }
  my $left = $self->{size};
  return sub {
    if (0 >= $left) {
      close $fh if $fh;
      $fh = undef;
      return undef;
    }
    my $n = sysread($fh, my $buf, $left < $CHUNK ? $left : $CHUNK);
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
  my ($name) = grep { $!{$_} } 'EEXIST', sort keys %NO_LINK;
  return $name // '';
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
  my @stat = lstat($file);
  return $file unless @stat;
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

# The base name as it goes inside a partial's name: at most `$max` bytes of
# UTF-8, cut before a lead byte.
sub _cut_utf8 {
  my ($base, $max) = @_;
  my $wide = utf8::is_utf8($base);
  my $bytes = $base;
  utf8::encode($bytes) if $wide;
  return $base if $max >= length $bytes;
  my $at = $max;
  $at-- while 0 < $at && 0x80 == (ord(substr($bytes, $at, 1)) & 0xC0);
  $bytes = substr($bytes, 0, $at);
  utf8::decode($bytes) if $wide;
  return $bytes;
}

# A temporary file beside the destination, created afresh and owner-only,
# moved into place whole or removed.
sub _fs_sink {
  my ($ctx, $file, $opts) = @_;
  my ($vol, $dirs, $base) = File::Spec->splitpath($file);
  my $part = File::Spec->catpath($vol, $dirs, '.' . _cut_utf8($base, 232) . '.' . _random_hex()
    . '.part');
  my $fh;
  # Where the platform has no file modes (Windows) the mode is not applied;
  # the exclusive creation still is.
  sysopen($fh, $part, Fcntl::O_WRONLY() | Fcntl::O_CREAT() | Fcntl::O_EXCL(), 0600)
    or die $ctx->make_error('binary_path_refused', 'The destination directory cannot be written.');
  binmode($fh);
  my $open = 1;
  my $close = sub {
    if ($open) {
      $open = 0;
      close($fh) or die "close failed: $!\n";
    }
  };
  my $overwrite = ref $opts eq 'HASH' && ProjectNameHelpers::is_true($opts->{overwrite});

  my $place = sub {
    if ($overwrite) {
      my @stat = lstat($file);
      die $ctx->make_error('binary_path_refused', 'The destination became a link or a directory.')
        if @stat && (-l _ || !-f _);
      rename($part, $file) or die "rename failed: $!\n";
      return;
    }
    unless (link($part, $file)) {
      my $err = _errname();
      die $ctx->make_error('binary_exists', 'The destination exists; pass overwrite: true to '
        . 'replace it.') if 'EEXIST' eq $err;
      die "link failed: $err\n" unless $NO_LINK{$err};
      # No hard links here: check, then rename.
      die $ctx->make_error('binary_exists', 'The destination exists; pass overwrite: true to '
        . 'replace it.') if lstat($file);
      rename($part, $file) or die "rename failed: $!\n";
      return;
    }
    unlink($part);
    return;
  };

  return {
    write => sub {
      my ($chunk) = @_;
      my $at = 0;
      while ($at < length $chunk) {
        my $n = syswrite($fh, $chunk, length($chunk) - $at, $at);
        die "write failed: $!\n" unless defined $n;
        $at += $n;
      }
    },
    commit => sub {
      $fh->sync or die "fsync failed: $!\n";
      $close->();
      $place->();
    },
    abort => sub {
      eval { $close->() };
      unlink($part);
    },
  };
}

sub binaryFs {
  return {
    name => 'fs',
    source => sub { ProjectNameBinaryPathSource->new(@_) },
    target => \&_fs_target,
    directory => \&_fs_directory,
    inside => \&_fs_inside,
    sink => \&_fs_sink,
  };
}

1;
