
# Registers this SDK's factory with station when the station library is
# present. Only its absence is skipped: one that fails to load dies. The
# station feature loads its own copy by file path, which require cannot see.
unless (grep { m{(?:^|/)Voxgig/Station\.pm$} } keys %INC) {
  local $@;
  eval { require Voxgig::Station; 1 }
    or $@ =~ m{^Can't locate Voxgig/Station\.pm in \@INC}
    or die $@;
}

# A station library predating the factory table has no provide.
if (Voxgig::Station->can('provide')) {
  my $config = ProjectNameConfig::shared_config();
  Voxgig::Station->provide($config->{main}{slug}, {
    construct => sub { return ProjectNameSDK->new($_[0]) },
    config => $config,
  });
}

1;
