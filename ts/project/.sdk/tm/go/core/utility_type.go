package core

type Utility struct {
	Clean             func(ctx *Context, val any) any
	CleanAdd          func(ctx *Context, val any)
	CleanAddCall      func(ctx *Context, val any)
	CleanSecret       func(ctx *Context, key string, val any) bool
	CleanExplain      func(ctx *Context)
	Done              func(ctx *Context) (any, error)
	MakeError         func(ctx *Context, err error) (any, error)
	FeatureAdd        func(ctx *Context, f Feature)
	FeatureHook       func(ctx *Context, name string)
	FeatureInit       func(ctx *Context, f Feature)
	Fetcher           FetcherFunc
	MakeFetchDef      func(ctx *Context) (map[string]any, error)
	MakeContext       func(ctxmap map[string]any, basectx *Context) *Context
	MakeOptions       func(ctx *Context) (map[string]any, error)
	MakeRequest       func(ctx *Context) (*Response, error)
	MakeResponse      func(ctx *Context) (*Response, error)
	MakeResult        func(ctx *Context) (*Result, error)
	MakePoint         func(ctx *Context) (map[string]any, error)
	MakeSpec          func(ctx *Context) (*Spec, error)
	MakeUrl           func(ctx *Context) (string, error)
	Param             func(ctx *Context, paramdef *ParamDef) any
	PrepareAuth       func(ctx *Context) (*Spec, error)
	PrepareBody       func(ctx *Context) any
	PrepareHeaders    func(ctx *Context) map[string]any
	PrepareMethod     func(ctx *Context) string
	PrepareParams     func(ctx *Context) map[string]any
	PreparePath       func(ctx *Context) string
	PrepareQuery      func(ctx *Context) map[string]any
	GraphqlBody       func(ctx *Context) any
	GraphqlErrors     func(ctx *Context) bool
	ResultBasic       func(ctx *Context) *Result
	ResultBody        func(ctx *Context) *Result
	ResultHeaders     func(ctx *Context) *Result
	TransformRequest  func(ctx *Context) any
	TransformResponse func(ctx *Context) any
	// The client's Prepare reaches it here: this package cannot import utility.
	DirectParams func(ctx *Context, path string, params map[string]any) map[string]any
	// The constructor reaches it here, for the same reason.
	BareGuard func(inner FetcherFunc) FetcherFunc
	// The body codecs this SDK was generated with, from the generated codec index.
	Codec             Codec
	MultipartBoundary func(ctx *Context) string
	Custom            map[string]any
}

func NewUtility() *Utility {
	u := &Utility{
		Custom: map[string]any{},
	}
	if UtilityRegistrar != nil {
		UtilityRegistrar(u)
	}
	return u
}

func CopyUtility(src *Utility) *Utility {
	u := &Utility{}
	*u = *src
	u.Custom = map[string]any{}
	for k, v := range src.Custom {
		u.Custom[k] = v
	}
	return u
}
