package feature

import (
	"encoding/base64"
	"encoding/json"
	"fmt"
	neturl "net/url"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	vs "github.com/voxgig/struct"

	"GOMODULE/core"
	plugin "GOMODULE/feature/secrets/plugin"
	sekreto "GOMODULE/feature/secrets/sekreto"
	"GOMODULE/utility"
)

type SecretsFeature struct {
	BaseFeature
	client  *core.ProjectNameSDK
	rootctx *core.Context
	options map[string]any

	declared bool

	// The set's schemes, the target's index among them (-1: none), and whether it is alone.
	schemes  []map[string]any
	targetat int
	lone     bool
	tokenid  string
	slot     map[string]any

	// The chain's name per record asked, the records each scheme sends, and what resolved.
	names map[string]string
	ids   []string
	sends map[string]bool
	held  map[string]string

	secretname  string
	refreshname string
	clientnames [2]string
	cache       bool
	sek         *sekreto.Sekreto

	exchange     *secretsExchange
	refresh      string
	clientid     string
	clientsecret string

	mu        sync.Mutex
	resolving *secretsCall
	buying    *secretsBuy
	initerr   error

	cred string

	// Unix milliseconds; zero when the token bought stated no life.
	renewat int64
}

// Milliseconds the token purchase may take.
const secretsExchangeTimeout = 30000

type secretsExchange struct {
	grant    string
	path     string
	url      string
	method   string
	request  string
	response string
	scope    string
	statuses []int
	retries  int
	redirect string
}

const secretsGrantClient = "client_credentials"

// An env store holds these as CLIENT_ID and CLIENT_SECRET.
const secretsClientID = "client.id"
const secretsClientSecret = "client.secret"

type secretsCall struct {
	done chan struct{}
	err  error
}

type secretsBuy struct {
	done  chan struct{}
	token string
	err   error
}

// The credentials the client was given in code, each under its record's own name.
type givenProvider map[string]string

func (given givenProvider) Lookup(name string) (string, bool, error) {
	value, has := given[name]
	return value, has, nil
}

func (given givenProvider) Describe() string { return "options" }

func NewSecretsFeature() *SecretsFeature {
	return &SecretsFeature{
		BaseFeature: BaseFeature{
			Version: "0.1.0",
			Name:    "secrets",
			Active:  true,
		},
	}
}

// Sekreto is the LIVE instance, for callers who want arbitrary secrets or
// redaction (the go spelling of ts's public sekreto() accessor). Never a
// clone: sekreto holds provider state that has to stay live to be worth
// anything.
func (f *SecretsFeature) Sekreto() *sekreto.Sekreto {
	return f.sek
}

