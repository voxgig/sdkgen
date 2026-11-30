

# Registers this SDK's factory with station when the station library is
# installed. Only its absence is skipped: one that fails to load raises.
begin
  require 'STATIONPKG'
rescue LoadError => e
  raise unless 'STATIONPKG' == e.path
end

# A station library predating the factory table has no provide.
if defined?(STATIONMOD) && STATIONMOD.respond_to?(:provide)
  config = ProjectNameConfig.shared_config
  STATIONMOD.provide(config["main"]["slug"], {
    "construct" => ->(options) { ProjectNameSDK.new(options) },
    "config" => config,
  })
end
