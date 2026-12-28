
import { KIT, Model } from '@voxgig/apidef'

import { cmp, File, Content, fact, isAuthActive, stringLiteral } from '@voxgig/sdkgen'

import { LANG } from './Language_go'


const lit = (text: any): string => stringLiteral(LANG, String(text))


// The setup every entity's entity and direct tests call. The ts target writes
// it into each entity's test file; go compiles all of a package's test files
// as one unit, so here it is written once and each file passes what differs.
const TestSetup = cmp(function TestSetup(props: any) {
  const ctx$ = props.ctx$
  const model: Model = ctx$.model
  const { target, gomodule } = props

  const ENVVAR = fact(model.main[KIT], 'env')

  const authActive = isAuthActive(model)
  const authSecret = authActive && fact(model.main[KIT], 'auth').secret
  const svars = fact(model.main[KIT], 'server')

  // A templated server URL (OpenAPI server variables) makes a LIVE client
  // impossible to construct without values: makeOptions refuses rather than
  // request a URL with a literal `{account_id}` in it. Taken from the
  // environment, the same way the apikey is.
  const envDefaults = entries('\n\t\t',
    (authActive ? [[ENVVAR.apikey, ''], ...(authSecret ? [[ENVVAR.secret, '']] : [])] : [])
      .concat(svars.map((v: any) => [ENVVAR.server[v.name], v.dflt]))
      .map(([name, dflt]: any) => [lit(name), JSON.stringify(dflt)]))
  const credentialArgs = (authActive ? [ENVVAR.apikey, ...(authSecret ? [ENVVAR.secret] : [])] : [])
    .map((name: string) => `env[${lit(name)}]`).join(', ')
  const serverOption = 0 === svars.length ? '' :
    '\n\topts["server"] = map[string]any{"variable": map[string]any{' +
    entries('\n\t\t', svars.map((v: any) =>
      [lit(v.name), `env[${lit(ENVVAR.server[v.name])}]`])) + '\n\t}}'

  File({ name: 'setup_test.' + target.ext }, () => {
    Content(`package sdktest

import (
	"encoding/json"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"time"

	sdk ${lit(gomodule)}
	"${gomodule}/core"

	vs "${gomodule}/utility/struct"
)

// The environment a live client reads, each name with its offline default.
func liveEnvDefaults() map[string]any {
	return map[string]any{${envDefaults}${'' === envDefaults ? '' : '\n\t'}}
}

// The client options a live client takes from that environment.
func liveEnvOptions(env map[string]any) map[string]any {
	opts := credential(${credentialArgs})${serverOption}
	return opts
}

// What one entity's basic setup reads: its fixture, its *_ENTID variable,
// the ids its flow binds, the record field holding its identity where that
// is not id, and the ancestor ids an update step reads under a field name.
type entitySetupSpec struct {
	name    string
	data    string
	entid   string
	idnames []any
	idfield string
	aliases [][2]string
}

func setupEntity(spec entitySetupSpec, extra map[string]any) *entityTestSetup {
	loadEnvLocal()
	// Where the project starts rbac or validate: this caller holds every permission, and its new record names no id.
	if nil == extra {
		extra = map[string]any{"feature": map[string]any{
			"rbac": map[string]any{"permissions": []any{"*"}}, "validate": map[string]any{"active": false}}}
	}

	_, filename, _, _ := runtime.Caller(0)
	dir := filepath.Dir(filename)

	entityDataFile := filepath.Join(dir, "..", ${lit(ctx$.stdrep.SDKREL)}, ".sdk", "test", "entity", spec.name, spec.data)

	entityDataSource, err := os.ReadFile(entityDataFile)
	if err != nil {
		panic("failed to read " + spec.name + " test data: " + err.Error())
	}

	var entityData map[string]any
	if err := json.Unmarshal(entityDataSource, &entityData); err != nil {
		panic("failed to parse " + spec.name + " test data: " + err.Error())
	}

	// The fixture keeps each record's key in id; an entity keeping its
	// identity in another field reads the key from there too.
	if "" != spec.idfield {
		for _, rec := range core.ToMapAny(vs.GetPath(entityData, "existing."+spec.name)) {
			if recMap := core.ToMapAny(rec); recMap != nil && recMap["id"] != nil {
				recMap[spec.idfield] = recMap["id"]
			}
		}
	}

	options := map[string]any{}
	options["entity"] = entityData["existing"]

	client := sdk.TestSDK(options, atPath(extra))

	// Generate idmap via transform, matching TS pattern.
	idmap, _ := vs.Transform(
		spec.idnames,
		map[string]any{
			"\`$PACK\`": []any{"", map[string]any{
				"\`$KEY\`": "\`$COPY\`",
				"\`$VAL\`": []any{"\`$FORMAT\`", "upper", "\`$COPY\`"},
			}},
		},
	)

	// Whether *_ENTID supplied the idmap, read before envOverride consumes it:
	// without it, the ids a live flow binds are the fixture's synthetic ones.
	entidEnvRaw := os.Getenv(spec.entid)
	idmapOverridden := entidEnvRaw != "" && strings.HasPrefix(strings.TrimSpace(entidEnvRaw), "{")

	envdef := liveEnvDefaults()
	envdef[spec.entid] = idmap
	envdef[${lit(ENVVAR.live)}] = "FALSE"
	envdef[${lit(ENVVAR.prefix + '_TEST_EXPLAIN')}] = "FALSE"
	env := envOverride(envdef)

	idmapResolved := core.ToMapAny(env[spec.entid])
	if idmapResolved == nil {
		idmapResolved = core.ToMapAny(idmap)
	}

	for _, alias := range spec.aliases {
		if idmapResolved[alias[0]] == nil {
			idmapResolved[alias[0]] = idmapResolved[alias[1]]
		}
	}

	if env[${lit(ENVVAR.live)}] == "TRUE" {
		// An empty map, not a nil one: Merge returns nil when its last entry
		// is nil, and BasicSetup is normally called with no extras - so a
		// bare nil silently discarded the apikey and server values below.
		extraOpts := extra
		if extraOpts == nil {
			extraOpts = map[string]any{}
		}

		mergedOpts := vs.Merge([]any{
			// liveClientOptions() FIRST, so the generated fields below win:
			// sdk-test-control.json's test.client.options adds to the live
			// client, it does not redirect it.
			liveClientOptions(),
			liveEnvOptions(env),
			extraOpts,
		})
		client = newClient(atPath(core.ToMapAny(mergedOpts)))
	}

	live := env[${lit(ENVVAR.live)}] == "TRUE"
	return &entityTestSetup{
		client:        client,
		data:          entityData,
		idmap:         idmapResolved,
		env:           env,
		explain:       env[${lit(ENVVAR.prefix + '_TEST_EXPLAIN')}] == "TRUE",
		live:          live,
		syntheticOnly: live && !idmapOverridden,
		now:           time.Now().UnixMilli(),
	}
}

type directTestSetup struct {
	client *sdk.${model.const.Name}SDK
	calls  *[]map[string]any
	live   bool
	idmap  map[string]any
	body   string
}

// A direct test's client: offline, a mock that answers mockres and records
// each call; live, a client of the API, with the ids entid gives and, for an
// id it does not give, the example of a path parameter that names it.
func setupDirect(entid string, examples map[string]any, mockres any) *directTestSetup {
	loadEnvLocal()

	calls := &[]map[string]any{}

	envdef := liveEnvDefaults()
	envdef[entid] = map[string]any{}
	envdef[${lit(ENVVAR.live)}] = "FALSE"
	env := envOverride(envdef)

	live := env[${lit(ENVVAR.live)}] == "TRUE"

	if live {
		// sdk-test-control.json's test.client.options seeds the live
		// client; the generated fields below overwrite anything they name.
		mergedOpts := map[string]any{}
		for k, v := range liveClientOptions() {
			mergedOpts[k] = v
		}
		for k, v := range liveEnvOptions(env) {
			mergedOpts[k] = v
		}
		client := newClient(atPath(mergedOpts))

		idmap := map[string]any{}
		if entidRaw, ok := env[entid]; ok {
			if entidStr, ok := entidRaw.(string); ok && strings.HasPrefix(entidStr, "{") {
				json.Unmarshal([]byte(entidStr), &idmap)
			} else if entidMap, ok := entidRaw.(map[string]any); ok {
				idmap = entidMap
			}
		}
		for k, v := range examples {
			if idmap[k] == nil {
				idmap[k] = v
			}
		}
		return &directTestSetup{client: client, calls: calls, live: true, idmap: idmap}
	}

	if mockres == nil {
		mockres = map[string]any{"id": "direct01"}
	}
	sent, _ := json.Marshal(mockres)
	body := string(sent)

	mockFetch := func(url string, init map[string]any) (map[string]any, error) {
		*calls = append(*calls, map[string]any{"url": url, "init": init})
		return map[string]any{
			"status":     200,
			"statusText": "OK",
			"headers":    map[string]any{},
			"json":       (func() any)(func() any { return mockres }),
			"body":       body,
		}, nil
	}

	client := newClient(atPath(map[string]any{
		"auth": map[string]any{"active": false},
		"base": "http://localhost:8080",
		"system": map[string]any{
			"fetch": (func(string, map[string]any) (map[string]any, error))(mockFetch),
		},
	}))

	return &directTestSetup{client: client, calls: calls, live: false, idmap: map[string]any{}, body: body}
}
`)
  })
})


// Composite literal entries, their values aligned as gofmt aligns them.
function entries(indent: string, pairs: string[][]): string {
  const width = Math.max(0, ...pairs.map(([key]) => key.length))
  return pairs.map(([key, val]) => indent + (key + ':').padEnd(width + 2) + val + ',').join('')
}


export {
  TestSetup
}
