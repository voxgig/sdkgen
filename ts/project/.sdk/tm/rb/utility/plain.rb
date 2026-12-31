# ProjectName SDK utility: plain
require 'json'
require 'set'
require 'time'
require 'uri'
require_relative 'struct/voxgig_struct'
require_relative 'binary'
module ProjectNameUtilities
  # Where Ruby, its json library or ActiveSupport gives every object, or every
  # value of a container's class, a method.
  SHARED_OWNERS = %w[
    Object Kernel Enumerable JSON ActiveSupport Struct Data Set OpenStruct Range
  ].freeze

  # The methods a value gives a form or a text of itself by.
  FORM_METHODS = %i[iso8601 to_str to_s to_hash as_json to_json to_h to_ary each].freeze

  # A number's text as JSON has it, or as Ruby writes one that is none.
  NUMBER_TEXT = /\A(-?\d+(\.\d+)?(e[-+]?\d+)?|NaN|-?Infinity)\z/i.freeze

  # Stands where a value holds itself, so that no later walk runs on and on.
  class CircularReference
    # @return [String]
    def to_s
      "a circular reference"
    end
    alias inspect to_s
  end
  LOOP = CircularReference.new.freeze

  # Whose own text only says what they are: a function, a class, a thread, a file source.
  TEXTLESS = [
    CircularReference, Proc, Method, UnboundMethod, Module, Thread, ProjectNameBinarySourceBase
  ].freeze

  # One reading of a value. The forms hold what it has reached, by identity: a
  # loop until a form is known, and from then on where that form holds a loop,
  # so what a walk gives never outgrows what it was given.
  class Walk
    # @return [Boolean]
    attr_reader :body, :formless
    # @return [Hash]
    attr_reader :forms
    # @return [Integer]
    attr_reader :loops

    # @param body [Boolean]
    def initialize(body)
      @body = body
      @forms = { LOOP => LOOP }.compare_by_identity
      @loops = 0
      @formless = false
    end

    # A value JSON may have no form for, which stays.
    # @param val [Object]
    # @return [Object]
    def leave(val)
      @formless = true
      @loops += 1 if LOOP.equal?(val)
      val
    end
  end

  # What a program passes, as the values JSON has, or the same object where
  # nothing in it changes. A value JSON has no form for stays. So does one whose
  # class has a to_s of its own, since a URL or a header sends its text, but not
  # in a body, where it is what it holds.
  # @param val [Object]
  # @param body [Boolean]
  # @return [Object]
  def self.plain(val, body = false)
    walked(val, Walk.new(body))
  end

  # @param val [Object]
  # @param walk [Walk]
  # @return [Object] the value itself where it is too deep to walk
  def self.walked(val, walk)
    plain_in(val, walk)
  rescue SystemStackError
    walk.leave(val)
  end

  # @param val [Object]
  # @param walk [Walk]
  # @return [Object]
  def self.plain_in(val, walk)
    return val if settled?(val)
    form = walk.forms[val]
    return LOOP.equal?(form) ? walk.leave(LOOP) : form if walk.forms.key?(val)
    walk.forms[val] = LOOP
    before = walk.loops
    form = case val
           when Hash then plain_hash(val, walk)
           when Array then plain_array(val, walk)
           else
             form = plain_form(val, walk.body)
             form.equal?(val) ? walk.leave(val) : plain_in(form, walk)
           end
    walk.forms[val] = form if before == walk.loops
    form
  end

  # Whether JSON has a value as it is, a few levels of hashes and lists
  # included. Most of a body is that, so a walk does not remember one.
  # @param val [Object]
  # @param levels [Integer]
  # @return [Boolean]
  def self.settled?(val, levels = 4)
    case val
    when String, Integer, Float, nil, true, false then true
    when Hash
      0 != levels && val.all? { |name, item| name.is_a?(String) && settled?(item, levels - 1) }
    when Array then 0 != levels && val.all? { |item| settled?(item, levels - 1) }
    else false
    end
  end

  # A text key wins over a symbol of the same name.
  # @param val [Hash]
  # @param walk [Walk]
  # @return [Hash]
  def self.plain_hash(val, walk)
    news = {}
    renamed = false
    val.each do |key, item|
      form = plain_in(item, walk)
      news[key] = form unless form.equal?(item)
      renamed ||= !key.is_a?(String)
    end
    return val if news.empty? && !renamed
    val.each_with_object({}) do |(key, item), out|
      name = key_name(key)
      out[name] = news.fetch(key, item) if key.is_a?(String) || !val.key?(name)
    end
  end

  # @param val [Array]
  # @param walk [Walk]
  # @return [Array]
  def self.plain_array(val, walk)
    out = val
    val.each_with_index do |item, at|
      form = plain_in(item, walk)
      next if form.equal?(item)
      out = val.dup if out.equal?(val)
      out[at] = form
    end
    out
  end

  # One step from a value towards JSON's, or the value itself where there is none.
  # @param val [Object]
  # @param body [Boolean]
  # @return [Object]
  def self.plain_form(val, body)
    val = val.__getobj__ while stands_for_another?(val)
    case val
    when String, nil, true, false then return val
    when Symbol then return val.to_s
    end
    # Asked, since a duration of ActiveSupport's says that it is a number.
    return val if val.is_a?(Numeric) || kept?(val)
    return iso_text(val) if val.respond_to?(:iso8601)
    text = text_of(val)
    return text unless text.nil?
    return val if !body && own_text?(val)

    held = given_as(val, :to_hash, Hash)
    return held unless held.nil?
    return form_by(val, :as_json) if own_method?(val, :as_json)
    return parsed(val) if own_method?(val, :to_json)
    held = names_of(val) || items_of(val)
    return held unless held.nil?
    val.respond_to?(:as_json) ? form_by(val, :as_json) : val
  end

  # Whether a value is a delegator whose class adds no form or text of its own.
  # @param val [Object]
  # @return [Boolean]
  def self.stands_for_another?(val)
    return false unless defined?(::Delegator) && ::Delegator === val
    FORM_METHODS.none? { |name| val.class.method_defined?(name) }
  end

  # What a value's own method gives, with no options for one that must have them.
  # @param val [Object]
  # @param name [Symbol]
  # @return [Object]
  def self.form_by(val, name)
    takes = Kernel.instance_method(:method).bind_call(val, name).arity
    [1, -2].include?(takes) ? val.public_send(name, {}) : val.public_send(name)
  end

  # Content for a file slot or a raw body, a function, a class or a folder: no
  # part of a record.
  # @param val [Object]
  # @return [Boolean]
  def self.kept?(val)
    source?(val) || stream?(val) ||
      [Proc, Method, Module, Dir, ProjectNameBodyPlan, ProjectNameResponseStream].any? { |kind| kind === val }
  end

  # ISO 8601 text, with as many digits of a second as there are, by threes.
  # @param val [Object]
  # @return [String]
  def self.iso_text(val)
    part = given_as(val, :subsec, Numeric) || given_as(val, :sec_fraction, Numeric) || 0
    return val.iso8601 if 0 == part
    val.iso8601([3, 6, 9].find { |n| 1 == (part.to_r * 10**n).denominator } || 9)
  end

  # @param val [Object]
  # @return [String, nil]
  def self.text_of(val)
    return val.to_s if val.is_a?(URI::Generic) || (defined?(::IPAddr) && val.is_a?(::IPAddr))
    given_as(val, :to_str, String)
  end

  # @param val [Object]
  # @return [Object]
  def self.parsed(val)
    JSON.parse(form_by(val, :to_json))
  rescue JSON::ParserError
    val
  end

  # The module whose method a value answers with, or nil. A delegator answers
  # with the method of what it holds. The value itself is not asked, since a
  # record may have a member named method.
  # @param val [Object]
  # @param name [Symbol]
  # @return [Module, nil]
  def self.owner_of(val, name)
    return nil unless val.respond_to?(name)
    val = val.__getobj__ while delegated?(val, name)
    Kernel.instance_method(:method).bind_call(val, name).owner
  rescue NameError
    nil
  end

  # Whether a delegator hands a call on, as those of a DelegateClass do by a
  # method they define.
  # @param val [Object]
  # @param name [Symbol]
  # @return [Boolean]
  def self.delegated?(val, name)
    return false unless defined?(::Delegator) && ::Delegator === val
    owner = val.class.method_defined?(name) ? val.class.instance_method(name).owner : nil
    owner.nil? || (owner.is_a?(Class) && owner.name.nil? && ::Delegator.equal?(owner.superclass))
  end

  # @param val [Object]
  # @param name [Symbol]
  # @return [Boolean]
  def self.own_method?(val, name)
    owner = owner_of(val, name)
    !owner.nil? && !SHARED_OWNERS.include?(owner.name.to_s.split("::").first)
  end

  # Whether a value's class has a text of its own, as a range and a version
  # number have. A list's is made to be read by a person.
  # @param val [Object]
  # @return [Boolean]
  def self.own_text?(val)
    val.is_a?(Range) || (!val.is_a?(Array) && !val.respond_to?(:keys) && own_method?(val, :to_s))
  end

  # Whether a value has a text for a URL or a header. What Ruby says of any
  # object is none.
  # @param val [Object]
  # @return [Boolean]
  def self.text?(val)
    TEXTLESS.none? { |kind| kind === val } && own_text?(val)
  end

  # @param val [Object]
  # @param name [Symbol]
  # @param kind [Class]
  # @return [Object, nil]
  def self.given_as(val, name, kind)
    out = val.respond_to?(name) ? val.public_send(name) : nil
    out.is_a?(kind) ? out : nil
  end

  # The names and values of a map of any type, or of an object that gives them,
  # one level deep; nil for a value that holds no names. A typed argument of
  # this SDK has nil for what it was not given.
  # @param val [Object]
  # @return [Hash, nil]
  def self.names_of(val)
    return val if val.is_a?(Hash)
    return nil if val.nil? || kept?(val)
    held = given_as(val, :to_hash, Hash)
    return nil if held.nil? && given_as(val, :to_ary, Array)
    held = given_as(val, :to_h, Hash) if held.nil? && Enumerable != owner_of(val, :to_h)
    typed = val.is_a?(Struct) && val.class.to_s.start_with?("ProjectName::")
    typed && !held.nil? ? held.compact : held
  end

  # A value as the server that gets it in a URL reads it: one JSON has no form
  # for as its text. One that has none stays, for the call to refuse.
  # @param val [Object]
  # @return [Object]
  def self.sent_form(val)
    val = plain(val)
    case val
    when Hash then val.transform_values { |item| sent_form(item) }
    when Array then val.map { |item| sent_form(item) }
    when String then utf8(val)
    when nil, true, false, Numeric then val
    else text?(val) ? val.to_s : val
    end
  end

  # The items of a list of any type but an endless one; nil for a value that
  # has none.
  # @param val [Object]
  # @return [Array, nil]
  def self.items_of(val)
    held = given_as(val, :to_ary, Array)
    return held unless held.nil?
    return nil unless val.respond_to?(:each_entry)
    return nil if val.respond_to?(:size) && Float::INFINITY == val.size
    val.to_a
  rescue TypeError, RangeError
    nil
  end

  # @param key [Object]
  # @return [String]
  def self.key_name(key)
    key.is_a?(String) ? key : plain(key).to_s
  end

  # The same map with each name as text, one level deep; any other value as it is.
  # @param val [Object]
  # @return [Object]
  def self.text_keys(val)
    return val unless val.is_a?(Hash) && val.any? { |key, _| !key.is_a?(String) }
    val.each_with_object({}) do |(key, item), out|
      name = key_name(key)
      out[name] = item if key.is_a?(String) || !val.key?(name)
    end
  end

  # A name given twice holds the list of its values.
  # @param pairs [Array<Array(Object, Object)>]
  # @return [Hash]
  def self.pairs_map(pairs)
    pairs.group_by { |name, _| name.to_s }
      .transform_values { |held| 1 == held.length ? held[0][1] : held.map(&:last) }
  end

  # The simple style of a path or a header: a list's items, or a map's names
  # and values in turn.
  # @param val [Object]
  # @return [Array]
  def self.simple_items(val)
    val = plain(val)
    val.is_a?(Hash) ? val.compact.sort.flatten(1) : (val.is_a?(Array) ? val : [val]).compact
  end

  # Names with their values, from any form that holds them: a map of any type
  # or a list of pairs. Nil for anything else.
  # @param val [Object]
  # @return [Hash, nil]
  def self.name_map(val)
    out = plain(val.is_a?(Hash) || val.is_a?(Array) ? val : plain_form(val, true))
    out = pairs_map(out) if pairs?(out)
    out.is_a?(Hash) ? out : nil
  end

  # @param val [Object]
  # @return [Boolean]
  def self.pairs?(val)
    val.is_a?(Array) && val.all? do |pair|
      pair.is_a?(Array) && 2 == pair.length && !pair[0].nil? && !ProjectNameStruct.isnode(pair[0])
    end
  end

  # The names and values of a call's own headers, each value as the text that
  # goes out. A nil stays, since it drops the client's header of its name, and so
  # does a value with no text, for the call to refuse.
  # @param val [Object]
  # @return [Hash, nil]
  def self.header_map(val)
    name_map(val)&.to_h do |name, item|
      [name, item.nil? || !textless(item, []).nil? ? item : header_text(name, item)]
    end
  end

  # A value's text in a URL, a header or a cookie. That of a list or a map is JSON's.
  # @param val [Object]
  # @return [String]
  def self.wire_text(val)
    return scalar_text(val) if val.is_a?(Numeric)
    return val.nil? ? "null" : val.to_s unless val.is_a?(Hash) || val.is_a?(Array)
    text = json_body(val)
    text.is_a?(String) ? text : ""
  end

  # Whether a value is a list that holds no list or map.
  # @param val [Object]
  # @return [Boolean]
  def self.flat?(val)
    val.is_a?(Array) && val.none? { |item| item.is_a?(Hash) || item.is_a?(Array) }
  end

  # Where the first value in an argument that has no text is, and what it is: an
  # item goes out by its own, what is deeper as JSON, and in brackets by its own too.
  # @param val [Object]
  # @param path [Array<String>]
  # @param whole [Boolean]
  # @param deep [Boolean]
  # @return [Array(Array<String>, String), nil]
  def self.textless(val, path, whole = true, deep = false)
    val = plain(val) if whole
    unless val.is_a?(Hash) || val.is_a?(Array)
      return text?(val) ? nil : [path, kind_name(val)]
    end
    unless whole
      place, kind = formless(plain(val, true))
      return kind.nil? ? nil : [path + place, kind]
    end
    pairs_of(val).each do |name, item|
      found = textless(item, path + [name.to_s], deep, deep)
      return found unless found.nil?
    end
    nil
  rescue SystemStackError
    [path, "a value nested too deep"]
  end

  # @param name [Object]
  # @param val [Object]
  # @return [String]
  def self.header_text(name, val)
    return val if val.is_a?(String)
    simple_items(val).map { |item| utf8(wire_text(item)) }
      .join("cookie" == name.to_s.downcase ? "; " : ",")
  end

  # A call's match or data, from a map of any type. Nil for a value that holds
  # no names. A value in pieces stays, which the field it is given for may take
  # as a file.
  # @param val [Object]
  # @return [Hash, nil]
  def self.record(val)
    return nil if val.nil?
    out = val.is_a?(Hash) ? val : plain_form(val, true)
    return nil unless out.is_a?(Hash)
    walk = Walk.new(false)
    in_pieces(out).each { |item| walk.forms[item] = item }
    walked(out, walk)
  end

  # The values in pieces among a call's, and among the items of a list.
  # @param data [Hash]
  # @return [Array<Object>]
  def self.in_pieces(data)
    data.values.flat_map { |val| val.is_a?(Array) ? val : [val] }.select { |item| pieces?(item) }
  end

  # What an entity holds stays as the program gave it, but a map of another
  # type is read as a hash.
  # @param val [Object]
  # @return [Hash, nil]
  def self.held_map(val)
    val.is_a?(Hash) ? val : plain(record(val))
  end

  # An entity's copy of its match, where a value that holds itself ends at a
  # mark, for the call to refuse.
  # @param val [Object]
  # @return [Hash]
  def self.match_copy(val)
    held = held_map(val) || {}
    ProjectNameStruct.clone(held)
  rescue SystemStackError
    plain(held)
  end

  # What a reader gets of a match that a handle sends as a call's data: what a
  # file or a whole body in it is, never its content.
  # @param match [Hash]
  # @param files [Array<String>] the names that hold a file
  # @return [Hash]
  def self.shown_match(match, files)
    match.to_h do |key, val|
      name = key_name(key)
      [key, shown(val, name == RAW_BODY, files.include?(name))]
    end
  end

  # @param val [Object]
  # @param body [Boolean] whether it is a whole body
  # @param file [Boolean]
  # @return [Object]
  def self.shown(val, body = false, file = false)
    case val
    when Hash then val.transform_values { |item| shown(item) }
    when Array then val.map { |item| shown(item, false, file) }
    when String then body || (file && bytes?(val)) ? { "binary$" => "bytes", "size" => val.bytesize } : val
    else source?(val) ? val.to_h : (read_once?(val) ? { "binary$" => "stream" } : val)
    end
  end

  # A whole body in pieces, which a supplied transport can send as each comes:
  # what gives items in turn and is no collection, nor one whose first item is
  # no text. One of unknown size is not asked, since that would read it.
  # @param val [Object]
  # @return [Boolean]
  def self.pieces?(val)
    return false if val.is_a?(String) || stream?(val) || !val.respond_to?(:each)
    return false if val.is_a?(Range) || val.is_a?(Set) || val.respond_to?(:each_pair) ||
      val.respond_to?(:to_ary)
    size = val.respond_to?(:size) ? val.size : nil
    !size.is_a?(Integer) || 0 == size || !val.respond_to?(:first) || val.first.is_a?(String)
  end

  # Whether a value can be read a single time, and so not be a part as it is.
  # @param val [Object]
  # @return [Boolean]
  def self.read_once?(val)
    stream?(val) || pieces?(val)
  end

  # A body as the SDK's own transport sends it: one in pieces whole, its text or
  # bytes joined, and any other as JSON. An ArgumentError says what it cannot
  # send.
  # @param body [Object]
  # @return [Object]
  def self.sent_body(body)
    return body if body.nil? || body.is_a?(String) || stream?(body)
    return json_body(body) unless pieces?(body)
    items = []
    body.each { |item| items << item }
    items.all?(String) ? items.map { |item| to_bytes(item) }.join : json_body(items)
  end

  # A raw request's arguments as the pipeline reads them: its headers, query
  # and params as hashes with text names, and its method and path as text. A
  # query given as text joins the path. An ArgumentError names an argument that
  # is none of these. An Enumerator can be read once, so the headers of the
  # control are read here as well.
  # @param given [Object]
  # @return [Hash, ArgumentError]
  def self.direct_args(given)
    return given if given.is_a?(ArgumentError)
    names = given.nil? ? {} : names_of(given)
    return ArgumentError.new("raw request: takes a map of arguments, got #{given.class}") if names.nil?

    args = text_keys(names).dup
    args["method"] = plain(args["method"]).to_s
    args["method"] = "GET" if args["method"].empty?
    args["path"] = plain(args["path"]).to_s
    %w[headers query params].each do |name|
      held = args[name]
      args[name] = name_map(held)
      next if held.nil? || !args[name].nil?
      text = "query" == name ? plain(held) : nil
      unless text.is_a?(String)
        return ArgumentError.new("raw request: \"#{name}\" takes names with their values, got #{held.class}")
      end
      args["path"] = with_query(args["path"], text.sub(/\A[?&]/, ""))
    end

    ctrl = text_keys(names_of(args["ctrl"]))
    ctrl = ctrl.merge("headers" => header_map(ctrl["headers"])) if ctrl && !ctrl["headers"].nil?
    args["ctrl"] = ctrl
    args
  end

  # @param path [String]
  # @param text [String]
  # @return [String]
  def self.with_query(path, text)
    return path if text.empty?
    route, query, fragment = PartUrl.call(path)
    joint = query.empty? ? "?" : (query.end_with?("?", "&") ? "" : "&")
    "#{route}#{query}#{joint}#{text}#{fragment}"
  end

  # A body's JSON text. An ArgumentError names the first value JSON has no form for.
  # @param body [Object]
  # @return [String, ArgumentError]
  def self.json_body(body)
    walk = Walk.new(true)
    val = walked(body, walk)
    refused = walk.formless ? refusal(val, []) : nil
    return refused unless refused.nil?
    text = ProjectNameStruct.jsonify(val, { "indent" => 0 })
    "__JSONIFY_FAILED__" == text ? refusal(val, []) || text : text
  end

  # Whether JSON has no form for a whole body, whatever it holds.
  # @param body [Object]
  # @return [Boolean]
  def self.unknown_body?(body)
    return false if body.is_a?(Hash) || body.is_a?(Array)
    place, = formless(plain(body, true))
    !place.nil? && place.empty?
  end

  # A form's fields: a value with a text of its own as that text, but as JSON in
  # place of a file, and a map as JSON has it. An ArgumentError names the first
  # value a field cannot hold.
  # @param data [Object]
  # @param files [Boolean]
  # @return [Object, ArgumentError]
  def self.form_data(data, files = false)
    return data unless data.is_a?(Hash)
    data.to_h do |name, val|
      listed = val.is_a?(Array)
      items = (listed ? val : [val]).map { |item| form_item(item, files) }
      items.each_with_index do |item, at|
        next if item.is_a?(String) || item.is_a?(Numeric) || source?(item) || (files && read_once?(item))
        refused = refusal(item, listed ? [name, at.to_s] : [name])
        return refused unless refused.nil?
      end
      [name, listed ? items : items[0]]
    end
  end

  # @param val [Object]
  # @param file [Boolean]
  # @return [Object]
  def self.form_item(val, file)
    return val if file && pieces?(val)
    val = plain(val)
    return val if val.nil? || true == val || false == val || val.is_a?(Numeric)
    return val.to_s if text?(val) && !file
    kept?(val) ? val : plain(val, true)
  end

  # Names the first value of a body that JSON has no form for, and what it is.
  # @param val [Object]
  # @param path [Array<String>]
  # @return [ArgumentError, nil] nil also where the body is too deep to look
  def self.refusal(val, path)
    place, kind = formless(val)
    return nil if kind.nil?
    names = path + place
    ArgumentError.new("request body: the value#{names.empty? ? "" : " of \"#{place_text(names)}\""} " \
      "has no JSON form (#{kind})")
  rescue SystemStackError
    nil
  end

  # @param names [Array<String>]
  # @return [String]
  def self.place_text(names)
    names.map { |name| name.dup.force_encoding(Encoding::UTF_8).scrub }.join(".")
  end

  # What an error calls a value.
  # @param val [Object]
  # @return [String]
  def self.kind_name(val)
    LOOP.equal?(val) ? val.to_s : source?(val) ? "BinarySource" : val.class.to_s
  end

  # @param val [Hash, Array]
  # @return [Hash, Array<Array(Integer, Object)>]
  def self.pairs_of(val)
    val.is_a?(Hash) ? val : val.each_with_index.map { |item, at| [at, item] }
  end

  # @param val [Object]
  # @return [Array(Array<String>, String), nil] where that value is, and what it is
  def self.formless(val)
    case val
    when nil, true, false, Integer, Float then nil
    when String then json_string?(val) ? nil : [[], "binary String"]
    when Hash, Array
      pairs_of(val).each do |name, item|
        found = name.is_a?(String) && !json_string?(name) ? [[], "binary String"] : formless(item)
        return [[name.to_s] + found[0], found[1]] unless found.nil?
      end
      nil
    else
      val.is_a?(Numeric) && NUMBER_TEXT.match?(val.to_s) ? nil : [[], kind_name(val)]
    end
  end

  # Whether JSON can hold a text, as its writer sees it.
  # @param text [String]
  # @return [Boolean]
  def self.json_string?(text)
    return true if Encoding::UTF_8 == text.encoding && text.valid_encoding?
    !JSON.generate(text).nil?
  rescue JSON::GeneratorError, EncodingError
    false
  end
end