func (f *SecretsFeature) Init(ctx *core.Context, options map[string]any) {
	f.client = ctx.Client
	f.rootctx = ctx
	f.options = options
	f.Active = foptBool(options, "active", false)

	// The client's set gives each scheme's kind and placement, auth on or off. A
	// bought token goes to the scheme that buys one, else the first that sends one.
	f.schemes = core.SetSchemes(core.DeclaredSet(ctx))
	f.targetat = slices.IndexFunc(f.schemes, func(s map[string]any) bool { return f.Name == s["feature"] })
	if f.targetat < 0 {
		f.targetat = slices.IndexFunc(f.schemes, func(s map[string]any) bool { return "hmac" != s["kind"] })
	}
	target := f.target()
	f.lone = 1 == len(f.schemes)
	f.declared = nil != core.ConfigOption(ctx, core.OPTION["auth"])
	f.tokenid = core.SlotId(target, "")
	f.slot = map[string]any{}
	if f.Name == target["feature"] {
		f.slot = core.ToMapAny(target["slot"])
	}

	if !f.Active {
		return
	}

	// The provider chain is asked for each credential by its option's id, or
	// for the one of a set of one scheme by the name the caller gives.
	named := foptStr(options, "name", "")
	nameOf := func(scheme map[string]any, id string) string {
		if f.lone && "" != named && id == core.SlotId(scheme, "") {
			return named
		}
		return id
	}
	f.secretname = named
	if nil != target && "" != f.tokenid {
		f.secretname = nameOf(target, f.tokenid)
	}
	// A refresh token is asked for by its record's id, else the credential's name.
	f.refreshname = f.secretname
	if refreshid := f.slotid("refresh"); "" != refreshid {
		f.refreshname = refreshid
		if f.lone && "" != named {
			f.refreshname = named
		}
	}
	f.cache = foptBool(options, "cache", true)

	// A set with no scheme to place a bought token buys none.
	xopts := foptMap(options, "exchange")
	if nil != target && foptBool(xopts, "active", false) {
		statuses := []int{}
		for _, s := range foptList(xopts, "statuses") {
			statuses = append(statuses, core.ToInt(s))
		}
		if 0 == len(statuses) {
			statuses = []int{401}
		}
		f.exchange = &secretsExchange{
			grant:    "refresh_token",
			path:     foptStr(xopts, "path", "auth/token"),
			url:      foptStr(xopts, "url", ""),
			method:   foptStr(xopts, "method", "POST"),
			request:  foptStr(xopts, "request", "refresh_token"),
			response: foptStr(xopts, "response", "access_token"),
			scope:    foptStr(xopts, "scope", ""),
			statuses: statuses,
			retries:  foptInt(xopts, "retries", 1),
			redirect: "refuse",
		}
		if secretsGrantClient == foptStr(xopts, "grant", "") {
			f.exchange.grant = secretsGrantClient
		}
		if "same-origin" == foptStr(xopts, "redirect", "refuse") {
			f.exchange.redirect = "same-origin"
		}
	}

	given := map[string]string{}
	give := func(name string, value string) {
		if "" == value {
			return
		}
		f.register(value)
		if "" != name {
			given[name] = value
		}
	}
	value := func(id string) string {
		if "" == id {
			return ""
		}
		text, _ := core.Option(ctx, core.OPTION[id]).(string)
		return text
	}

	// With the exchange on, the chain holds what buys a buying scheme's token.
	f.names = map[string]string{}
	f.ids = []string{}
	f.sends = map[string]bool{}
	for i, scheme := range f.schemes {
		if nil != f.exchange && i == f.targetat {
			continue
		}
		ids := []string{core.SlotId(scheme, "")}
		if f.Name != scheme["feature"] {
			slot := core.ToMapAny(scheme["slot"])
			ids = []string{}
			for _, key := range slotOrder(slot) {
				id, _ := slot[key].(string)
				ids = append(ids, id)
			}
		}
		for _, id := range ids {
			if _, has := f.names[id]; "" != id && !has {
				f.names[id] = nameOf(scheme, id)
				f.ids = append(f.ids, id)
				give(nameOf(scheme, id), value(id))
				if id == core.SlotId(scheme, "") {
					f.sends[id] = true
				}
			}
		}
	}

	// The exchange reads the records of the scheme it buys for, where the
	// set has one, else the feature's own options.
	f.clientnames = [2]string{secretsClientID, secretsClientSecret}
	if nil != f.exchange && secretsGrantClient == f.exchange.grant {
		for i, key := range []string{"id", "secret"} {
			if id := f.slotid(key); "" != id {
				f.clientnames[i] = id
				give(id, value(id))
			} else {
				give(f.clientnames[i], foptStr(xopts, "client"+key, ""))
			}
		}
		if id := f.slotid("scope"); "" != id {
			f.exchange.scope = value(id)
		}
	} else if nil != f.exchange {
		if id := f.slotid("refresh"); "" != id {
			give(f.refreshname, value(id))
		} else {
			give(f.refreshname, foptStr(xopts, "refresh", ""))
		}
	}

	specs := []*sekreto.ProviderSpec{}

	if 0 < len(given) {
		specs = append(specs, &sekreto.ProviderSpec{Provider: givenProvider(given)})
	}

	for _, p := range foptList(options, "providers") {
		switch v := p.(type) {
		case *sekreto.ProviderSpec:
			specs = append(specs, v)
		case sekreto.Provider:
			specs = append(specs, &sekreto.ProviderSpec{Provider: v})
		case map[string]any:
			spec, err := sekreto.SpecOf(v)
			if nil != err {
				f.initerr = err
				continue
			}
			specs = append(specs, spec)
		default:
			f.initerr = sekreto.Fail(
				"sekreto: not a provider or a provider spec: " + fmt.Sprint(v))
		}
	}

	// The plugin DEFINITIONS the model selected for this feature, emitted
	// by Config generically from the catalogue's active `plugin.def`
	// entries. Upstream sekreto's contract since the registry was retired:
	// a kind not passed in Plugins is unknown to this Sekreto, so the
	// model's choice of plugin groups IS the SDK's provider vocabulary.
	plugs := []plugin.Definition{}
	for _, d := range core.FeaturePlugins(f.Name) {
		if def, is := d.(plugin.Definition); is {
			plugs = append(plugs, def)
		}
	}

	sek, err := sekreto.New(&sekreto.Options{
		Providers: specs,
		Plugins:   plugs,
		NoCache:   !f.cache,
		Refuse: func(method string, url string) error {
			return utility.GetOnlyRefusal(url, method)
		},
	})
	if nil != err {
		// Init cannot fail the construction the way ts's throwing init
		// does; the transport gate below refuses to send instead, which
		// keeps a misconfigured chain fail-closed rather than silently
		// unauthenticated.
		f.initerr = err
		return
	}
	f.sek = sek

	self := f
	inner := ctx.Utility.Fetcher
	ctx.Utility.Fetcher = func(ctx2 *core.Context, url string, fetchdef map[string]any) (any, error) {
		return self.transport(ctx2, url, fetchdef, inner)
	}
}

