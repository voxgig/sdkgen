# ProjectName SDK utility: prepare_headers

defmodule ProjectName.PrepareHeaders do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{Clean, Media, Param, Utility}
  alias ProjectName.Option, as: O

  @spec prepare_headers_impl(Utility.vmap()) :: Utility.vmap()
  def prepare_headers_impl(ctx) do
    out = S.clone(O.option(ctx, O.entry("headers")))
    out = if S.ismap(out), do: out, else: S.jm([])

    # A call's own headers replace the client's of the same name, whatever its case.
    call = S.getpath(ctx, "ctrl.headers")

    if S.ismap(call) do
      Clean.clean_add_sensitive(ctx, call)

      Enum.each(H.entries(call), fn {name, val} ->
        lower = String.downcase(to_string(name))

        Enum.each(H.entries(out), fn {k, _} ->
          if is_binary(k) and String.downcase(k) == lower, do: S.delprop(out, k)
        end)

        if val != nil, do: S.setprop(out, name, val)
      end)
    end

    out = Media.media_headers(S.getprop(ctx, "point"), out)

    # A header argument replaces a default of the same name, whatever its case.
    Enum.each(Param.call_args(ctx, "header"), fn {_name, wire, val} ->
      if val != nil do
        key = String.downcase(wire)

        Enum.each(H.entries(out), fn {k, _} ->
          if is_binary(k) and String.downcase(k) == key, do: S.delprop(out, k)
        end)

        S.setprop(out, key, S.stringify(val))
      end
    end)

    # A cookie argument travels in the cookie header, form serialized and
    # percent-encoded, replacing a cookie of the same name among those the
    # caller's headers already send.
    sent = Enum.filter(Param.call_args(ctx, "cookie"), fn {_name, _wire, val} -> val != nil end)

    if sent != [] do
      names =
        Enum.flat_map(sent, fn {_name, wire, val} ->
          if S.ismap(val), do: Enum.map(S.keysof(val), &S.escurl/1), else: [wire]
        end)

      given =
        Enum.filter(H.entries(out), fn {k, _} -> is_binary(k) and String.downcase(k) == "cookie" end)

      kept = Enum.flat_map(given, fn {_, v} -> if is_binary(v), do: cookie_keep(v, names), else: [] end)

      Enum.each(given, fn {k, _} -> S.delprop(out, k) end)

      pairs =
        Enum.flat_map(sent, fn {_name, wire, val} ->
          case cookie_pair(wire, val) do
            "" -> []
            pair -> [pair]
          end
        end)

      if kept ++ pairs != [], do: S.setprop(out, "cookie", Enum.join(kept ++ pairs, "; "))
    end

    out
  end

  # The caller's cookie pieces with the named cookies removed: a cookie is one
  # ;-delimited piece, whatever its value holds.
  @spec cookie_keep(binary(), [binary()]) :: [binary()]
  def cookie_keep(header, names) do
    header
    |> String.split(";")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(fn cookie -> cookie == "" or cookie_name(cookie) in names end)
  end

  defp cookie_name(cookie), do: cookie |> String.split("=", parts: 2) |> hd() |> String.trim()

  # The form style of a cookie parameter: a list repeats the name, a map sends
  # its own keys, and every value is percent-encoded.
  defp cookie_pair(wire, val) do
    esc = fn v -> S.escurl(S.stringify(v)) end

    pairs =
      cond do
        S.islist(val) ->
          Enum.map(H.entries(val), fn {_i, item} -> wire <> "=" <> esc.(item) end)

        S.ismap(val) ->
          Enum.map(S.keysof(val), fn k -> S.escurl(k) <> "=" <> esc.(S.getprop(val, k)) end)

        true ->
          [wire <> "=" <> esc.(val)]
      end

    Enum.join(pairs, "; ")
  end
end
