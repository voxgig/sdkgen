
import type {
  ModelEntity
} from '@voxgig/apidef'

import { cmp, each, Folder, File, Content, entityCollection } from '@voxgig/sdkgen'


import { TestEntity } from './TestEntity_elixir'
import { TestDirect } from './TestDirect_elixir'
import { TestClean, pointParams } from './TestClean_elixir'
import { TestHeap } from './TestHeap_elixir'
import { ReadmeExamplesTest } from './ReadmeExamplesTest_elixir'
import { elixirAccessor } from './Language_elixir'


const Test = cmp(function Test(props: any) {
  const { model } = props.ctx$
  const { target } = props

  const Name = model.const.Name

  Folder({ name: 'test' }, () => {

    File({ name: 'exists_test.exs' }, () => {
      Content(`defmodule ${Name}.ExistsTest do
  use ExUnit.Case

  test "should create test sdk" do
    testsdk = ${Name}.test()
    assert testsdk != nil
  end
end
`)
    })

    const entity = each(entityCollection(model))
      .filter((e: any) => false !== e.active)

    each(entity, (entity: ModelEntity) => {
      TestEntity({ target, entity })
      TestDirect({ target, entity })
    })

    // The canary sweep (test/clean_test.exs), picked up by `mix test`.
    TestClean({ target, entity })

    // The struct heap after many calls (test/heap_test.exs).
    TestHeap({ target, entity })

    // Creates at once on one test-mode client
    // (test/concurrency_testmode_test.exs).
    TestModeRequests({ Name, entity, all: entityCollection(model) })

    // Validate the documented elixir examples in the README/REFERENCE docs.
    ReadmeExamplesTest({ target })
  })
})


// An entity whose list names no path parameter and whose create names none
// but the id, or a test that says there is none.
function TestModeRequests({ Name, entity, all }: { Name: string, entity: any[], all: any }) {
  const free = (e: any, op: string, allowed: string[]) =>
    null != e.op?.[op] && pointParams(e.op[op]).every((p: string) => allowed.includes(p))
  const found = entity.find((e: any) => free(e, 'list', []) && free(e, 'create', ['id']))
  const test = 'test "concurrent requests on one test-mode client keep every record" do'

  File({ name: 'concurrency_testmode_test.exs' }, () => Content(null == found
    ? `# ${Name} SDK concurrency test in test mode.

defmodule ${Name}.ConcurrencyTestModeTest do
  use ExUnit.Case

  ${test}
    IO.puts("test mode: no entity with a list and a create that name no parent")
  end
end
`
    : `# ${Name} SDK concurrency test in test mode.

defmodule ${Name}.ConcurrencyTestModeTest do
  use ExUnit.Case

  alias Voxgig.Struct, as: S

  @width 8
  @creates 25

  defp ent(client), do: ${Name}.${elixirAccessor(found, all)}(client)

  # Processes create records at once on one test-mode client: the mock reads
  # and writes the records every request of the client shares, and a write
  # that dropped another's would leave the list short.
  ${test}
    client = ${Name}.test()
    parent = self()

    tasks =
      for p <- 1..@width do
        Task.async(fn ->
          send(parent, {:ready, self()})

          receive do
            :go -> :ok
          end

          for i <- 1..@creates,
              made = ${Name}.Entity.${found.Name}.create(ent(client), S.jm(["id", "c#{p}-#{i}"])),
              match?(%${Name}.Error{}, made),
              do: made
        end)
      end

    ready =
      for _ <- tasks do
        receive do
          {:ready, pid} -> pid
        end
      end

    Enum.each(ready, &send(&1, :go))
    failed = Enum.concat(Task.await_many(tasks, :infinity))
    assert [] == failed, "#{length(failed)} creates failed: #{inspect(hd(failed ++ [nil]))}"

    listed = ${Name}.Entity.${found.Name}.list(ent(client), S.jm([]))
    assert S.islist(listed), "the list failed: #{inspect(listed)}"
    assert @width * @creates == S.size(listed), "#{S.size(listed)} of #{@width * @creates} created records are listed"
  end
end
`))
}


export {
  Test
}
