# ProjectName SDK helpers

module ProjectNameHelpers
  def self.to_map(v)
    v.is_a?(Hash) ? v : nil
  end

  def self.to_int(v)
    v.is_a?(Numeric) ? v.to_i : -1
  end

  def self.get_ctx_prop(m, key)
    return nil if m.nil?
    m[key]
  end

  # A copy with hashes, arrays and strings of its own, so no write into it,
  # a string's included, reaches the map it came from; frozen if asked.
  # Any other value is the one given.
  def self.options_copy(v, frozen = false)
    out = case v
          when Hash then v.each_with_object({}) { |(k, x), h| h[k] = options_copy(x, frozen) }
          when Array then v.map { |x| options_copy(x, frozen) }
          when String then v.dup
          else return v
          end
    frozen ? out.freeze : out
  end
end
