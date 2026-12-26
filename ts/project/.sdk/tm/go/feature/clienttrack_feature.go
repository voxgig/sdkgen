package feature

import (
	"fmt"
	"math/rand"
	"sync"

	"GOMODULE/core"
)

type ClienttrackFeature struct {
	BaseFeature
	client  *core.ProjectNameSDK
	options map[string]any

	// Activity tracking (mirrors the ts client._clienttrack record).
	mu            sync.Mutex
	Session       string
	Requests      int
	LastRequestID string
	ClientName    string
}

func NewClienttrackFeature() *ClienttrackFeature {
	return &ClienttrackFeature{
		BaseFeature: BaseFeature{
			Version: "0.0.1",
			Name:    "clienttrack",
			Active:  true,
		},
	}
}

func (f *ClienttrackFeature) Init(ctx *core.Context, options map[string]any) {
	f.client = ctx.Client
	f.options = options
	f.Active = foptBool(options, "active", false)
	f.Requests = 0
}

func (f *ClienttrackFeature) PostConstruct(ctx *core.Context) {
	if !f.Active {
		return
	}
	f.mu.Lock()
	f.Session = foptStr(f.options, "sessionId", f.genid("session"))
	f.ClientName = f.name()
	f.mu.Unlock()
}

func (f *ClienttrackFeature) PreRequest(ctx *core.Context) {
	if !f.Active {
		return
	}

	spec := ctx.Spec
	if spec == nil {
		return
	}
	if spec.Headers == nil {
		spec.Headers = map[string]any{}
	}

	// Requests at once share the session the first of them sets, and the
	// last request id is the one generated last.
	f.mu.Lock()
	// Lazily establish the session when PostConstruct never fired.
	if f.Session == "" {
		f.Session = foptStr(f.options, "sessionId", f.genid("session"))
	}
	session := f.Session
	f.Requests++
	requestId := f.genid("request")
	f.LastRequestID = requestId
	f.ClientName = f.name()
	f.mu.Unlock()

	h := foptMap(f.options, "headers")
	fheaderSetDefault(spec.Headers, foptStr(h, "agent", "User-Agent"), f.name())
	fheaderSetDefault(spec.Headers, foptStr(h, "client", "X-Client-Id"), session)
	request := foptStr(h, "request", "X-Request-Id")
	spec.Headers[request] = requestId
	fpercall(ctx, request)
}

func (f *ClienttrackFeature) name() string {
	name := foptStr(f.options, "clientName", "ProjectName-SDK")
	version := foptStr(f.options, "clientVersion", "0.0.1")
	return name + "/" + version
}

func (f *ClienttrackFeature) genid(kind string) string {
	if idgen, ok := f.options["idgen"].(func(string) string); ok {
		return idgen(kind)
	}
	id := fmt.Sprintf("%s-%06x%06x%06x", kind[:1],
		rand.Intn(0x1000000), rand.Intn(0x1000000), rand.Intn(0x1000000))
	if len(id) > 20 {
		id = id[:20]
	}
	return id
}
