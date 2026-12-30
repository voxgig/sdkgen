
import type {
  ModelEntity
} from '@voxgig/apidef'

import { cmp, each, Folder, File, Content, entityCollection,
  TestControl, routeParams } from '@voxgig/sdkgen'


import { TestEntity } from './TestEntity_csharp'
import { TestDirect } from './TestDirect_csharp'
import { TestClean } from './TestClean_csharp'
import { ReadmeExamplesTest } from './ReadmeExamplesTest_csharp'
import { csharpAccessor } from './Language_csharp'


const Test = cmp(function Test(props: any) {
  const { model } = props.ctx$
  const { target } = props

  // The shared suites (Exists, StructUtility, PrimaryUtility, Pipeline,
  // Feature, Netsim, CustomUtility) plus the runner infrastructure are
  // templates in tm/csharp/test. Only the API-specific entity/direct
  // tests are generated here.
  Folder({ name: 'test' }, () => {

    // Write-once: a project's edited control file survives regeneration.
    TestControl({ target, dir: 'test' })
    TestClean({ target })

    const entity = each(entityCollection(model))
      .filter((e: any) => false !== e.active)

    each(entity, (entity: ModelEntity) => {
      TestEntity({ target, entity })
      TestDirect({ target, entity })
    })

    TestModeRequests({ entity, Name: model.const.Name })

    // Validate the documented csharp examples in the root + per-language docs.
    ReadmeExamplesTest({ target })
  })
})


// One test-mode client shared by parallel threads, each loading through a
// route whose path parameter the mock selects from config.
function TestModeRequests({ entity, Name }: { entity: any[], Name: string }) {
  const found = entity.find((e: any) => 0 < routeParams(e.op?.load).length)
  if (null == found) {
    return
  }
  const params = routeParams(found.op.load)
  const record = 'new Dictionary<string, object?> { ' + params.map((p) =>
    '[' + JSON.stringify(p.name) + '] = ' + JSON.stringify(p.value)).join(', ') + ' }'
  const recordId = params.find((p) => 'id' === p.name) ?? params[params.length - 1]
  const key = JSON.stringify(String(recordId.value))

  File({ name: 'ConcurrencyTestModeTest.cs' }, () => {
    Content(`using System.Collections.Concurrent;

using Xunit;

namespace ${Name}Sdk.Test;

public class ConcurrencyTestModeTest
{
    [Fact]
    public void ConcurrentTestModeRequests()
    {
        var seed = new Dictionary<string, object?>
        {
            ["entity"] = new Dictionary<string, object?>
            {
                [${JSON.stringify(found.name)}] = new Dictionary<string, object?> { [${key}] = ${record} },
            },
        };
        var client = ${Name}SDK.TestSDK(seed, null);
        var thrown = new ConcurrentQueue<Exception>();
        var threads = new List<Thread>();
        for (var g = 0; g < 8; g++)
        {
            var thread = new Thread(() =>
            {
                for (var i = 0; i < 25; i++)
                {
                    try
                    {
                        client.${csharpAccessor(found.Name)}().Load(${record}, null);
                    }
                    catch (Exception e)
                    {
                        thrown.Enqueue(e);
                        return;
                    }
                }
            });
            thread.Start();
            threads.Add(thread);
        }
        threads.ForEach(t => t.Join());
        Assert.True(thrown.IsEmpty, string.Join("\\n", thrown));
    }
}
`)
  })
}


export {
  Test
}
