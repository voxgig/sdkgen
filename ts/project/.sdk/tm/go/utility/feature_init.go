package utility

import (
	"GOMODULE/core"
)

func featureInitUtil(ctx *core.Context, f core.Feature) {
	fopts := core.FeatureOptions(ctx, f.GetName())
	if true == fopts["active"] {
		f.Init(ctx, fopts)
	}
}
