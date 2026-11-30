# ProjectName SDK base feature

class ProjectNameBaseFeature
  attr_accessor :version, :name, :active

  # Positions this feature when added via the client `extend` option:
  # "__before__" / "__after__" / "__replace__" name an already-added
  # feature (mirrors the ts feature `_options`).
  attr_accessor :_options

  def initialize
    @version = "0.0.1"
    @name = "base"
    @active = true
  end

  def get_version; @version; end
  def get_name; @name; end
  def get_active; @active; end

  def init(ctx, options); end

  # Waits ms as sleep would, polling the call's signal; true when it cancelled.
  def _wait(ms, sleep_fn, fetchdef)
    signal = fetchdef.is_a?(Hash) ? fetchdef["signal"] : nil
    return true if ProjectNameControl.cancelled?(signal)
    return false if ms.nil? || ms <= 0
    if sleep_fn.is_a?(Proc)
      sleep_fn.call(ms)
    else
      finish = Process.clock_gettime(Process::CLOCK_MONOTONIC) + ms / 1000.0
      until ProjectNameControl.cancelled?(signal)
        left = finish - Process.clock_gettime(Process::CLOCK_MONOTONIC)
        break if left <= 0
        sleep(signal.nil? ? left : [left, 0.01].min)
      end
    end
    ProjectNameControl.cancelled?(signal)
  end

  def _aborted(ctx)
    ctx.make_error("request_aborted", "request aborted")
  end
  def PostConstruct(ctx); end
  def PostConstructEntity(ctx); end
  def SetData(ctx); end
  def GetData(ctx); end
  def GetMatch(ctx); end
  def SetMatch(ctx); end
  def PrePoint(ctx); end
  def PreSpec(ctx); end
  def PreRequest(ctx); end
  def PreResponse(ctx); end
  def PreResult(ctx); end
  def PreDone(ctx); end
  def PreUnexpected(ctx); end
end
