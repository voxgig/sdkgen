# ProjectName SDK utility: make_url

defmodule ProjectName.MakeUrl do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{Context, Utility}

  @spec make_url_impl(Utility.vmap()) :: {binary() | nil, Utility.sdk_error() | nil}
  def make_url_impl(ctx) do
    spec = S.getprop(ctx, "spec")
    result = S.getprop(ctx, "result")

    cond do
      spec == nil ->
        {"", Context.make_error(ctx, "url_no_spec", "Expected context spec property to be defined.")}

      result == nil ->
        {"", Context.make_error(ctx, "url_no_result", "Expected context result property to be defined.")}

      true ->
        joined =
          S.join(
            S.jt([S.getprop(spec, "base"), S.getprop(spec, "prefix"), S.getprop(spec, "path"), S.getprop(spec, "suffix")]),
            "/",
            true
          )

        # A route ending in a slash keeps it, as defined or as passed to direct(), for
        # Django, and a host with no path takes /, or luasocket reads a query as the host.
        orig = S.getprop(S.getprop(ctx, "point"), "orig")
        path = S.getprop(spec, "path")
        suffix = S.getprop(spec, "suffix")

        slashed =
          (is_binary(orig) and String.ends_with?(orig, "/")) or
            (is_binary(path) and String.ends_with?(path, "/"))

        url0 =
          if slashed and (suffix == nil or suffix == "") and not String.ends_with?(joined, "/"),
            do: joined <> "/",
            else: joined
        url0 =
          case :binary.match(url0, "://") do
            {authority, 3} when 0 < authority ->
              rest = binary_part(url0, authority + 3, byte_size(url0) - authority - 3)
              if String.contains?(rest, ["/", "?", "#"]), do: url0, else: url0 <> "/"

            _ ->
              url0
          end

        resmatch = S.jm([])

        # Sent with the request, never recorded as the entity's match.
        authquery = for {_, name} <- H.entries(S.getprop(spec, "authquery")), do: name

        # A whole . or .. is a dot segment, which moves the request to another route.
        dot =
          Enum.find_value(H.entries(S.getprop(spec, "params")), fn {key, val} ->
            vstr = cond do
              val == nil -> nil
              is_binary(val) -> val
              true -> S.stringify(val)
            end

            if is_binary(key) and vstr in [".", ".."], do: {key, vstr}
          end)

        url1 =
          Enum.reduce(H.entries(S.getprop(spec, "params")), url0, fn {key, val}, acc ->
            if val != nil and is_binary(key) do
              vstr = if is_binary(val), do: val, else: S.stringify(val)
              S.setprop(resmatch, key, val)
              String.replace(acc, "{" <> key <> "}", S.escurl(vstr))
            else
              acc
            end
          end)

        # A placeholder left in the route would send the request to the wrong
        # route. The base's own placeholders are server variables, resolved
        # with the options.
        base = S.getprop(spec, "base")
        base = if is_binary(base), do: String.trim_trailing(base, "/"), else: ""
        route = String.replace_prefix(url1, base, "")
        unfilled = Regex.scan(~r/\{[^{}\/]+\}/, route) |> Enum.map(&hd/1)

        {url2, _qsep} =
          Enum.reduce(H.entries(S.getprop(spec, "query")), {url1, "?"}, fn {key, val}, {acc, qsep} ->
            if val != nil and is_binary(key) do
              vstr = if is_binary(val), do: val, else: S.stringify(val)
              if key not in authquery, do: S.setprop(resmatch, key, val)
              {acc <> qsep <> S.escurl(key) <> "=" <> S.escurl(vstr), "&"}
            else
              {acc, qsep}
            end
          end)

        cond do
          dot != nil ->
            {key, vstr} = dot
            {"", Context.make_error(ctx, "url_param_invalid",
              "URL path parameter " <> key <> " cannot be \"" <> vstr <> "\".")}

          unfilled != [] ->
            {"", Context.make_error(ctx, "url_param_missing",
              "URL path has no value for " <> Enum.join(unfilled, ", ") <> ".")}

          true ->
            S.setprop(result, "resmatch", resmatch)
            {url2, nil}
        end
    end
  end
end
