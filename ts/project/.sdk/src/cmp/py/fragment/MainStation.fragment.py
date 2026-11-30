

# Registers this SDK's factory with station when the station library is
# installed. Only its absence is skipped: one that fails to import raises.
def _station_register():
    import importlib.util

    if importlib.util.find_spec('STATIONPKG') is None:
        return

    station = importlib.import_module('STATIONPKG')

    # A station library predating the factory table has no provide().
    if not callable(getattr(station, "provide", None)):
        return

    from projectname_sdk.config import shared_config
    config = shared_config()
    station.provide(config["main"]["slug"], {
        "construct": lambda options: ProjectNameSDK(options),
        "config": config,
    })


_station_register()
