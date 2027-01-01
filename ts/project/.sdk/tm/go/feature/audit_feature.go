package feature

import (
	"sync"

	"GOMODULE/core"
	"GOMODULE/utility"
)

type AuditFeature struct {
	BaseFeature
	client  *core.ProjectNameSDK
	options map[string]any

	// Activity tracking (mirrors the ts client._audit record).
	mu      sync.Mutex
	seq     int
	Records []map[string]any
}

const auditSeenKey = "audit_seen"

func NewAuditFeature() *AuditFeature {
	return &AuditFeature{
		BaseFeature: BaseFeature{
			Version: "0.0.1",
			Name:    "audit",
			Active:  true,
		},
	}
}

func (f *AuditFeature) Init(ctx *core.Context, options map[string]any) {
	f.client = ctx.Client
	f.options = options
	f.Active = foptBool(options, "active", false)
	f.seq = 0
}

func (f *AuditFeature) PreDone(ctx *core.Context) {
	// Outcome reflects the actual result; a non-2xx reaches PreDone before
	// the pipeline errors.
	outcome := "error"
	if ctx.Result != nil && ctx.Result.Ok && ctx.Result.Err == nil {
		outcome = "ok"
	}
	f.emit(ctx, outcome)
}

func (f *AuditFeature) PreUnexpected(ctx *core.Context) {
	f.emit(ctx, "error")
}

func (f *AuditFeature) emit(ctx *core.Context, outcome string) {
	if !f.Active {
		return
	}

	// One record per operation (PreDone + a following PreUnexpected on a
	// failure must not double-log).
	if ctx.Out[auditSeenKey] == true {
		return
	}
	ctx.Out[auditSeenKey] = true

	actor := "anonymous"
	if a := foptStr(f.options, "actor", ""); a != "" {
		actor = a
	}
	if ctx.Ctrl != nil && ctx.Ctrl.Actor != "" {
		actor = ctx.Ctrl.Actor
	}

	entity := "_"
	if ctx.Op != nil {
		entity = ctx.Op.Entity
	}
	filed := utility.OpFiled(ctx)

	record := map[string]any{
		"ts":            foptNow(f.options)(),
		"actor":         actor,
		"entity":        entity,
		"op":            filed.Op,
		"outcome":       outcome,
		"correlationId": ctx.Id,
	}
	if ctx.Result != nil {
		record["status"] = ctx.Result.Status
	}
	if "" != filed.Action {
		record["action"] = filed.Action
	}
	if moved := transferMoved(ctx); nil != moved {
		record["slot"] = moved.slot
		if "" != moved.via {
			record["via"] = moved.via
		}
		if moved.streamed {
			record["streamed"] = true
		} else {
			record["bytes"] = moved.bytes
		}
	}

	// The sequence number is taken with the append, so the records stay in
	// its order when requests run at once.
	f.mu.Lock()
	f.seq++
	record["seq"] = f.seq
	record = fclean(ctx, record)
	f.Records = append(f.Records, record)
	max := foptInt(f.options, "max", 1000)
	for 0 < len(f.Records) && max < len(f.Records) {
		f.Records = f.Records[1:]
	}
	f.mu.Unlock()

	fsink(f.options["sink"], record)
}
