# ProjectName SDK control

class ProjectNameControl
  # A control's own member, a Hash that takes what its call was answered.
  HEARD = Object.new.freeze

  attr_accessor :throw_err, :explain, :actor, :paging, :transfer, :progress, :signal, :accept,
                :headers, :heard
  attr_reader :err

  def initialize(opts = {})
    @throw_err = opts[:throw_err]
    @err = nil
    @explain = opts[:explain]
    # Per-call audit actor (used by the audit feature).
    @actor = opts[:actor]
    # Per-call paging override (read by the paging feature when it is active).
    @paging = opts[:paging]
    # Set by an entity's binary handle: the slot and the direction its bytes move.
    @transfer = opts[:transfer]
    # Called as a binary transfer moves, at most every 100 ms and once at the end.
    @progress = opts[:progress]
    # One of the point's declared response types, sent as Accept.
    @accept = opts[:accept]
    # Headers for this call alone, over the client's headers option.
    @headers = opts[:headers]
    # Cancels the request: a callable of no arguments, true once cancelled,
    # or an object answering aborted? or aborted.
    @signal = opts[:signal]
    @heard = nil
  end

  def err=(err)
    @err = err
    @heard["err"] = err unless @heard.nil?
  end

  def self.cancelled?(signal)
    return true == signal.call if signal.respond_to?(:call)
    return true == signal.aborted? if signal.respond_to?(:aborted?)
    signal.respond_to?(:aborted) && true == signal.aborted
  end
end
