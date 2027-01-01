// Package indirect is the binary feature's indirect plugin: a file that goes
// by a link an operation answers. Its body is in package binary, as the
// generated config imports this package and core holds that config.
package indirect

type plugin struct{}

// Plugin is the definition the generated config lists for the binary feature.
var Plugin = plugin{}

func (plugin) PluginName() string { return "indirect" }
