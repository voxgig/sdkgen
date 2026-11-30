

// Registers this SDK's factory with station when the station library is
// loaded, which Composer does first, as a dependency of this package. A
// station library predating the factory table has no provide().
if (function_exists('STATIONNS\provide')) {
    \STATIONNS\provide(ProjectNameConfig::shared_config()['main']['slug'], [
        'construct' => static fn(array $options): ProjectNameSDK => new ProjectNameSDK($options),
        'config' => ProjectNameConfig::shared_config(),
    ]);
}
