# ProjectName SDK helpers

require 'securerandom'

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
  # a string's included, reaches the map it came from. Any other value is
  # the one given.
  def self.options_copy(v)
    case v
    when Hash then v.each_with_object({}) { |(k, x), h| h[k] = options_copy(x) }
    when Array then v.map { |x| options_copy(x) }
    when String then v.dup
    else v
    end
  end

  # Bytes of the system's random source as hex digits, never all zeros. rand
  # repeats in a program that seeds it.
  def self.random_hex(nbytes)
    loop do
      hex = SecureRandom.hex(nbytes)
      return hex if hex.match?(/[^0]/)
    end
  end
end
