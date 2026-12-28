package entity

type entityUpdateOp struct{}

// EJECT-START

func (e *EntyClass) Update(reqdata map[string]any, ctrl map[string]any) (any, error) {
	utility := e.utility
	ctx := utility.MakeContext(map[string]any{
		"opname":  "update",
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

// UpdateTyped is the statically-typed variant of Update: it takes an
// EntityNameUpdateData and returns an EntityName. It delegates to the untyped
// Update (identical runtime) and converts at the typed boundary.
func (e *EntyClass) UpdateTyped(reqdata EntityNameUpdateData, ctrl map[string]any) (EntityName, error) {
	res, err := e.Update(asData(reqdata), ctrl)
	if err != nil {
		return EntityName{}, err
	}
	return typedFrom[EntityName](res), nil
}

// EJECT-END
