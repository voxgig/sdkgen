

// Registers this SDK's factory with station. Composer may load this file
// before the station library's, so until provide() exists the factory waits
// in a list the library registers from when it loads. A station library
// predating the factory table has no provide() and reads no list.
(static function (): void {
    $slug = ProjectNameConfig::shared_config()['main']['slug'];
    $factory = [
        'construct' => static fn(array $options): ProjectNameSDK => new ProjectNameSDK($options),
        'config' => ProjectNameConfig::shared_config(),
    ];
    if (function_exists('STATIONNS\provide')) {
        \STATIONNS\provide($slug, $factory);
    } else {
        $GLOBALS['voxgig_station_pending'][] = [$slug, $factory];
    }
})();
