package GOPACKAGE

import (
	station "STATIONPKG"

	"GOMODULE/core"
)

// Registers this SDK's factory with station when the package is linked,
// so a blank import of it is the whole bootstrap.
func init() {
	config := core.SharedConfig()
	meta, _ := config["main"].(map[string]any)
	slug, _ := meta["slug"].(string)

	station.Provide(slug, station.Factory{
		// Construct has no error result, so a constructor error panics, as
		// station's own construction-time failures do.
		Construct: func(options map[string]any) any {
			client, err := core.NewProjectNameSDK(options)
			if nil != err {
				panic(err)
			}
			return client
		},
		Config: config,
	})
}