// target is the scheme a bought or resolved token goes to, if the set has one.
func (f *SecretsFeature) target() map[string]any {
	if f.targetat < 0 || len(f.schemes) <= f.targetat {
		return nil
	}
	return f.schemes[f.targetat]
}

// slotid is the record a slot of the scheme this feature buys for reads, if any.
func (f *SecretsFeature) slotid(key string) string {
	id, _ := f.slot[key].(string)
	return id
}

// authon is PrepareAuth's decision: auth the config declares, not switched off by the caller.
func (f *SecretsFeature) authon() bool {
	return f.declared && false != core.Option(f.rootctx, core.OPTION["auth.active"])
}

// Every value this feature resolves or buys is a secret the SDK handles,
// and none arrives under an option key the intake registration saw.
func (f *SecretsFeature) register(value string) {
	if "" == value || nil == f.client {
		return
	}
	ctx := f.client.GetRootCtx()
	if nil != ctx && nil != ctx.Utility && nil != ctx.Utility.CleanAdd {
		ctx.Utility.CleanAdd(ctx, value)
	}
}

func (f *SecretsFeature) resolve() error {
	if nil != f.initerr {
		return f.initerr
	}

	f.mu.Lock()
	if call := f.resolving; nil != call {
		f.mu.Unlock()
		<-call.done
		return call.err
	}
	call := &secretsCall{done: make(chan struct{})}
	f.resolving = call
	f.mu.Unlock()

	hit, err := f.resolveonce()

	f.mu.Lock()
	call.err = err
	if nil != err || !f.cache || !hit {
		f.resolving = nil
	}
	f.mu.Unlock()
	close(call.done)

	return err
}

