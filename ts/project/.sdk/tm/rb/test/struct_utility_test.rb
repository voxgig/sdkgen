# ProjectName SDK struct utility test
#
# Corpus sections run through the vendored omni runner, via the resolver
# in test/omni.rb (struct-runner shape over native voxgig_omni;
# test/struct_runner.rb is retired - see
# docs/design/vendor-tag-rollout.md).

require 'minitest/autorun'
require 'json'
require_relative '../ProjectName_sdk'
require_relative 'omni'

# A helper for deep equality comparison using JSON round-trip.
def deep_equal(a, b)
  normalize = lambda { |v|
    case v
    when Hash
      sorted = {}
      v.keys.sort.each { |k| sorted[k] = normalize.call(v[k]) }
      sorted
    when Array
      v.map { |e| normalize.call(e) }
    else
      v
    end
  }
  JSON.generate(normalize.call(a)) == JSON.generate(normalize.call(b))
rescue
  a == b
end

# Path to the JSON test file
STRUCT_TEST_JSON_FILE = File.join(__dir__, '../SDKREL/.sdk/test/test.json')

class StructUtilityTest < Minitest::Test
  def setup
    # The struct corpus drives the LIVE SDK's struct utilities, as ts does.
    @client       = ProjectNameSDK.test(nil, nil)
    @runner       = ProjectNameOmni.make_runner(STRUCT_TEST_JSON_FILE, @client)
    @runpack      = @runner.call('struct')
    @spec         = @runpack[:spec]
    @runset       = @runpack[:runset]
    @runsetflags  = @runpack[:runsetflags]
    @struct       = ProjectNameStruct
    @minor_spec   = @spec["minor"]
    @walk_spec    = @spec["walk"]
    @merge_spec   = @spec["merge"]
    @getpath_spec = @spec["getpath"]
    @inject_spec  = @spec["inject"]
  end

  def test_exists
    %i[
      clone delprop escre escurl filter flatten getdef getelem getpath getprop
      haskey inject isempty isfunc iskey islist ismap isnode items join jsonify
      keysof merge pad pathify select setpath setprop size slice strkey stringify
      transform typify typename validate walk jm jt
      checkPlacement injectorArgs injectChild
    ].each do |meth|
      assert_respond_to @struct, meth, "Expected ProjectNameStruct to respond to #{meth}"
    end
  end

  # --- Minor tests ---

  def test_minor_isnode
    @runsetflags.call(@minor_spec["isnode"], {}, ProjectNameStruct.method(:isnode))
  end

  def test_minor_ismap
    @runsetflags.call(@minor_spec["ismap"], {}, ProjectNameStruct.method(:ismap))
  end

  def test_minor_islist
    @runsetflags.call(@minor_spec["islist"], {}, ProjectNameStruct.method(:islist))
  end

  def test_minor_iskey
    @runsetflags.call(@minor_spec["iskey"], { "null" => false }, ProjectNameStruct.method(:iskey))
  end

  def test_minor_strkey
    @runsetflags.call(@minor_spec["strkey"], { "null" => false }, ProjectNameStruct.method(:strkey))
  end

  def test_minor_isempty
    @runsetflags.call(@minor_spec["isempty"], { "null" => false }, ProjectNameStruct.method(:isempty))
  end

  def test_minor_isfunc
    @runsetflags.call(@minor_spec["isfunc"], {}, ProjectNameStruct.method(:isfunc))
    f0 = -> { nil }
    assert_equal true, ProjectNameStruct.isfunc(f0)
    assert_equal false, ProjectNameStruct.isfunc(123)
  end

  def test_minor_clone
    @runsetflags.call(@minor_spec["clone"], { "null" => false }, ProjectNameStruct.method(:clone))
    f0 = -> { nil }
    result = ProjectNameStruct.clone({ "a" => f0 })
    assert_equal true, deep_equal(result, { "a" => f0 })
  end

  def test_minor_escre
    @runsetflags.call(@minor_spec["escre"], {}, ProjectNameStruct.method(:escre))
  end

  def test_minor_escurl
    @runsetflags.call(@minor_spec["escurl"], {}, ProjectNameStruct.method(:escurl))
  end

  def test_minor_stringify
    @runsetflags.call(@minor_spec["stringify"], {}, lambda { |vin|
      value = vin.key?("val") ? (vin["val"] == ProjectNameOmni::NULLMARK ? "null" : vin["val"]) : ""
      ProjectNameStruct.stringify(value, vin["max"])
    })
  end

  def test_minor_pathify
    @runsetflags.call(@minor_spec["pathify"], { "null" => false }, lambda { |vin|
      path = vin.key?("path") ? vin["path"] : ProjectNameStruct::UNDEF
      ProjectNameStruct.pathify(path, vin["startin"] || vin["from"], vin["endin"])
    })
  end

  def test_minor_items
    @runsetflags.call(@minor_spec["items"], {}, ProjectNameStruct.method(:items))
  end

  def test_minor_getprop
    @runsetflags.call(@minor_spec["getprop"], { "null" => false }, lambda { |vin|
      if vin["alt"].nil?
        ProjectNameStruct.getprop(vin["val"], vin["key"])
      else
        ProjectNameStruct.getprop(vin["val"], vin["key"], vin["alt"])
      end
    })
  end

  def test_minor_getelem
    @runsetflags.call(@minor_spec["getelem"], { "null" => false }, lambda { |vin|
      if vin.key?("alt")
        ProjectNameStruct.getelem(vin["val"], vin["key"], vin["alt"])
      else
        ProjectNameStruct.getelem(vin["val"], vin["key"])
      end
    })
  end

  def test_minor_edge_getprop
    strarr = ['a', 'b', 'c', 'd', 'e']
    assert deep_equal(ProjectNameStruct.getprop(strarr, 2), 'c')
    assert deep_equal(ProjectNameStruct.getprop(strarr, '2'), 'c')
    intarr = [2, 3, 5, 7, 11]
    assert deep_equal(ProjectNameStruct.getprop(intarr, 2), 5)
    assert deep_equal(ProjectNameStruct.getprop(intarr, '2'), 5)
  end

  def test_minor_setprop
    @runsetflags.call(@minor_spec["setprop"], { "null" => false }, lambda { |vin|
      if vin.key?("val")
        ProjectNameStruct.setprop(vin["parent"], vin["key"], vin["val"])
      else
        ProjectNameStruct.setprop(vin["parent"], vin["key"])
      end
    })
  end

  def test_minor_delprop
    @runsetflags.call(@minor_spec["delprop"], {}, lambda { |vin|
      ProjectNameStruct.delprop(vin["parent"], vin["key"])
    })
  end

  def test_minor_edge_setprop
    strarr0 = ['a', 'b', 'c', 'd', 'e']
    strarr1 = ['a', 'b', 'c', 'd', 'e']
    assert deep_equal(ProjectNameStruct.setprop(strarr0, 2, 'C'), ['a', 'b', 'C', 'd', 'e'])
    assert deep_equal(ProjectNameStruct.setprop(strarr1, '2', 'CC'), ['a', 'b', 'CC', 'd', 'e'])
  end

  def test_minor_haskey
    @runsetflags.call(@minor_spec["haskey"], { "null" => false }, lambda { |vin|
      ProjectNameStruct.haskey(vin["src"], vin["key"])
    })
  end

  def test_minor_keysof
    @runsetflags.call(@minor_spec["keysof"], {}, ProjectNameStruct.method(:keysof))
  end

  def test_minor_join
    @runsetflags.call(@minor_spec["join"], { "null" => false }, lambda { |vin|
      ProjectNameStruct.join(vin["val"], vin["sep"], vin["url"])
    })
  end

  def test_minor_jsonify
    @runsetflags.call(@minor_spec["jsonify"], { "null" => false }, lambda { |vin|
      ProjectNameStruct.jsonify(vin["val"], vin["flags"])
    })
  end

  def test_minor_flatten
    @runsetflags.call(@minor_spec["flatten"], {}, lambda { |vin|
      ProjectNameStruct.flatten(vin["val"], vin["depth"])
    })
  end

  def test_minor_filter
    checks = {
      "gt3" => lambda { |item| item[1].is_a?(Numeric) && item[1] > 3 },
      "lt3" => lambda { |item| item[1].is_a?(Numeric) && item[1] < 3 },
    }
    @runsetflags.call(@minor_spec["filter"], {}, lambda { |vin|
      check = checks[vin["check"]] || lambda { |_item| true }
      ProjectNameStruct.filter(vin["val"], check)
    })
  end

  def test_minor_typename
    @runsetflags.call(@minor_spec["typename"], {}, ProjectNameStruct.method(:typename))
  end

  def test_minor_typify
    @runsetflags.call(@minor_spec["typify"], { "null" => false }, ProjectNameStruct.method(:typify))
  end

  def test_minor_size
    @runsetflags.call(@minor_spec["size"], { "null" => false }, ProjectNameStruct.method(:size))
  end

  def test_minor_slice
    @runsetflags.call(@minor_spec["slice"], { "null" => false }, lambda { |vin|
      ProjectNameStruct.slice(vin["val"], vin["start"], vin["end"])
    })
  end

  def test_minor_pad
    @runsetflags.call(@minor_spec["pad"], {}, lambda { |vin|
      ProjectNameStruct.pad(vin["val"], vin["pad"], vin["char"])
    })
  end

  def test_minor_setpath
    @runsetflags.call(@minor_spec["setpath"], {}, lambda { |vin|
      ProjectNameStruct.setpath(vin["store"], vin["path"], vin["val"])
    })
  end

  def test_minor_getdef
    f0 = -> { nil }
    assert_equal 1, ProjectNameStruct.getdef(1, 2)
    assert_equal 2, ProjectNameStruct.getdef(nil, 2)
    assert_equal "a", ProjectNameStruct.getdef("a", "b")
    assert_equal "b", ProjectNameStruct.getdef(nil, "b")
  end

  # --- Walk tests ---

  def test_walk_log
    spec_log = @walk_spec["log"]
    test_input = ProjectNameStruct.clone(spec_log["in"])
    expected_log = spec_log["out"]

    log = []

    walklog = lambda do |key, val, parent, path|
      k_str = key.nil? ? "" : ProjectNameStruct.stringify(key)
      p_str = parent.nil? ? "" : ProjectNameStruct.stringify(parent)
      v_str = ProjectNameStruct.stringify(val)
      t_str = ProjectNameStruct.pathify(path)
      log << "k=#{k_str}, v=#{v_str}, p=#{p_str}, t=#{t_str}"
      val
    end

    # after only
    ProjectNameStruct.walk(test_input, nil, walklog)
    assert deep_equal(log, expected_log["after"]),
      "Walk log (after) failed.\nExpected: #{expected_log["after"].inspect}\nGot: #{log.inspect}"

    log = []
    test_input = ProjectNameStruct.clone(spec_log["in"])
    # before only
    ProjectNameStruct.walk(test_input, walklog)
    assert deep_equal(log, expected_log["before"]),
      "Walk log (before) failed.\nExpected: #{expected_log["before"].inspect}\nGot: #{log.inspect}"

    log = []
    test_input = ProjectNameStruct.clone(spec_log["in"])
    # both
    ProjectNameStruct.walk(test_input, walklog, walklog)
    assert deep_equal(log, expected_log["both"]),
      "Walk log (both) failed.\nExpected: #{expected_log["both"].inspect}\nGot: #{log.inspect}"
  end

  def test_walk_basic
    spec_basic = @walk_spec["basic"]
    spec_basic["set"].each do |tc|
      input = ProjectNameStruct.clone(tc["in"])
      expected = tc["out"]

      walkpath = lambda do |_key, val, _parent, path|
        val.is_a?(String) ? "#{val}~#{path.join('.')}" : val
      end

      result = ProjectNameStruct.walk(input, walkpath)
      assert deep_equal(result, expected), "Walk basic: expected #{expected.inspect}, got #{result.inspect}"
    end
  end

  def test_walk_depth
    @runsetflags.call(@walk_spec["depth"], { "null" => false }, lambda { |vin|
      top = nil
      cur = nil
      copy = lambda { |key, val, _parent, _path|
        if key.nil? || ProjectNameStruct.isnode(val)
          child = ProjectNameStruct.islist(val) ? [] : {}
          if key.nil?
            top = cur = child
          else
            cur[key.is_a?(String) ? key : key.to_s] = child
            cur = child
          end
        else
          cur[key.is_a?(String) ? key : key.to_s] = val
        end
        val
      }
      ProjectNameStruct.walk(vin["src"], copy, nil, vin["maxdepth"])
      top
    })
  end

  def test_walk_copy
    cur = []
    walkcopy = lambda { |key, val, _parent, path|
      if key.nil?
        cur = []
        cur[0] = ProjectNameStruct.ismap(val) ? {} : ProjectNameStruct.islist(val) ? [] : val
        next val
      end
      v = val
      i = ProjectNameStruct.size(path)
      if ProjectNameStruct.isnode(v)
        v = ProjectNameStruct.ismap(v) ? {} : []
        cur[i] = v
      end
      ProjectNameStruct.setprop(cur[i - 1], key, v)
      val
    }
    @runsetflags.call(@walk_spec["copy"], {}, lambda { |vin|
      ProjectNameStruct.walk(vin, walkcopy)
      cur[0]
    })
  end

  # --- Merge tests ---

  def test_merge_basic
    spec_merge = @merge_spec["basic"]
    test_input = ProjectNameStruct.clone(spec_merge["in"])
    expected_output = spec_merge["out"]
    result = ProjectNameStruct.merge(test_input)
    assert deep_equal(result, expected_output),
      "Merge basic: expected #{expected_output.inspect}, got #{result.inspect}"
  end

  def test_merge_cases
    @runsetflags.call(@merge_spec["cases"], {}, ProjectNameStruct.method(:merge))
  end

  def test_merge_array
    @runsetflags.call(@merge_spec["array"], {}, ProjectNameStruct.method(:merge))
  end

  def test_merge_integrity
    @runsetflags.call(@merge_spec["integrity"], {}, ProjectNameStruct.method(:merge))
  end

  def test_merge_depth
    @runsetflags.call(@merge_spec["depth"], {}, lambda { |vin|
      ProjectNameStruct.merge(vin["val"], vin["depth"])
    })
  end

  def test_merge_special
    f0 = -> { nil }
    assert deep_equal(ProjectNameStruct.merge([f0]), f0)
    assert deep_equal(ProjectNameStruct.merge([nil, f0]), f0)
    assert deep_equal(ProjectNameStruct.merge([{ "a" => f0 }]), { "a" => f0 })
    assert deep_equal(ProjectNameStruct.merge([{ "a" => { "b" => f0 } }]), { "a" => { "b" => f0 } })
  end

  # --- getpath tests ---

  def test_getpath_basic
    @runsetflags.call(@getpath_spec["basic"], { "null" => false }, lambda { |vin|
      ProjectNameStruct.getpath(vin["store"], vin["path"])
    })
  end

  def test_getpath_relative
    @runsetflags.call(@getpath_spec["relative"], { "null" => false }, lambda { |vin|
      injdef = {}
      injdef['dparent'] = vin["dparent"] if vin.key?("dparent")
      injdef['dpath'] = vin["dpath"].split('.') if vin.key?("dpath") && vin["dpath"].is_a?(String)
      injdef['dpath'] = vin["dpath"] if vin.key?("dpath") && vin["dpath"].is_a?(Array)
      ProjectNameStruct.getpath(vin["store"], vin["path"], injdef)
    })
  end

  def test_getpath_handler
    @runsetflags.call(@getpath_spec["handler"], { "null" => false }, lambda { |vin|
      store = {
        '$TOP' => vin["store"],
        '$FOO' => lambda { 'foo' }
      }
      injdef = {
        'handler' => lambda { |inj, val, ref, _store|
          val.respond_to?(:call) ? val.call : val
        }
      }
      ProjectNameStruct.getpath(store, vin["path"], injdef)
    })
  end

  def test_getpath_special
    @runsetflags.call(@getpath_spec["special"], { "null" => false }, lambda { |vin|
      injdef = vin.key?("inj") ? vin["inj"] : nil
      ProjectNameStruct.getpath(vin["store"], vin["path"], injdef)
    })
  end

  # --- inject tests ---

  def test_inject_basic
    basic_spec = @inject_spec["basic"]
    test_input = ProjectNameStruct.clone(basic_spec["in"])
    result = ProjectNameStruct.inject(test_input["val"], test_input["store"])
    expected = basic_spec["out"]
    assert deep_equal(result, expected),
      "Inject basic: expected #{expected.inspect}, got #{result.inspect}"
  end

  def test_inject_string
    testcases = @inject_spec["string"]["set"]
    testcases.each do |entry|
      vin = ProjectNameStruct.clone(entry["in"])
      expected = entry["out"]
      result = ProjectNameStruct.inject(vin["val"], vin["store"])
      assert deep_equal(result, expected),
        "Inject string: expected #{expected.inspect}, got #{result.inspect}"
    end
  end

  def test_inject_deep
    testcases = @inject_spec["deep"]["set"]
    testcases.each do |entry|
      vin = ProjectNameStruct.clone(entry["in"])
      expected = entry["out"]
      result = ProjectNameStruct.inject(vin["val"], vin["store"])
      assert deep_equal(result, expected),
        "Inject deep: expected #{expected.inspect}, got #{result.inspect}"
    end
  end

  # --- transform tests ---

  def test_transform_basic
    basic_spec = @spec["transform"]["basic"]
    test_input = ProjectNameStruct.clone(basic_spec["in"])
    expected = basic_spec["out"]
    result = ProjectNameStruct.transform(test_input["data"], test_input["spec"])
    assert deep_equal(result, expected),
      "Transform basic: expected #{expected.inspect}, got #{result.inspect}"
  end

  def test_transform_paths
    @runsetflags.call(@spec["transform"]["paths"], {}, lambda { |vin|
      ProjectNameStruct.transform(vin["data"], vin["spec"])
    })
  end

  def test_transform_cmds
    @runsetflags.call(@spec["transform"]["cmds"], {}, lambda { |vin|
      ProjectNameStruct.transform(vin["data"], vin["spec"])
    })
  end

  def test_transform_each
    @runsetflags.call(@spec["transform"]["each"], {}, lambda { |vin|
      ProjectNameStruct.transform(vin["data"], vin["spec"])
    })
  end

  def test_transform_pack
    @runsetflags.call(@spec["transform"]["pack"], {}, lambda { |vin|
      ProjectNameStruct.transform(vin["data"], vin["spec"])
    })
  end

  def test_transform_ref
    @runsetflags.call(@spec["transform"]["ref"], {}, lambda { |vin|
      ProjectNameStruct.transform(vin["data"], vin["spec"])
    })
  end

  def test_transform_format
    @runsetflags.call(@spec["transform"]["format"], { "null" => false }, lambda { |vin|
      ProjectNameStruct.transform(vin["data"], vin["spec"])
    })
  end

  def test_transform_apply
    @runsetflags.call(@spec["transform"]["apply"], {}, lambda { |vin|
      ProjectNameStruct.transform(vin["data"], vin["spec"])
    })
  end

  def test_transform_edge_apply
    result = ProjectNameStruct.transform({}, ['`$APPLY`', lambda { |v, _s, _i| 1 + v }, 1])
    assert_equal 2, result
  end

  def test_transform_modify
    @runsetflags.call(@spec["transform"]["modify"], {}, lambda { |vin|
      ProjectNameStruct.transform(
        vin["data"],
        vin["spec"],
        {
          'modify' => lambda { |val, key, parent, *_rest|
            if !key.nil? && !parent.nil? && val.is_a?(String)
              parent[key.to_s] = '@' + val
            end
          }
        }
      )
    })
  end

  def test_transform_extra
    result = ProjectNameStruct.transform(
      { "a" => 1 },
      { "x" => "`a`", "b" => "`$COPY`", "c" => "`$UPPER`" },
      {
        'extra' => {
          "b" => 2,
          "$UPPER" => lambda { |inj, *_args|
            path = inj.path
            ProjectNameStruct.getprop(path, path.length - 1).to_s.upcase
          }
        }
      }
    )
    expected = { "x" => 1, "b" => 2, "c" => "C" }
    assert deep_equal(result, expected),
      "Transform extra: expected #{expected.inspect}, got #{result.inspect}"
  end

  def test_transform_funcval
    f0 = -> { 99 }
    assert deep_equal(ProjectNameStruct.transform({}, { "x" => 1 }), { "x" => 1 })
    assert deep_equal(ProjectNameStruct.transform({}, { "x" => f0 }), { "x" => f0 })
    assert deep_equal(ProjectNameStruct.transform({ "a" => 1 }, { "x" => "`a`" }), { "x" => 1 })
    assert deep_equal(ProjectNameStruct.transform({ "f0" => f0 }, { "x" => "`f0`" }), { "x" => f0 })
  end

  # --- validate tests ---

  # Each validate group, and its null flag. test_validate_every_group fails
  # on a group the corpus holds and this table leaves out.
  VALIDATE_GROUPS = {
    "basic" => false,
    "child" => true,
    "nof" => false,
    "exact" => true,
    "invalid" => false,
    "special" => true,
    "directive" => false,
    "all" => false,
    "len" => false,
    "range" => false,
    "rest" => false,
    "like" => false,
    "keys" => false,
    "match" => false,
    "contains" => false,
    "unique" => false,
    "if" => false,
    "defs" => false,
    "unknown" => false,
  }.freeze

  # A project corpus older than these groups lacks them, so each is skipped
  # by name there rather than failed.
  NEWER_GROUPS = %w[keys match contains unique if defs].freeze

  VALIDATE_GROUPS.each do |name, null_flag|
    define_method("test_validate_#{name}") do
      if NEWER_GROUPS.include?(name) && !@spec["validate"].key?(name)
        skip("corpus predates struct.validate.#{name} - refresh .sdk/test/struct from create-sdkgen")
      end
      @runsetflags.call(@spec["validate"][name], null_flag ? {} : { "null" => false }, lambda { |vin|
        ProjectNameStruct.validate(vin["data"], vin["spec"], vin["inj"])
      })
    end
  end

  def test_validate_every_group
    groups = @spec["validate"].select { |_name, group| group.is_a?(Hash) }.keys
    refute_empty groups, "the corpus holds no validate group"
    assert_equal [], groups - VALIDATE_GROUPS.keys,
      "the corpus holds validate groups this runner does not run"
  end

  def test_validate_edge
    errs = []
    ProjectNameStruct.validate({ "x" => 1 }, { "x" => '`$INSTANCE`' }, { 'errs' => errs })
    assert_equal 'Expected field x to be instance, but found integer: 1.', errs[0]
  end

  def test_validate_custom
    errs = []
    extra = {
      "$INTEGER" => lambda { |inj, *_args|
        key = inj.key
        out = ProjectNameStruct.getprop(inj.dparent, key)

        t = ProjectNameStruct.typify(out)
        if 0 == (ProjectNameStruct::T_integer & t)
          inj.errs.push("Not an integer at #{inj.path[1..-1].join('.')}: #{out}")
          return nil
        end
        out
      }
    }

    shape = { "a" => '`$INTEGER`' }

    out = ProjectNameStruct.validate({ "a" => 1 }, shape, { 'extra' => extra, 'errs' => errs })
    assert deep_equal(out, { "a" => 1 })
    assert_equal 0, errs.length

    out = ProjectNameStruct.validate({ "a" => "A" }, shape, { 'extra' => extra, 'errs' => errs })
    assert deep_equal(out, { "a" => "A" })
    assert deep_equal(errs, ["Not an integer at a: A"])
  end

  # --- select tests ---

  def test_select_basic
    @runsetflags.call(@spec["select"]["basic"], {}, lambda { |vin|
      ProjectNameStruct.select(vin["obj"], vin["query"])
    })
  end

  def test_select_operators
    @runsetflags.call(@spec["select"]["operators"], {}, lambda { |vin|
      ProjectNameStruct.select(vin["obj"], vin["query"])
    })
  end

  def test_select_edge
    @runsetflags.call(@spec["select"]["edge"], {}, lambda { |vin|
      ProjectNameStruct.select(vin["obj"], vin["query"])
    })
  end

  def test_select_alts
    @runsetflags.call(@spec["select"]["alts"], {}, lambda { |vin|
      ProjectNameStruct.select(vin["obj"], vin["query"])
    })
  end

  # --- json-builder tests ---

  def test_json_builder
    assert deep_equal(ProjectNameStruct.jm("a", 1), { "a" => 1 })
    assert deep_equal(ProjectNameStruct.jm("a", 1, "b", 2), { "a" => 1, "b" => 2 })
    assert deep_equal(ProjectNameStruct.jt(1, 2, 3), [1, 2, 3])
    assert deep_equal(ProjectNameStruct.jt(), [])
  end

end
