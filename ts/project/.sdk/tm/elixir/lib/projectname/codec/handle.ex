# ProjectName SDK binary handle: an entity's named bytes.
#
# Each call is one run of the entity's own operation on the slot's point. In
# core only whole, in-memory bodies move; with the binary feature active,
# every call is the feature's, given the call %{entity, slot, op, select,
# direction}. A slot is the action whose points move its bytes ("" for the
# entity's own) and the operations that read and write them:
# %{"action", "read", "write"}. Options are a keyword list or a map.

defmodule ProjectName.BinaryHandle do
  alias Voxgig.Struct, as: S
  alias ProjectName.Context

  defstruct [:entity, :slot, :def]

  def new(entity, slots, slot \\ nil) do
    slot = if slot == nil, do: "", else: to_string(slot)
    %__MODULE__{entity: entity, slot: slot, def: Map.get(slots, slot)}
  end

  def name(%__MODULE__{slot: slot}), do: slot

  # The whole body, or one range of it, within maxBuffer.
  def bytes(%__MODULE__{} = h, opts \\ nil, ctrl \\ nil) do
    c = call(h, "read")
    opts = options(opts)

    case feature(h) do
      nil ->
        if opts["range"] != nil, do: raise(inactive(h, "read a range"))
        transfer = S.jm(["slot", h.slot, "direction", "read"])
        run(c, c.select, ctrl, transfer)
        S.getprop(transfer, "bytes") || ""

      f ->
        S.getprop(f, "bytes").(c, opts, ctrl)
    end
  end

  # Sends a source as the slot's body; resolves to the entity.
  def put(%__MODULE__{} = h, source, opts \\ nil, ctrl \\ nil) do
    c = call(h, "write")

    case feature(h) do
      nil ->
        reqdata = S.clone(c.select)
        S.setprop(reqdata, "$body", source)
        run(c, reqdata, ctrl, S.jm(["slot", h.slot, "direction", "write"]))
        h.entity

      f ->
        S.getprop(f, "put").(c, source, options(opts), ctrl)
    end
  end

  # The body as it arrives, at constant memory: an enumerable of binaries.
  def stream(%__MODULE__{} = h, opts \\ nil, ctrl \\ nil),
    do: S.getprop(feature!(h, "stream"), "stream").(call(h, "read"), options(opts), ctrl)

  def open(%__MODULE__{} = h, opts \\ nil, ctrl \\ nil),
    do: S.getprop(feature!(h, "open"), "stream").(call(h, "read"), options(opts), ctrl)

  # The body given to a function per chunk, or into a Collectable; resolves
  # to the entity.
  def pipe(%__MODULE__{} = h, sink, opts \\ nil, ctrl \\ nil),
    do: S.getprop(feature!(h, "pipe"), "pipe").(call(h, "read"), sink, options(opts), ctrl)

  # The body written to the caller's path; resolves to the entity.
  def save(%__MODULE__{} = h, path, opts \\ nil, ctrl \\ nil),
    do: S.getprop(feature!(h, "save"), "save").(call(h, "read"), path, options(opts), ctrl)

  # Under the server's name, once made safe; resolves to the entity.
  def save_into(%__MODULE__{} = h, dir, opts \\ nil, ctrl \\ nil),
    do: S.getprop(feature!(h, "save_into"), "save_into").(call(h, "read"), dir, options(opts), ctrl)

  # What the server said of the last completed transfer of this slot.
  def info(%__MODULE__{} = h) do
    if h.def == nil, do: direction(h, "read")

    case feature(h) do
      nil -> nil
      f -> S.getprop(f, "info").(h.entity, h.slot)
    end
  end

  # The resume token of this slot's last download that kept its partial,
  # if any: plain data, passed back to save/4 as its resume option.
  def token(%__MODULE__{} = h) do
    if h.def == nil, do: direction(h, "read")

    case feature(h) do
      nil -> nil
      f -> S.getprop(f, "token").(h.entity, h.slot)
    end
  end

  # Options as a map with string keys.
  def options(nil), do: %{}
  def options(opts) when is_list(opts), do: Map.new(opts, fn {k, v} -> {to_string(k), norm(v)} end)

  def options(opts) do
    cond do
      S.ismap(opts) -> Map.new(ProjectName.Helpers.entries(opts), fn {k, v} -> {to_string(k), norm(v)} end)
      is_map(opts) and not is_struct(opts) -> Map.new(opts, fn {k, v} -> {to_string(k), norm(v)} end)
      true -> %{}
    end
  end

  defp norm(v) when is_list(v) and v != [] do
    if Keyword.keyword?(v), do: options(v), else: v
  end

  defp norm(v) do
    if (is_map(v) and not is_struct(v)) or S.ismap(v), do: options(v), else: v
  end

  # One run of the entity's operation: the caller's control, with the
  # transfer beside its own keys.
  def run(c, arg, ctrl, transfer) do
    out = S.jm([])

    cond do
      S.ismap(ctrl) -> Enum.each(ProjectName.Helpers.entries(ctrl), fn {k, v} -> S.setprop(out, k, v) end)
      is_list(ctrl) or (is_map(ctrl) and not is_struct(ctrl)) ->
        Enum.each(ctrl, fn {k, v} -> S.setprop(out, to_string(k), v) end)
      true -> :ok
    end

    S.setprop(out, "transfer", transfer)
    mod = S.getprop(c.entity, "_module")
    apply(mod, String.to_existing_atom(c.op), [c.entity, arg, out])
  end

  defp feature(h) do
    f = S.getprop(S.getprop(h.entity, "_client"), "_binary")
    if S.ismap(f), do: f, else: nil
  end

  defp feature!(h, what) do
    case feature(h) do
      nil -> raise inactive(h, what)
      f -> f
    end
  end

  defp call(h, way) do
    d = direction(h, way)

    %{
      entity: h.entity,
      slot: h.slot,
      op: d[way],
      select: if(d["action"] == "", do: S.jm([]), else: S.jm(["$action", d["action"]])),
      direction: way
    }
  end

  defp direction(h, way) do
    cond do
      h.def == nil ->
        raise error(h, "binary_slot_unknown", "Entity \"" <> entname(h) <> "\" has no binary slot \"" <> h.slot <> "\".")

      h.def[way] == nil ->
        raise error(h, "binary_slot_direction", "The binary slot \"" <> h.slot <> "\" of entity \"" <>
          entname(h) <> "\" cannot be " <> if(way == "read", do: "read", else: "written") <> ".")

      true ->
        h.def
    end
  end

  defp inactive(h, what) do
    error(h, "binary_feature_inactive", "The binary slot \"" <> h.slot <> "\" of entity \"" <> entname(h) <>
      "\" cannot " <> what <> " without the binary feature; in core it answers bytes() and put().")
  end

  defp entname(h), do: to_string(S.getprop(h.entity, "_name"))

  defp error(h, code, msg), do: Context.make_error(S.getprop(h.entity, "_entctx"), code, msg)
end
