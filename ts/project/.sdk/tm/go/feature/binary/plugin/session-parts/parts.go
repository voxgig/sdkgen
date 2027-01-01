// Package sessionparts is the binary feature's session-parts plugin: a file that
// goes in numbered parts, each by an operation of the API. Its body is in package
// binary, as the generated config imports this package and core holds that config.
package sessionparts

type plugin struct{}

// Plugin is the definition the generated config lists for the binary feature.
var Plugin = plugin{}

func (plugin) PluginName() string { return "session-parts" }
