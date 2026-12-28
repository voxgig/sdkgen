# ProjectName SDK utility: transform_request

defmodule ProjectName.TransformRequest do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{Param, Utility}

  # `$action` selects the point (see make_point_impl); it is never an API
  # field, so the body is a copy without it. The caller's map is left
  # untouched.
  defp strip_action(reqdata), do: omit_keys(reqdata, ["$action"])

  # A header, cookie or query argument travels where prepare_headers_impl or
  # prepare_query_impl sends it, and a `path` one in the URL, so the body is
  # built from the request data without it, unless the point marks it as a
  # field the body keeps.
  defp routed_arg_names(ctx) do
    ["header", "cookie", "query", "path"]
    |> Enum.flat_map(&Param.call_args(ctx, &1))
    |> Enum.map(&elem(&1, 0))
    |> Enum.reject(&field_arg?(ctx, &1))
  end

  defp field_arg?(ctx, name) do
    point = S.getprop(ctx, "point")

    point != nil and
      Enum.any?(["header", "cookie", "query"], fn kind ->
        defs = S.getpath(point, "args." <> kind)

        S.islist(defs) and S.size(defs) > 0 and
          Enum.any?(0..(S.size(defs) - 1), fn i ->
            ad = S.getelem(defs, i)
            name == S.getprop(ad, "name") and true == S.getprop(ad, "field")
          end)
      end)
  end

  defp omit_keys(reqdata, names) do
    if S.ismap(reqdata) and Enum.any?(names, &S.haskey(reqdata, &1)) do
      body = S.jm([])

      Enum.each(H.entries(reqdata), fn {key, val} ->
        if key not in names, do: S.setprop(body, key, val)
      end)

      body
    else
      reqdata
    end
  end

  @spec transform_request_impl(Utility.vmap()) :: term()
  def transform_request_impl(ctx) do
    spec = S.getprop(ctx, "spec")
    point = S.getprop(ctx, "point")
    if spec != nil, do: S.setprop(spec, "step", "reqform")

    data = omit_keys(S.getprop(ctx, "reqdata"), routed_arg_names(ctx))
    transform = H.to_map(S.getprop(point, "transform"))

    reqdata =
      if transform == nil do
        data
      else
        reqform = S.getprop(transform, "req")

        path = form_path(reqform)

        cond do
          reqform == nil ->
            data

          # A copy, since a step or a hook may write into the body.
          path != nil ->
            S.clone(S.getpath(S.jm(["reqdata", data]), path))

          true ->
            fields = body_fields(reqform)
            body = S.transform(S.jm(["reqdata", canonical_data(data, fields)]), reqform)
            pass_through(point, data, body, fields)
        end
      end

    strip_action(reqdata)
  end

  # The path of a transform that is one plain path: it reads a value and shapes
  # none, so its reader takes the value as it stands.
  @spec form_path(term()) :: binary() | nil
  def form_path(form) do
    case is_binary(form) && Regex.run(~r/\A`([^`$.]+(?:\.[^`$.]+)*)`\z/, form) do
      [_, path] -> path
      _ -> nil
    end
  end

  # The request data read the way the transform reads it, as a copy holding
  # each field of a flat transform under its canonical name only.
  @spec canonical_request(Utility.vmap() | nil, term()) :: term()
  def canonical_request(point, data) do
    transform = if point != nil, do: H.to_map(S.getprop(point, "transform"))
    fields = if transform != nil, do: body_fields(S.getprop(transform, "req"))

    if fields == nil or not S.ismap(data) do
      data
    else
      out = S.jm([])
      Enum.each(H.entries(canonical_data(data, fields)), fn {key, val} -> S.setprop(out, key, val) end)
      canons = MapSet.new(fields, fn {_, canon} -> canon end)

      Enum.each(fields, fn {orig, _} ->
        if not MapSet.member?(canons, orig), do: S.delprop(out, orig)
      end)

      out
    end
  end

  # The {original, canonical} name pairs of a request transform that maps each
  # top-level body field to one request data field; nil for any other shape.
  defp body_fields(reqform) do
    pairs =
      if S.ismap(reqform) do
        Enum.map(H.entries(reqform), fn {key, val} ->
          case is_binary(val) && Regex.run(~r/\A`reqdata\.([A-Za-z_][A-Za-z0-9_]*)`\z/, val) do
            [_, canon] -> {key, canon}
            _ -> nil
          end
        end)
      else
        []
      end

    if pairs != [] and Enum.all?(pairs, &(&1 != nil)), do: pairs, else: nil
  end

  # The request data with each field given only under its original name copied
  # to its canonical name, which the transform reads.
  defp canonical_data(data, fields) do
    given =
      if fields != nil and S.ismap(data) do
        Enum.filter(fields, fn {orig, canon} ->
          orig != canon and S.getprop(data, canon) == nil and S.getprop(data, orig) != nil
        end)
      else
        []
      end

    if given == [] do
      data
    else
      out = S.jm([])
      Enum.each(H.entries(data), fn {key, val} -> S.setprop(out, key, val) end)
      Enum.each(given, fn {orig, canon} -> S.setprop(out, canon, S.getprop(data, orig)) end)
      out
    end
  end

  # Every name, in either spelling, of a point's arguments and its id alias.
  defp arg_alias_names(point) do
    args =
      Enum.flat_map(["params", "header", "cookie", "query"], fn kind ->
        defs = if point != nil, do: S.getpath(point, "args." <> kind)

        if S.islist(defs) and S.size(defs) > 0 do
          Enum.flat_map(0..(S.size(defs) - 1), fn i ->
            ad = S.getelem(defs, i)
            [S.getprop(ad, "name"), S.getprop(ad, "orig")]
          end)
        else
          []
        end
      end)

    alias_map = if point != nil, do: S.getprop(point, "alias")

    aliases =
      if S.ismap(alias_map),
        do: Enum.flat_map(H.entries(alias_map), fn {key, val} -> [key, val] end),
        else: []

    MapSet.new(Enum.filter(args ++ aliases, &is_binary/1))
  end

  # A field the point neither sends nor routes keeps the name the caller gave.
  defp pass_through(point, data, body, fields) do
    kind = if point != nil, do: S.getpath(point, "body.kind")

    if fields == nil or not S.ismap(data) or not S.ismap(body) or kind in ["form", "multipart"] do
      body
    else
      known =
        Enum.reduce(fields, arg_alias_names(point), fn {orig, canon}, acc ->
          acc |> MapSet.put(orig) |> MapSet.put(canon)
        end)

      Enum.each(H.entries(data), fn {key, val} ->
        if is_binary(key) and not String.starts_with?(key, "$") and
             not MapSet.member?(known, key) and not S.haskey(body, key) do
          S.setprop(body, key, val)
        end
      end)

      body
    end
  end
end
