# ProjectName SDK netsim test
#
# Network-behaviour simulation over the offline mock transport (the `test`
# feature's optional `net` block). Driven through direct/2, which needs no
# entity, so it runs for every generated SDK.

defmodule ProjectName.NetsimTest do
  use ExUnit.Case

  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H

  # A project may start retry for every client, whose next attempt would succeed.
  defp once, do: ProjectName.Omni.at_path(H.deep(%{"feature" => %{"retry" => %{"active" => false}}}))

  test "offline simulation fails the request" do
    sdk = ProjectName.test(H.deep(%{"net" => %{"offline" => true}}))
    res = ProjectName.direct(sdk, H.deep(%{"path" => "/ping"}))
    assert S.getprop(res, "ok") == false
  end

  test "fail status simulation surfaces the error status" do
    sdk = ProjectName.test(H.deep(%{"net" => %{"fail" => %{"times" => 1, "status" => 503}}}), once())
    res = ProjectName.direct(sdk, H.deep(%{"path" => "/ping"}))
    assert S.getprop(res, "ok") == false
    assert S.getprop(res, "status") == 503
  end

  test "error times simulation yields a connection error" do
    sdk = ProjectName.test(H.deep(%{"net" => %{"error" => %{"times" => 1}}}), once())
    res = ProjectName.direct(sdk, H.deep(%{"path" => "/ping"}))
    assert S.getprop(res, "ok") == false
    err = S.getprop(res, "err")
    assert err != nil
    assert err.code == "netsim_conn"
  end

  test "latency simulation delays the request" do
    delay = 60
    sdk = ProjectName.test(H.deep(%{"net" => %{"latency" => %{"min" => delay, "max" => delay}}}))
    start = System.monotonic_time(:millisecond)
    ProjectName.direct(sdk, H.deep(%{"path" => "/ping"}))
    elapsed = System.monotonic_time(:millisecond) - start
    assert elapsed >= delay - 25
  end

  test "injectable sleep keeps latency deterministic" do
    parent = self()

    sdk =
      ProjectName.test(H.deep(%{"net" => %{"latency" => %{"min" => 250, "max" => 250}, "sleep" => fn ms -> send(parent, {:slept, ms}) end}}))

    ProjectName.direct(sdk, H.deep(%{"path" => "/ping"}))
    assert_receive {:slept, 250}
  end

  test "a plain test sdk still works with no net simulation" do
    sdk = ProjectName.test()
    assert sdk != nil
  end

  test "the mock offers no text" do
    for sdk <- [
          ProjectName.test(),
          ProjectName.test(H.deep(%{"net" => %{"fail" => %{"times" => 1, "status" => 503}}}), once())
        ] do
      res = ProjectName.direct(sdk, H.deep(%{"path" => "/ping"}))
      assert S.getprop(res, "text") == nil
    end
  end
end
