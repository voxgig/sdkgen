package core

type Feature interface {
	GetVersion() string
	GetName() string
	GetActive() bool

	Init(ctx *Context, options map[string]any)

	PostConstruct(ctx *Context)
	PostConstructEntity(ctx *Context)
	SetData(ctx *Context)
	GetData(ctx *Context)
	GetMatch(ctx *Context)

	PrePoint(ctx *Context)
	PreSpec(ctx *Context)
	PreRequest(ctx *Context)
	PreResponse(ctx *Context)
	PreResult(ctx *Context)
	PreDone(ctx *Context)
	PreUnexpected(ctx *Context)
	SetMatch(ctx *Context)
}

type Entity interface {
	GetName() string
	Make() Entity
	Data(data ...any) any
	Match(match ...any) any

	MarkDeleted()
	Deleted() bool
}

// ProjectNameEntityBase is the full CRUD contract every generated entity
// implements. Named `...Base`, as in the other targets, because an entity
// struct is `<Entity>Entity`.
type ProjectNameEntityBase interface {
	Entity
	Load(reqmatch map[string]any, ctrl map[string]any) (any, error)
	List(reqmatch map[string]any, ctrl map[string]any) (any, error)
	Create(reqdata map[string]any, ctrl map[string]any) (any, error)
	Update(reqdata map[string]any, ctrl map[string]any) (any, error)
	Patch(reqdata map[string]any, ctrl map[string]any) (any, error)
	Remove(reqmatch map[string]any, ctrl map[string]any) (any, error)
	Stream(action string, args map[string]any, callopts map[string]any) <-chan StreamItem
}

// A StreamItem is one value from an entity's Stream channel: an item of the
// result, or the error that ended the stream, which is sent last.
type StreamItem struct {
	Item any
	Err  error
}

type FetcherFunc func(ctx *Context, fullurl string, fetchdef map[string]any) (any, error)

// ProjectNameEntity is the former name of ProjectNameEntityBase.
//
// Deprecated: use ProjectNameEntityBase.
type ProjectNameEntity = ProjectNameEntityBase

// OptionEntry is one option as the generated table (schema.go's OPTION) holds it.
type OptionEntry struct {
	Slot     int            `json:"slot"`
	Path     string         `json:"path"`
	Home     string         `json:"home,omitempty"`
	Was      []string       `json:"was"`
	Active   bool           `json:"active"`
	Required bool           `json:"required"`
	Secret   bool           `json:"secret"`
	Retired  *string        `json:"retired,omitempty"`
	Unused   *string        `json:"unused,omitempty"`
	Default  any            `json:"default,omitempty"`
	Example  any            `json:"example,omitempty"`
	Earlier  *OptionEarlier `json:"earlier,omitempty"`
	Feature  string         `json:"feature,omitempty"`
	Key      string         `json:"key,omitempty"`

	derive func(options map[string]any) any
}

// OptionEarlier is a former form of an option, refused with Code and Text.
type OptionEarlier struct {
	At   string `json:"at"`
	From string `json:"from"`
	Code string `json:"code"`
	Text string `json:"text"`
}

// ParamDef is one entry of a point's args.params, as the model declares it.
type ParamDef struct {
	Name    string
	Orig    string
	Type    string
	Kind    string
	Reqd    bool
	Example any
}

func ToParamDef(v any) *ParamDef {
	m := ToMapAny(v)
	if m == nil {
		return nil
	}
	pd := &ParamDef{Example: m["example"]}
	pd.Name, _ = m["name"].(string)
	pd.Orig, _ = m["orig"].(string)
	pd.Type, _ = m["type"].(string)
	pd.Kind, _ = m["kind"].(string)
	pd.Reqd, _ = m["reqd"].(bool)
	return pd
}

func ParamDefs(point map[string]any) []*ParamDef {
	list, _ := ToMapAny(point["args"])["params"].([]any)
	out := make([]*ParamDef, 0, len(list))
	for _, entry := range list {
		if pd := ToParamDef(entry); pd != nil {
			out = append(out, pd)
		}
	}
	return out
}
