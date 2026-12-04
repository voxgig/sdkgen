# ProjectName SDK utility: make_point

defmodule ProjectName.MakePoint do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{Context, Param, Utility}

  # A terminal parameter marks a record route (/boards/{id}); a
  # cross-reference ends in the relationship's name (/posts/{id}/author), and
  # failing that the shallower path wins. The same rule runs at generation
  # time, in helpers/opShape.ts — both sides must move together.
  defp parts_len(p) do
    parts = S.getprop(p, "parts")
    if S.islist(parts), do: S.size(parts), else: 0
  end

  defp terminal_param?(p) do
    parts = S.getprop(p, "parts")

    if S.islist(parts) and S.size(parts) > 0 do
      last = S.getelem(parts, S.size(parts) - 1)
      is_binary(last) and String.starts_with?(last, "{")
    else
      false
    end
  end

  defp own_point(points) do
    Enum.reduce(points, hd(points), fn cand, best ->
      ct = terminal_param?(cand)
      bt = terminal_param?(best)

      cond do
        ct != bt -> if ct, do: cand, else: best
        parts_len(cand) < parts_len(best) -> cand
        true -> best
      end
    end)
  end

  # The path parameters of a point that neither the call nor the entity gives
  # a value for, looked up as param_impl looks them up.
  defp unfilled(ctx, point) do
    parts = S.getprop(point, "parts")

    if S.islist(parts) and S.size(parts) > 0 do
      Enum.flat_map(0..(S.size(parts) - 1), fn i ->
        part = S.getelem(parts, i)

        case is_binary(part) && Regex.run(~r/\A\{([^{}\/]+)\}\z/, part) do
          [_, name] ->
            if Param.param_value(ctx, point, name) != nil, do: [], else: [name]

          _ ->
            []
        end
      end)
    else
      []
    end
  end

  # A lone point still needs the call's action to agree with its own; the
  # selection below refuses a mismatch either way.
  defp lone_point_agrees?(ctx, op, point) do
    reqselector =
      if S.getprop(op, "input") == "data",
        do: S.getprop(ctx, "reqdata"),
        else: S.getprop(ctx, "reqmatch")

    S.getprop(reqselector, "$action") ==
      S.getprop(H.to_map(S.getprop(point, "select")), "$action")
  end

  # Once the point is known, a body of bytes it answers is refused and the
  # sources its binary fields carry are lifted out of the data.
  @spec make_point_impl(Utility.vmap()) :: Utility.pair(Utility.vmap())
  def make_point_impl(ctx) do
    case select_point(ctx) do
      {nil, err} when err != nil ->
        {nil, err}

      {point, _} ->
        case ProjectName.Binary.bytes_refused(ctx) || ProjectName.Binary.lift_sources(ctx) do
          nil -> {point, nil}
          err -> {nil, err}
        end
    end
  end

  defp select_point(ctx) do
    out = S.getprop(ctx, "out")
    pre = S.getprop(out, "point")

    if pre != nil do
      # A feature hook (rbac) may short-circuit by placing an error here.
      if H.is_error(pre) do
        {nil, pre}
      else
        S.setprop(ctx, "point", pre)
        {pre, nil}
      end
    else
      op = S.getprop(ctx, "op")
      options = S.getprop(ctx, "options")
      opname = S.getprop(op, "name")
      allow_op = S.getpath(options, "allow.op")
      points = S.getprop(op, "points")
      npoints = S.size(points)

      cond do
        not Enum.any?(H.op_keys(ctx), &H.allowed?(allow_op, &1)) ->
          action = H.op_action(ctx)

          {nil,
           Context.make_error(ctx, "point_op_allow",
             "Operation \"" <> opname <> if(action == nil, do: "", else: ":" <> action) <>
               "\" not allowed by SDK option allow.op value: \"" <>
               H.str_or(allow_op, "") <> "\"")}

        npoints == 0 ->
          {nil,
           Context.make_error(ctx, "point_no_points",
             "Operation \"" <> opname <> "\" has no endpoint definitions.")}

        npoints == 1 and lone_point_agrees?(ctx, op, S.getelem(points, 0)) ->
          S.setprop(ctx, "point", S.getelem(points, 0))
          {S.getprop(ctx, "point"), nil}

        true ->
          input = S.getprop(op, "input")

          {reqselector, selector} =
            if input == "data" do
              {S.getprop(ctx, "reqdata"), S.getprop(ctx, "data")}
            else
              {S.getprop(ctx, "reqmatch"), S.getprop(ctx, "match")}
            end

          point =
            Enum.reduce(0..(npoints - 1), {:cont, S.getelem(points, 0)}, fn
              _i, {:halt, p} ->
                {:halt, p}

              i, {:cont, _acc} ->
                point = S.getelem(points, i)
                select_def = H.to_map(S.getprop(point, "select"))

                found1 =
                  if selector != nil and select_def != nil do
                    exist = S.getprop(select_def, "exist")

                    if S.islist(exist) do
                      Enum.reduce_while(0..max(S.size(exist) - 1, 0), true, fn ei, _ ->
                        if S.size(exist) == 0 do
                          {:halt, true}
                        else
                          ek = S.getelem(exist, ei)
                          existkey = if is_binary(ek), do: ek, else: S.stringify(ek)
                          rv = S.getprop(reqselector, existkey)
                          sv = S.getprop(selector, existkey)
                          if rv == nil and sv == nil, do: {:halt, false}, else: {:cont, true}
                        end
                      end)
                    else
                      true
                    end
                  else
                    true
                  end

                found =
                  if found1 do
                    S.getprop(reqselector, "$action") == S.getprop(select_def, "$action")
                  else
                    false
                  end

                if found, do: {:halt, point}, else: {:cont, point}
            end)

          matched? = match?({:halt, _}, point)

          # select.exist can list more than the params needed to pick a point,
          # so nothing matched. A call without an action falls back to a
          # point without one, as generation does, and only to a route the
          # call can fill.
          {point, plain} =
            if matched? do
              {elem(point, 1), nil}
            else
              all = Enum.map(0..(npoints - 1), &S.getelem(points, &1))
              plain = Enum.filter(all, &(S.getprop(H.to_map(S.getprop(&1, "select")), "$action") == nil))
              fillable = Enum.filter(plain, &(unfilled(ctx, &1) == []))
              {if(fillable == [], do: nil, else: own_point(fillable)), plain}
            end

          unmatched_action =
            if not matched? and reqselector != nil,
              do: S.getprop(reqselector, "$action"),
              else: nil

          acting =
            if unmatched_action != nil,
              do:
                Enum.filter(
                  Enum.map(0..(npoints - 1), &S.getelem(points, &1)),
                  &(S.getprop(H.to_map(S.getprop(&1, "select")), "$action") == unmatched_action)
                ),
              else: []

          missing =
            acting
            |> Enum.flat_map(fn cand ->
              exist = S.getprop(H.to_map(S.getprop(cand, "select")), "exist")
              n = if S.islist(exist), do: S.size(exist), else: 0
              if n == 0, do: [], else: Enum.map(0..(n - 1), &S.getelem(exist, &1))
            end)
            |> Enum.map(fn ek -> if is_binary(ek), do: ek, else: S.stringify(ek) end)
            |> Enum.filter(&(S.getprop(reqselector, &1) == nil and S.getprop(selector, &1) == nil))
            |> Enum.uniq()

          err =
            cond do
              acting != [] ->
                Context.make_error(ctx, "point_no_match",
                  "Operation \"" <> opname <> "\" action \"" <> S.stringify(unmatched_action) <>
                    "\" has no endpoint whose required fields are all given (missing: " <>
                    Enum.join(missing, ", ") <> ").")

              # A request naming an action reaches the fallback only because
              # that action's own point failed its exist test, so it is
              # unbuildable whatever we pick. Refuse it BEFORE the guard
              # below, which compares the chosen point's $action and would
              # wave the request through whenever the fallback lands on the
              # action point itself.
              unmatched_action != nil ->
                Context.make_error(ctx, "point_action_invalid",
                  "Operation \"" <> opname <> "\" action \"" <> S.stringify(unmatched_action) <> "\" is not valid.")

              plain == [] ->
                Context.make_error(ctx, "point_action_required",
                  "Operation \"" <> opname <> "\" has only action endpoints; pass $action to choose one.")

              point == nil and plain != nil ->
                Context.make_error(ctx, "point_no_match",
                  "Operation \"" <> opname <> "\" has no endpoint whose path parameters are all given (missing: " <>
                    Enum.join(unfilled(ctx, own_point(plain)), ", ") <> ").")

              reqselector != nil ->
                req_action = S.getprop(reqselector, "$action")

                if req_action != nil and point != nil do
                  point_select = H.to_map(S.getprop(point, "select"))
                  point_action = S.getprop(point_select, "$action")

                  if req_action != point_action do
                    Context.make_error(ctx, "point_action_invalid",
                      "Operation \"" <> opname <> "\" action \"" <> S.stringify(req_action) <> "\" is not valid.")
                  end
                end

              true ->
                nil
            end

          if err != nil do
            {nil, err}
          else
            S.setprop(ctx, "point", point)
            {point, nil}
          end
      end
    end
  end
end
