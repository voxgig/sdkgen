# ProjectName SDK utility: make_spec

defmodule ProjectName.MakeSpec do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{Context, Media, Spec, Utility}
  alias ProjectName.Option, as: O

  # Content type every GraphQL-over-HTTP request uses.
  @graphql_content_type "application/json"

  @spec make_spec_impl(Utility.vmap()) :: Utility.pair(Utility.vmap())
  def make_spec_impl(ctx) do
    out = S.getprop(ctx, "out")
    pre = S.getprop(out, "spec")

    if pre != nil do
      if H.is_error(pre) do
        {nil, pre}
      else
        S.setprop(ctx, "spec", pre)
        {pre, nil}
      end
    else
      point = S.getprop(ctx, "point")
      base = H.strv(O.option(ctx, O.entry("base")))
      prefix = H.strv(O.option(ctx, O.entry("path.prefix")))
      suffix = H.strv(O.option(ctx, O.entry("path.suffix")))

      parts =
        if point != nil do
          pt = S.getprop(point, "parts")
          if S.islist(pt), do: pt, else: S.jt([])
        else
          S.jt([])
        end

      spec =
        Spec.new(S.jm(["base", base, "prefix", prefix, "parts", parts, "suffix", suffix, "step", "start"]))

      S.setprop(ctx, "spec", spec)
      S.setprop(spec, "method", Utility.prepare_method(ctx))

      allow_method = O.entry("allow.method")
      method = S.getprop(spec, "method")

      if not O.allows?(O.option(ctx, O.derived("allowmethod")), method) do
        {nil,
         Context.make_error(ctx, "spec_method_allow",
           "Method \"" <> H.str_or(method, "") <> "\" not allowed by SDK option " <>
             allow_method["path"] <> " value: \"" <> H.str_or(O.option(ctx, allow_method), "") <> "\"")}
      else
        S.setprop(spec, "params", Utility.prepare_params(ctx))
        S.setprop(spec, "query", Utility.prepare_query(ctx))
        S.setprop(spec, "headers", Utility.prepare_headers(ctx))
        accerr = Media.choose_accept(ctx, point, spec)

        if S.getprop(point, "kind") == "graphql" do
          # GraphQL addresses one endpoint: no path parts, no query string,
          # and the body carries the operation. prepare_body is skipped
          # deliberately — it builds only a REST body, whereas
          # every GraphQL op posts one, including load/list/remove.
          S.setprop(spec, "body", Utility.graphql_body(ctx))
          S.setprop(spec, "path", "")
          # prepare_query already copied the op's match arguments into the
          # query string. Those same values are bound as operation
          # variables, so leaving them would send /graphql?id=i1.
          S.setprop(spec, "query", S.jm([]))
          S.setprop(S.getprop(spec, "headers"), "content-type", @graphql_content_type)
        else
          S.setprop(spec, "body", Utility.prepare_body(ctx))
          S.setprop(spec, "path", Utility.prepare_path(ctx))
        end

        body = S.getprop(spec, "body")

        cond do
          accerr != nil -> {nil, accerr}
          H.is_error(body) -> {nil, body}
          true -> finish_spec(ctx, spec)
        end
      end
    end
  end

  defp finish_spec(ctx, spec) do
    ctrl = S.getprop(ctx, "ctrl")
    explain = S.getprop(ctrl, "explain")
    if explain != nil, do: S.setprop(explain, "spec", spec)

    # Whatever prepare_auth sets in the query, under whichever name, is
    # the credential; a key it leaves as it was is the caller's.
    query = Map.new(H.entries(S.getprop(spec, "query")))

    {spec2, err} = Utility.prepare_auth(ctx)

    if err != nil do
      {nil, err}
    else
      authquery =
        for {key, val} <- H.entries(S.getprop(spec2, "query")),
            not Map.has_key?(query, key) or Map.get(query, key) != val,
            do: key

      S.setprop(spec2, "authquery", S.jt(authquery))
      S.setprop(ctx, "spec", spec2)
      {spec2, nil}
    end
  end
end