// resolveonce resolves once, reporting whether a credential came out of it.
// That bool is the whole of what resolve() needs to tell a cacheable HIT
// from a miss it must not retain.
func (f *SecretsFeature) resolveonce() (bool, error) {
	if nil == f.sek || !f.authon() {
		return false, nil
	}

	// A miss after a hit, with caching off, withdraws the credential. A
	// credential each scheme sends decides the hit.
	hit := true
	held := map[string]string{}
	for _, id := range f.ids {
		found, err := f.secret(f.names[id])
		if nil != err {
			return false, err
		}
		held[id] = found
		if f.sends[id] && "" == found {
			hit = false
		}
	}
	f.mu.Lock()
	f.held = held
	f.mu.Unlock()

	if nil != f.exchange && secretsGrantClient == f.exchange.grant {
		id, err := f.secret(f.clientnames[0])
		if nil != err {
			return false, err
		}
		secret, err := f.secret(f.clientnames[1])
		if nil != err {
			return false, err
		}
		f.clientid = id
		f.clientsecret = secret
		ok, err := f.hold()
		return ok && hit, err
	}

	if nil == f.exchange {
		f.mu.Lock()
		f.cred = held[f.tokenid]
		f.mu.Unlock()
		return hit, nil
	}

	found, err := f.secret(f.refreshname)
	if nil == err && "" == found && "" != f.secretname && f.secretname != f.refreshname {
		found, err = f.secret(f.secretname)
	}
	if nil != err {
		return false, err
	}

	// Exchanging: what the chain resolved is the REFRESH token, kept for
	// every later purchase. A miss is not fatal here - the credential the
	// caller set may already be a usable access token, and the API is
	// what gets to say whether it does.
	f.refresh = found

	ok, err := f.hold()
	return ok && hit, err
}

func (f *SecretsFeature) secret(name string) (string, error) {
	found, has, err := f.sek.Try(name)
	if nil != err || !has {
		return "", err
	}
	f.register(found)
	return found, nil
}

func (f *SecretsFeature) hold() (bool, error) {
	f.mu.Lock()
	given := f.cred
	f.mu.Unlock()
	if "" == given && "" != f.tokenid {
		// A starting access token is spent first; a refusal buys another.
		given, _ = core.Option(f.rootctx, core.OPTION[f.tokenid]).(string)
		f.mu.Lock()
		f.cred = given
		f.mu.Unlock()
	}
	if "" != given {
		return true, nil
	}

	_, err := f.buy()
	return nil == err, err
}

// renew replaces a token past the life its purchase stated. A failed purchase
// leaves the token held for the API to judge, as a failed purchase on a refusal does.
func (f *SecretsFeature) renew() {
	f.mu.Lock()
	expired := 0 != f.renewat && time.Now().UnixMilli() >= f.renewat
	f.mu.Unlock()
	if expired {
		f.buy()
	}
}

func (f *SecretsFeature) transport(ctx *core.Context, url string,
	fetchdef map[string]any, inner core.FetcherFunc) (any, error) {

	if nil != f.initerr {
		return nil, f.initerr
	}
	// A call that passes the client's one credential itself needs nothing
	// resolved or bought for it.
	own := utility.OwnHeaders(ctx)
	owned := f.owns(own, f.target())
	if f.lone && owned {
		return inner(ctx, url, fetchdef)
	}
	if err := f.resolve(); nil != err {
		return nil, err
	}
	f.renew()

	// Inject the resolved credentials into THIS request, where prepareAuth
	// placed the caller's; the chain-resolved values live in feature state
	// instead (see `cred` and `held`), so the wrapper writes them here - same
	// construction, same suppression rules - and the shared options map
	// stays untouched.
	url = f.place(own, url, fetchdef)

	// A refusal of the call's own credential is not one of an expired token.
	if nil == f.exchange || owned {
		return inner(ctx, url, fetchdef)
	}

	return f.withrefresh(ctx, url, fetchdef, inner)
}

