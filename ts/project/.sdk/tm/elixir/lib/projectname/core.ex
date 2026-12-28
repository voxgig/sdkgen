# ProjectName SDK core runtime objects.
#
# Control / Spec / Result / Response / Operation are all struct map nodes
# (reference-stable, ETS-backed) built with small constructor modules so
# the pipeline and feature hooks can read and mutate their fields uniformly
# via struct getprop/setprop.

defmodule ProjectName.Control do
  alias Voxgig.Struct, as: S

  # opts is a struct map node or nil.
  def new(opts \\ nil) do
    m = if S.ismap(opts), do: opts, else: S.jm([])

    S.jm([
      "throw_err", S.getprop(m, "throw_err"),
      "err", nil,
      "explain", S.getprop(m, "explain"),
      "actor", S.getprop(m, "actor"),
      "paging", S.getprop(m, "paging"),
      "transfer", S.getprop(m, "transfer"),
      "signal", S.getprop(m, "signal"),
      # One of the point's declared response types, sent as Accept.
      "accept", S.getprop(m, "accept"),
      "headers", S.getprop(m, "headers")
    ])
  end
end

defmodule ProjectName.Spec do
  alias Voxgig.Struct, as: S

  def new(specmap \\ nil) do
    m = if S.ismap(specmap), do: specmap, else: S.jm([])
    d = fn k, dflt -> v = S.getprop(m, k); if(v == nil, do: dflt, else: v) end

    S.jm([
      "parts", d.("parts", S.jt([])),
      "headers", d.("headers", S.jm([])),
      "alias", d.("alias", S.jm([])),
      "base", d.("base", ""),
      "prefix", d.("prefix", ""),
      "suffix", d.("suffix", ""),
      "params", d.("params", S.jm([])),
      "query", d.("query", S.jm([])),
      "step", d.("step", ""),
      "method", d.("method", "GET"),
      "body", S.getprop(m, "body"),
      "url", d.("url", ""),
      "path", d.("path", ""),
      # The query parameters prepare_auth placed: the credential, which the
      # request sends and the entity's match leaves out.
      "authquery", d.("authquery", S.jt([])),
      # Whether the path is a followed link's, not the route's.
      "followed", d.("followed", false)
    ])
  end
end

defmodule ProjectName.Result do
  alias Voxgig.Struct, as: S

  def new(resmap \\ nil) do
    m = if S.ismap(resmap), do: resmap, else: S.jm([])

    status =
      case S.getprop(m, "status") do
        s when is_integer(s) -> s
        s when is_float(s) -> trunc(s)
        _ -> -1
      end

    st = S.getprop(m, "statusText")
    headers = S.getprop(m, "headers")
    rm = S.getprop(m, "resmatch")

    S.jm([
      "ok", S.getprop(m, "ok") == true,
      "status", status,
      "status_text", if(is_binary(st), do: st, else: ""),
      "headers", if(S.ismap(headers), do: headers, else: S.jm([])),
      "body", S.getprop(m, "body"),
      # The body verbatim, where the transport read it as text.
      "text", (fn t -> if(is_binary(t), do: t, else: nil) end).(S.getprop(m, "text")),
      "err", S.getprop(m, "err"),
      "resdata", S.getprop(m, "resdata"),
      "resmatch", if(S.ismap(rm), do: rm, else: nil)
    ])
  end
end

defmodule ProjectName.Response do
  alias Voxgig.Struct, as: S

  # Whether an answer has a body to read. A nil one is no content; one left
  # out is read by the answer's json, unless its status or its length says none.
  def has_body?(res) do
    if "body" in S.keysof(res) do
      S.getprop(res, "body") != nil
    else
      ProjectName.Helpers.to_int(S.getprop(res, "status")) not in [204, 304] and
        ProjectName.ResultBody.body_header(S.getprop(res, "headers"), "content-length") != "0"
    end
  end

  # An HTTP failure stays the error where its json raises.
  defp quiet(jf) do
    fn ->
      try do
        jf.()
      rescue
        _ -> nil
      end
    end
  end

  def new(resmap \\ nil) do
    m = if S.ismap(resmap), do: resmap, else: S.jm([])

    status =
      case S.getprop(m, "status") do
        s when is_integer(s) -> s
        s when is_float(s) -> trunc(s)
        _ -> -1
      end

    st = S.getprop(m, "statusText")
    given = S.getprop(m, "json")
    # A transport may answer in Elixir's own maps and lists.
    jf = if S.isfunc(given), do: fn -> ProjectName.Helpers.deep(given.()) end
    json_only = S.getprop(m, "body") == nil and has_body?(m)
    jf = if json_only and status >= 400 and jf != nil, do: quiet(jf), else: jf

    S.jm([
      "status", status,
      "status_text", if(is_binary(st), do: st, else: ""),
      "headers", S.getprop(m, "headers"),
      "json_func", jf,
      "body", S.getprop(m, "body"),
      # An answer that names no body is read by its json alone.
      "json_only", json_only,
      # A reader of the body, its headers readable before the first byte.
      "stream", S.getprop(m, "stream"),
      "cancel", if(S.isfunc(S.getprop(m, "cancel")), do: S.getprop(m, "cancel"), else: nil),
      # The undecoded bytes, where a transport keeps them beside the text.
      "bytes_func", if(S.isfunc(S.getprop(m, "bytes")), do: S.getprop(m, "bytes"), else: nil),
      "err", S.getprop(m, "err"),
      # Set by a transport that could not read a non-blank body as JSON.
      "unreadable", S.getprop(m, "unreadable") == true
    ])
  end
end

defmodule ProjectName.Operation do
  alias Voxgig.Struct, as: S

  defp strval(v, d), do: if(is_binary(v) and v != "", do: v, else: d)

  def new(opmap \\ nil) do
    m = if S.ismap(opmap), do: opmap, else: S.jm([])
    raw = S.getprop(m, "points")
    al = S.getprop(m, "alias")

    S.jm([
      "entity", strval(S.getprop(m, "entity"), "_"),
      "name", strval(S.getprop(m, "name"), "_"),
      "input", strval(S.getprop(m, "input"), "_"),
      "points", if(S.islist(raw), do: raw, else: S.jt([])),
      "alias", if(S.ismap(al), do: al, else: nil)
    ])
  end
end
