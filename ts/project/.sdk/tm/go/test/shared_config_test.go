package sdktest

import (
	"fmt"
	"os"
	"reflect"
	"sort"
	"testing"

	sdk "GOMODULE"
)

// Every client of the process reads one config, so a test that wrote into
// it changed what each client after it read.
func TestMain(m *testing.M) {
	code := m.Run()
	if diff := configDiff("config", sdk.SharedConfig(), sdk.MakeConfig()); diff != "" {
		fmt.Println("FAIL: the shared config differs from a fresh one at " + diff)
		code = 1
	}
	os.Exit(code)
}

// The first path at which have and want differ, or "".
func configDiff(path string, have, want any) string {
	hm, hok := have.(map[string]any)
	wm, wok := want.(map[string]any)
	if hok && wok {
		keys := []string{}
		for k := range hm {
			keys = append(keys, k)
		}
		for k := range wm {
			if _, ok := hm[k]; !ok {
				keys = append(keys, k)
			}
		}
		sort.Strings(keys)
		for _, k := range keys {
			if diff := configDiff(path+"."+k, hm[k], wm[k]); diff != "" {
				return diff
			}
		}
		return ""
	}
	hl, hok := have.([]any)
	wl, wok := want.([]any)
	if hok && wok && len(hl) == len(wl) {
		for i := range hl {
			if diff := configDiff(fmt.Sprintf("%s[%d]", path, i), hl[i], wl[i]); diff != "" {
				return diff
			}
		}
		return ""
	}
	if !reflect.DeepEqual(have, want) {
		return path
	}
	return ""
}