func (f *SecretsFeature) withrefresh(ctx *core.Context, url string,
	fetchdef map[string]any, inner core.FetcherFunc) (any, error) {

	if !f.authon() {
		return inner(ctx, url, fetchdef)
	}

	max := f.exchange.retries
	attempt := 0

	for {
		used := f.getcred()

		res, err := inner(ctx, url, fetchdef)

		if nil != err || attempt >= max || !f.spent(res) {
			return res, err
		}

		current := f.getcred()
		token := ""

		if "" != current && current != used {
			token = current
		} else {
			bought, berr := f.buy()
			if nil != berr {
				// The purchase failed: answer with the API's own refusal
				// rather than this one. The caller asked for data, and
				// the refusal is the more useful of the two - the
				// exchange error is a symptom.
				return res, nil
			}
			// buy() held the token in the feature under its mutex -
			// the PURCHASING goroutine is the only writer, so a burst
			// of expired requests cannot race it. Waiters use the
			// returned value directly.
			token = bought
		}

		utility.CancelBody(res)
		url = f.reauth(url, fetchdef, token)

		attempt++
	}
}

func (f *SecretsFeature) spent(res any) bool {
	status, is := fresStatus(res)
	if !is {
		return false
	}
	for _, s := range f.exchange.statuses {
		if s == status {
			return true
		}
	}
	return false
}

func (f *SecretsFeature) getcred() string {
	f.mu.Lock()
	v := f.cred
	f.mu.Unlock()
	return v
}

