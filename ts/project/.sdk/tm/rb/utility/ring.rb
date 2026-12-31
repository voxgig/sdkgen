# ProjectName SDK utility: ring
require_relative 'struct/voxgig_struct'
module ProjectNameUtilities
  # Stands where a value holds itself, so that no later walk runs on and on.
  class CircularReference
    # @return [String]
    def to_s
      "a circular reference"
    end
    alias inspect to_s
  end
  LOOP = CircularReference.new.freeze

  # The levels a value may have before it is looked at for one that holds itself.
  RING_DEPTH = 64

  # A copy of one's own of a value, as the struct library's clone makes it. That
  # has no end for a value that holds itself, whose copy here does so too.
  # @param val [Object]
  # @return [Object]
  def self.own_copy(val)
    ring_at(val).nil? ? ProjectNameStruct.clone(val) : copy_in(val, {}.compare_by_identity)
  end

  # @param val [Object]
  # @param made [Hash]
  # @return [Object]
  def self.copy_in(val, made)
    return made[val] if made.key?(val)
    case val
    when Hash then val.each_with_object(made[val] = {}) { |(key, item), out| out[key] = copy_in(item, made) }
    when Array then val.each_with_object(made[val] = []) { |item, out| out << copy_in(item, made) }
    else val
    end
  end

  # The dotted place where a value first meets one that holds it.
  # @param val [Object]
  # @return [String, nil]
  def self.ring_at(val)
    deep?(val, RING_DEPTH) ? ring_in(val, {}.compare_by_identity)&.join(".") : nil
  rescue SystemStackError
    nil
  end

  # @param val [Object]
  # @param levels [Integer]
  # @return [Boolean]
  def self.deep?(val, levels)
    case val
    when Hash then 0 == levels || val.any? { |_, item| deep?(item, levels - 1) }
    when Array then 0 == levels || val.any? { |item| deep?(item, levels - 1) }
    else LOOP.equal?(val)
    end
  end

  # The values a walk has met: true while it is within one, false from then on.
  # @param val [Object]
  # @param met [Hash]
  # @return [Array<String>, nil]
  def self.ring_in(val, met)
    return [] if LOOP.equal?(val) || met[val]
    return nil if met.key?(val) || !(val.is_a?(Hash) || val.is_a?(Array))
    met[val] = true
    pairs_of(val).each do |key, item|
      at = ring_in(item, met)
      return [key.to_s, *at] unless at.nil?
    end
    met[val] = false
    nil
  end
end
