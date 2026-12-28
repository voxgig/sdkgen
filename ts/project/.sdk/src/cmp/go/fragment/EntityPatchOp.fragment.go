package entity

type entityPatchOp struct{}

// EJECT-START

func (e *EntyClass) Patch(reqdata map[string]any, ctrl map[string]any) (any, error) {
	utility := e.utility
	ctx := utility.MakeContext(map[string]any{
		"opname":  "patch",
		"ctrl":    ctrl,
		"match":   e.match,
		"data":    e.data,
		"reqdata": reqdata,
	}, e.entctx)

	return e.runOp(ctx, func() {
		e.storeMatch(ctx)
		e.storeData(ctx)
	})
}

// PatchTyped is the statically-typed variant of Patch: it takes an
// EntityNamePatchData and returns an EntityName. It delegates to the untyped
// Patch (identical runtime) and converts at the typed boundary.
func (e *EntyClass) PatchTyped(reqdata EntityNamePatchData, ctrl map[string]any) (EntityName, error) {
	res, err := e.Patch(asData(reqdata), ctrl)
	if err != nil {
		return EntityName{}, err
	}
	return typedFrom[EntityName](res), nil
}

// EJECT-END