// Credential is what the chain resolved for a record, or with none named the
// token held: what the transport injects, as the options map is never changed.
func (f *SecretsFeature) Credential(id ...string) string {
	if 0 == len(id) || ("" != f.tokenid && id[0] == f.tokenid) {
		return f.getcred()
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.held[id[0]]
}

// owns says whether a call's own headers hold the one a scheme's credential goes in.
func (f *SecretsFeature) owns(own []string, scheme map[string]any) bool {
	if nil == scheme {
		return false
	}
	return slices.ContainsFunc(
		utility.SchemeHeaders(f.rootctx, []map[string]any{scheme}, f.lone),
		func(name string) bool { return slices.Contains(own, name) })
}

// place writes what the chain resolved where prepareAuth placed each scheme's
// credential, over the caller's headers under a scheme's name and beside the
// call's own. The hmac feature reads a signing scheme's records itself.
func (f *SecretsFeature) place(own []string, url string, fetchdef map[string]any) string {
	signing := true == core.FeatureOption(f.rootctx, "hmac", "active")
	tokens := make([]string, len(f.schemes))
	placed := false
	lacking := []map[string]any{}
	for i, scheme := range f.schemes {
		signs := "hmac" == scheme["kind"]
		if (signs && signing) || f.owns(own, scheme) {
			continue
		}
		if i == f.targetat {
			tokens[i] = f.getcred()
		} else if !signs {
			tokens[i] = f.Credential(core.SlotId(scheme, ""))
		}
		if "" == tokens[i] {
			lacking = append(lacking, scheme)
		} else {
			placed = true
		}
	}

	if headers, _ := fetchdef["headers"].(map[string]any); placed && f.authon() {
		utility.DropCallerHeaders(f.rootctx, headers, own, lacking)
	}
	for i, scheme := range f.schemes {
		if "" != tokens[i] {
			url = f.reauthAt(url, fetchdef, scheme, tokens[i])
		}
	}
	return url
}

// reauth places a bought token where prepareAuth placed the credential the API refused.
func (f *SecretsFeature) reauth(url string, fetchdef map[string]any, token string) string {
	return f.reauthAt(url, fetchdef, f.target(), token)
}

// reauthAt places a token where prepareAuth placed a scheme's credential (a
// header, the URL's query, the cookie). With auth off it takes a query
// parameter or a cookie away, and leaves the caller's headers. Only a set of
// one scheme takes the client's auth.name and auth.prefix options.
func (f *SecretsFeature) reauthAt(url string, fetchdef map[string]any,
	scheme map[string]any, token string) string {
	headers, _ := fetchdef["headers"].(map[string]any)
	auth := core.ToMapAny(scheme["auth"])
	where, _ := auth["in"].(string)
	name, _ := auth["name"].(string)
	if "" == name {
		name = "Authorization"
	}
	prefix, _ := auth["prefix"].(string)
	if f.lone {
		if asked, _ := core.Option(f.rootctx, core.OPTION["auth.name"]).(string); "" != asked {
			name = asked
		}
		prefix, _ = core.Option(f.rootctx, core.OPTION["auth.prefix"]).(string)
	}
	if !f.authon() {
		token = ""
	}

	if "query" == where {
		return requery(url, name, token)
	}
	if nil == headers {
		return url
	}
	if "cookie" == where {
		recookie(headers, name, token)
		return url
	}

	if "" == token {
		return url
	}

	// The header prepareAuth wrote, lower-cased.
	name = strings.ToLower(name)
	core.DropHeaders(headers, name)
	value := token
	if "basic" == scheme["kind"] {
		value = f.pair(scheme, token)
	}
	if "" == prefix {
		headers[name] = value
	} else {
		headers[name] = prefix + " " + value
	}
	return url
}

// requery is the URL with the credential's pair in its query, as makeUrl
// writes one, holding the token in place of the one the API refused; with
// no token the pair is taken out.
func requery(url string, name string, token string) string {
	key := vs.EscUrl(name)
	base, query, fragment := utility.PartUrl(url)
	kept := []string{}
	at := -1
	if 1 < len(query) {
		for _, pair := range strings.Split(query[1:], "&") {
			if key != strings.SplitN(pair, "=", 2)[0] {
				kept = append(kept, pair)
			} else if at < 0 {
				at = len(kept)
			}
		}
	}
	if "" != token {
		if at < 0 {
			at = len(kept)
		}
		kept = slices.Insert(kept, at, key+"="+vs.EscUrl(token))
	}
	if 0 == len(kept) {
		return base + fragment
	}
	return base + "?" + strings.Join(kept, "&") + fragment
}

// recookie rewrites the cookie header as prepareAuth's cookieSet does: the
// other cookies kept, the credential's replaced, or taken out with no token.
func recookie(headers map[string]any, name string, token string) {
	kept := []string{}
	if existing, _ := headers["cookie"].(string); "" != existing {
		for _, piece := range strings.Split(existing, ";") {
			cookie := strings.TrimSpace(piece)
			if "" != cookie && name != strings.TrimSpace(strings.SplitN(cookie, "=", 2)[0]) {
				kept = append(kept, cookie)
			}
		}
	}
	if "" != token {
		kept = append(kept, name+"="+token)
	}
	if 0 == len(kept) {
		delete(headers, "cookie")
	} else {
		headers["cookie"] = strings.Join(kept, "; ")
	}
}

// pair is prepareAuth's Basic pair, with the token as its user half.
func (f *SecretsFeature) pair(scheme map[string]any, token string) string {
	pass, _ := core.HeldOption(f.rootctx, core.SlotId(scheme, "pass")).(string)
	pair := base64.StdEncoding.EncodeToString([]byte(token + ":" + pass))
	f.register(pair)
	return pair
}

// buy an access token with the refresh token. Concurrent callers share the
// ONE in-flight purchase; the slot is cleared once settled, so the next
// expiry buys a fresh token rather than replaying this result.
func (f *SecretsFeature) buy() (string, error) {
	if "live" != f.client.Mode {
		token := "test-" + f.exchange.response
		f.register(token)
		f.mu.Lock()
		f.cred = token
		f.mu.Unlock()
		return token, nil
	}

	f.mu.Lock()
	if buying := f.buying; nil != buying {
		f.mu.Unlock()
		<-buying.done
		return buying.token, buying.err
	}
	buying := &secretsBuy{done: make(chan struct{})}
	f.buying = buying
	f.mu.Unlock()

	token, err := f.buyonce()

	f.mu.Lock()
	buying.token = token
	buying.err = err
	f.buying = nil
	if nil == err {
		f.cred = token
	}
	f.mu.Unlock()
	close(buying.done)

	return token, err
}

func (f *SecretsFeature) buyonce() (string, error) {
	x := f.exchange
	client := secretsGrantClient == x.grant

	// Each named by the option the caller sets it with.
	path := func(key string, at string) string {
		if entry := core.OPTION[f.slotid(key)]; nil != entry {
			return entry.Path
		}
		return core.FeaturePath("secrets", at)
	}
	if client {
		for _, held := range [][3]string{
			{f.clientid, f.clientnames[0], path("id", "exchange.clientid")},
			{f.clientsecret, f.clientnames[1], path("secret", "exchange.clientsecret")},
		} {
			if "" == held[0] {
				return "", sekreto.Fail(
					"secrets: no client credentials: the provider chain has no '" +
						held[1] + "', and " + held[2] + " is unset")
			}
		}
	} else if "" == f.refresh {
		also := ""
		if "" != f.secretname && f.secretname != f.refreshname {
			also = "' or '" + f.secretname
		}
		return "", sekreto.Fail(
			"secrets: no refresh token: the provider chain has no '" + f.refreshname + also +
				"', and " + path("refresh", "exchange.refresh") + " is unset")
	}

	base, _ := core.Option(f.rootctx, core.OPTION["base"]).(string)
	base = strings.TrimRight(base, "/")
	url := base + "/" + strings.TrimLeft(x.path, "/")
	if "" != x.url {
		url = x.url
	}

	// The SDK's own transport, beneath every feature's wrapper: it holds the
	// test feature's block and the GET-only guard.
	fetch := func(at string, fd map[string]any) (map[string]any, error) {
		res, err := utility.Fetcher(f.rootctx, at, fd)
		if nil != err {
			utility.CancelBody(res)
			return nil, err
		}
		out, _ := res.(map[string]any)
		return out, nil
	}

	headers := map[string]any{"content-type": "application/json"}
	reqbody := ""
	if client {
		headers = map[string]any{
			"content-type":  "application/x-www-form-urlencoded",
			"authorization": "Basic " + f.clientpair(),
		}
		reqbody = f.grantbody()
	} else {
		// The body is MARSHALLED, never concatenated: a refresh token (or a
		// configured request-field name) carrying a quote, backslash or
		// newline must arrive as that literal value, not as malformed JSON.
		bodybytes, err := json.Marshal(map[string]string{x.request: f.refresh})
		if nil != err {
			return "", err
		}
		reqbody = string(bodybytes)
	}

	fetchdef := map[string]any{
		"method":  x.method,
		"headers": headers,
		"body":    reqbody,
		// Never followed by the client: a redirect would carry the refresh token on.
		"redirect": "manual",
		// Its own bound: the timeout feature's wrapper is above this call.
		"timeout": secretsExchangeTimeout,
	}

	res, err := fetch(url, fetchdef)
	if nil != err {
		return "", err
	}

	// By option alone, and only while the exchange stays on its own origin.
	at := url
	for hops := 0; "same-origin" == x.redirect && hops < secretsRedirectMax; hops++ {
		next := secretsMoved(url, at, res)
		if "" == next {
			break
		}
		at = next
		utility.CancelBody(res)
		res, err = fetch(at, fetchdef)
		if nil != err {
			return "", err
		}
	}

	status := core.ToInt(res["status"])
	if 200 > status || 300 <= status {
		utility.CancelBody(res)
		return "", sekreto.Fail(
			"secrets: token exchange failed: " + strconv.Itoa(status) + " from " + url)
	}

	var body any
	if jf, is := res["json"].(func() any); is {
		body = jf()
	} else {
		body = res["body"]
	}

	token := ""
	if bodymap, is := body.(map[string]any); is {
		token, _ = bodymap[x.response].(string)
	}

	if "" == token {
		return "", sekreto.Fail(
			"secrets: token exchange returned no '" + x.response + "' field from " + url)
	}

	f.register(token)

	bodymap, _ := body.(map[string]any)
	renewat := secretsExpiry(bodymap["expires_in"])
	f.mu.Lock()
	f.renewat = renewat
	f.mu.Unlock()

	return token, nil
}

// clientpair is RFC 6749 §2.3.1: each half form-encoded before the pair is joined.
func (f *SecretsFeature) clientpair() string {
	pair := base64.StdEncoding.EncodeToString(
		[]byte(secretsFormPart(f.clientid) + ":" + secretsFormPart(f.clientsecret)))
	f.register(pair)
	return pair
}

func (f *SecretsFeature) grantbody() string {
	body := "grant_type=" + secretsGrantClient
	if "" != f.exchange.scope {
		body += "&scope=" + secretsFormPart(f.exchange.scope)
	}
	return body
}

// secretsExpiry renews a minute early, as sekreto renews its own tokens, and
// never within a second of the purchase. No expires_in sets no expiry.
func secretsExpiry(expires any) int64 {
	seconds := core.ToInt(expires)
	if text, is := expires.(string); is {
		seconds, _ = strconv.Atoi(text)
	}
	if 0 >= seconds {
		return 0
	}
	return time.Now().UnixMilli() + int64(max(seconds-60, 1))*1000
}

// secretsFormPart repeats the form codec's serialisation: that codec ships only
// with a model whose points send a form body, and the grant is chosen at run time.
func secretsFormPart(value string) string {
	var out strings.Builder
	for _, b := range []byte(value) {
		switch {
		case ('0' <= b && b <= '9') || ('A' <= b && b <= 'Z') || ('a' <= b && b <= 'z') ||
			'*' == b || '-' == b || '.' == b || '_' == b:
			out.WriteByte(b)
		case ' ' == b:
			out.WriteByte('+')
		default:
			fmt.Fprintf(&out, "%%%02X", b)
		}
	}
	return out.String()
}

const secretsRedirectMax = 5

// secretsMoved says where a body-keeping redirect points, when that is on
// the exchange's own origin. Any other redirect would drop the body or leave it.
func secretsMoved(url string, at string, res map[string]any) string {
	status := core.ToInt(res["status"])
	if 307 != status && 308 != status {
		return ""
	}

	headers, _ := res["headers"].(map[string]any)
	location, _ := headers["location"].(string)
	if "" == location {
		return ""
	}

	from, err := neturl.Parse(at)
	if nil != err {
		return ""
	}
	loc, err := neturl.Parse(location)
	if nil != err {
		return ""
	}
	own, err := neturl.Parse(url)
	if nil != err {
		return ""
	}

	next := from.ResolveReference(loc)
	if secretsOrigin(next) != secretsOrigin(own) {
		return ""
	}
	return next.String()
}

func secretsOrigin(u *neturl.URL) string {
	scheme := strings.ToLower(u.Scheme)
	port := u.Port()
	if "" == port {
		port = map[string]string{"http": "80", "https": "443"}[scheme]
	}
	return scheme + "://" + strings.ToLower(u.Hostname()) + ":" + port
}

// A scheme's slots in the order its kind declares them, where a config map keeps none.
var secretsSlots = []string{"key", "token", "user", "id", "pass", "secret", "refresh", "scope"}

func slotOrder(slot map[string]any) []string {
	keys := vs.KeysOf(slot)
	rank := func(key string) int {
		if at := slices.Index(secretsSlots, key); 0 <= at {
			return at
		}
		return len(secretsSlots)
	}
	sort.SliceStable(keys, func(i, j int) bool { return rank(keys[i]) < rank(keys[j]) })
	return keys
}
