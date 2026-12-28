
import type {
  ModelEntity
} from '@voxgig/apidef'

import { cmp, each, Folder, File, Content, entityCollection,
  TestControl, routeParams } from '@voxgig/sdkgen'


import { TestEntity } from './TestEntity_go'
import { TestDirect } from './TestDirect_go'
import { TestSetup } from './TestSetup_go'
import { TestClean } from './TestClean_go'
import { ReadmeExamplesTest } from './ReadmeExamplesTest_go'

import { goModule, goAccessor } from './Language_go'


const Test = cmp(function Test(props: any) {
  const { model, stdrep } = props.ctx$
  const { target } = props

  // Module name: concatenated lowercase
  // Go module path == repo path on GitHub (org from model.origin).
  const gomodule = goModule(model, target.name)

  Folder({ name: 'test' }, () => {

    // Write-once: a project's edited control file survives regeneration.
    TestControl({ target, dir: 'test' })

    // Generate exists_test.go programmatically to avoid duplication
    // with any scaffolded test file (e.g. projectname_sdk_test.go).
    File({ name: 'exists_test.' + target.ext }, () => {
      Content(`package sdktest

import (
	"testing"

	sdk "${gomodule}"
)

func TestExists(t *testing.T) {
	t.Run("test-mode", func(t *testing.T) {
		testsdk := sdk.TestSDK(nil, nil)
		if testsdk == nil {
			t.Fatal("expected non-nil SDK")
		}
	})
}
`)
    })

    TestClean({ target, gomodule })

    const entity = each(entityCollection(model))
      .filter((e: any) => false !== e.active)

    TestSetup({ target, gomodule })

    each(entity, (entity: ModelEntity) => {
      TestEntity({ target, entity, gomodule })
      TestDirect({ target, entity, gomodule })
    })

    TestModeClients({ entity, gomodule })

    // README ```go example snippets must compile against the real SDK.
    ReadmeExamplesTest({ target })
  })
})


// Test-mode clients, and one client shared, on parallel goroutines, each
// loading through a route whose path parameter the mock selects from config.
function TestModeClients({ entity, gomodule }: { entity: any[], gomodule: string }) {
  const found = entity.find((e: any) => 0 < routeParams(e.op?.load).length)
  if (null == found) {
    return
  }
  const params = routeParams(found.op.load)
  const record = 'map[string]any{' + params.map((p) =>
    JSON.stringify(p.name) + ': ' + JSON.stringify(p.value)).join(', ') + '}'
  const recordId = params.find((p) => 'id' === p.name) ?? params[params.length - 1]
  const key = JSON.stringify(String(recordId.value))

  File({ name: 'concurrency_testmode_test.go' }, () => {
    Content(`package sdktest

import (
	"sync"
	"testing"

	sdk "${gomodule}"
)

func TestConcurrentTestModeClients(t *testing.T) {
	var wg sync.WaitGroup
	for g := 0; g < 8; g++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for i := 0; i < 25; i++ {
				seed := map[string]any{"entity": map[string]any{
					${JSON.stringify(found.name)}: map[string]any{${key}: ${record}},
				}}
				client := sdk.TestSDK(seed, nil)
				if _, err := client.${goAccessor(found.Name)}(nil).Load(${record}, nil); err != nil {
					t.Errorf("load %d: %v", i, err)
					return
				}
			}
		}()
	}
	wg.Wait()
}

func TestConcurrentTestModeRequests(t *testing.T) {
	seed := map[string]any{"entity": map[string]any{
		${JSON.stringify(found.name)}: map[string]any{${key}: ${record}},
	}}
	client := sdk.TestSDK(seed, nil)
	var wg sync.WaitGroup
	for g := 0; g < 8; g++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for i := 0; i < 25; i++ {
				if _, err := client.${goAccessor(found.Name)}(nil).Load(${record}, nil); err != nil {
					t.Errorf("load %d: %v", i, err)
					return
				}
			}
		}()
	}
	wg.Wait()
}
`)
  })
}


export {
  Test
}
