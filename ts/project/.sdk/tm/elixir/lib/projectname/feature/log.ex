# ProjectName SDK log feature
#
# Logs each pipeline hook via an injectable logger (options.logger, a fn of the
# record or a map with an "info" fn), defaulting to stderr at `level`.

defmodule ProjectName.Feature.Log do
  alias Voxgig.Struct, as: S
  alias ProjectName.Feature, as: F

  @hooks ~w(PostConstruct PostConstructEntity SetData GetData SetMatch GetMatch
            PrePoint PreSpec PreRequest PreResponse PreResult)

  @levels ~w(trace debug info warn error fatal silent)

  def new do
    f = F.base("log")
    F.install(f, "init", fn ctx, opts -> init(f, ctx, opts) end)

    Enum.each(@hooks, fn hook ->
      F.install(f, hook, fn ctx -> loghook(f, hook, ctx) end)
    end)

    f
  end

  def init(f, ctx, options) do
    active = F.init_common(f, ctx, options)

    if active do
      logger = S.getprop(F.opts(f), "logger")

      logger =
        if S.ismap(logger) or S.isfunc(logger) do
          logger
        else
          stderr_logger(S.getprop(F.opts(f), "level"))
        end

      S.setprop(f, "logger", logger)
    end

    nil
  end

  # A fn for each level the built-in logger writes, and none for one below the
  # level configured. An unknown name is read as info.
  defp stderr_logger(level) do
    floor = if level in @levels, do: level, else: "info"

    @levels
    |> Enum.drop_while(&(&1 != floor))
    |> List.delete("silent")
    |> Enum.flat_map(fn name ->
      tag = "[" <> String.upcase(name) <> "] "
      [name, fn record -> IO.write(:stderr, tag <> S.jsonify(record, S.jm(["indent", 0])) <> "\n") end]
    end)
    |> S.jm()
  end

  # A log line leaves the pipeline, so it carries the cleaned record: the
  # spec after auth holds the credential, and a logger serialises whatever it
  # is handed.
  defp loghook(f, hook, ctx) do
    if F.active?(f) do
      logger = S.getprop(f, "logger")
      log_fn = if S.isfunc(logger), do: logger, else: S.getprop(logger, "info")

      if S.isfunc(log_fn) do
        op = S.getprop(ctx, "op")
        opname = if op != nil, do: S.getprop(op, "name"), else: ""

        record =
          F.clean(ctx, S.jm([
            "hook", hook,
            "op", opname,
            "spec", S.getprop(ctx, "spec"),
            "ctx", ProjectName.Context.to_data(ctx)
          ]))

        log_fn.(record)
      end
    end

    nil
  end
end
