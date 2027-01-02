
import {
  cmp, File, Content, fact, featureDocs, entitySession, optionPairs, optionPath,
  ownFetchLoad, primaryOpCall, entityName, litString,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { LANG } from './Language_rb'
import { fileSeed } from './fileexample_rb'
import { formatRubyHash, rbObject } from './utility_rb'


const ReadmeExamplesTest = cmp(function ReadmeExamplesTest(props: any) {
  const { target } = props
  const { model } = props.ctx$
  // The root README where the run writes one beside this target, and the
  // target's own documents where it writes them.
  const link = fact(target, 'link').readme
  const own = fact(target, 'phase').readme
  if ('' === link && !own) {
    return
  }

  const sdkbase = model.const.Name + '_sdk'
  const sdkfile = sdkbase + '.rb'

  // Entity accessor (client.<Name>) => fixture storage key (lowercase name),
  // derived from the model so fixtures seed under the key the mock expects.
  const entity = getModelPath(model, `main.${KIT}.entity`) || {}
  const entityLines = Object.values(entity)
    .filter((e: any) => e && e.active !== false)
    .map((e: any) => `    ${JSON.stringify(e.Name)} => ${JSON.stringify(e.name)},`)
    .join('\n')

  // The declared identity field of each entity that names one other than
  // `id`, by fixture key: the mock keys a record by it, so the seed does too.
  const idFieldLines = Object.values(entity)
    .filter((e: any) => e && e.active !== false &&
      'string' === typeof e.id?.field && '' !== e.id.field && 'id' !== e.id.field)
    .map((e: any) => `    ${JSON.stringify(e.name)} => ${JSON.stringify(e.id.field)},`)
    .join('\n')

  // The records and slot content the file examples read.
  const files = fileSeed(model, Object.values(entity)
    .filter((e: any) => e && e.active !== false && 'string' === typeof e.name), target)
  const sessions = Object.values(entity)
    .filter((e: any) => e && e.active !== false && null != entitySession(e))
    .map((e: any) => e.Name).sort()
  // The examples of an SDK with the binary feature turn it on.
  const sdkopts = featureDocs(model, target).some((f: any) => 'binary' === f.name) ?
    ', ' + rbObject(optionPairs(model, [['feature.binary.active', 'true']])) : ''
  const authActive = optionPath(model, 'auth.active')
  const credhint = null == authActive ? '"Pass the credential it names."' :
    '"Pass the credential it names, or set ' + authActive +
    ' to false for a client that calls only operations needing none."'
  const kit = model.main[KIT]
  const credentials = [...new Set([fact(kit, 'auth'), ...fact(kit, 'schemes')]
    .flatMap((s: any) => s.needs))].sort()
  // The call on a client that a block gives a transport of its own.
  const ownFetch = ownFetchLoad(model)
  const ownLoad = null == ownFetch ? 'nil' :
    primaryOpCall(LANG, entityName(ownFetch.ent), '', 'load', ownFetch.idF, ownFetch.ent).expr + '.data_get'

  File({ name: 'readme_examples_test.' + target.ext }, () => {
    Content(`# ${model.const.Name} SDK — documentation example COMPLETENESS GATE.
#
# Guarantees every fenced ruby code example across ALL THREE package docs is
# unit-tested. Reads the root ../../README.md, the Ruby ../README.md, and
# ../REFERENCE.md, extracts every fenced ruby block (tagged by source doc +
# index) and enforces:
#
#   1. SYNTAX — every block is compiled, not run, in this process; a Ruby
#      without RubyVM checks each with 'ruby -c'. Every documented ruby
#      example must parse.
#   2. RUN — every RUNNABLE block (one that constructs the SDK, drives client.,
#      or performs an entity op load/list/create/update/patch/remove) is EXECUTED
#      offline in test mode against the real SDK. A mock client the block makes
#      itself, ${model.const.Name}SDK.test(...), runs as printed; any other is
#      seeded. The captured output is scanned for a real Ruby-level error
#      (undefined method, wrong number of arguments, NameError, ...) REGARDLESS
#      of exit code, so a bug a documented begin/rescue swallows and prints
#      cannot slip through. Expected not-found domain errors are tolerated,
#      except in a block that makes its own mock client, which must seed what it
#      loads, or in a file example, whose record and content are seeded. A block that
#      drives an entity which is an upload session other than one in parts is
#      syntax-checked only: the mock answers no such session. Each
#      ${model.const.Name}SDK.new the block runs is also built as
#      written, outside test mode, and a client the SDK refuses with its own
#      error FAILS the block: a reader running it would get that error. An
#      environment variable the block reads, unset here, and a credential
#      option it passes empty, hold a placeholder for that build. A
#      construction whose arguments are all names the block never assigns is a
#      signature, and runs seeded only; one whose arguments cannot be
#      evaluated here, or that fails with any other error, is not judged.
#      Where the options give the client a transport of the block's own, an
#      operation on that client must read the record that direct reads, or the
#      block FAILS.
#   3. COMPLETENESS — every block is partitioned into exactly one of
#      {executed, syntaxchecked-nonrunnable, syntaxchecked-session,
#      illustration}; the counts must sum
#      to the total. A runnable-looking block that was not executed belongs to
#      no bucket and FAILS the gate.
#
# Ruby is dynamically typed, so syntax + actually running every example is the
# strongest check available without a live server.

require "minitest/autorun"
require "tempfile"
require "open3"
require "tmpdir"

class ReadmeExamplesTest < Minitest::Test
  # The three documentation sources this gate covers.
  DOCS = {
${'' === link ? '' : `    "root README" => File.join(__dir__, "..", ${link.split('/').map((seg: string) => JSON.stringify(seg)).join(', ')}),
`}${own ? `    "rb README" => File.join(__dir__, "..", "README.md"),
    "rb REFERENCE" => File.join(__dir__, "..", "REFERENCE.md"),
` : ''}  }
  SDK = File.join(__dir__, "..", "${sdkfile}")
  SDK_CLASS = "${model.const.Name}SDK"

  # SDK file basename (no extension) — used to strip the doc's own require of the
  # SDK file from a runnable block (we require it by absolute path).
  SDK_BASE = "${sdkbase}"

  # Entity accessor (client.<Name>) => fixture storage key (lowercase name).
  ENTITIES = {
${entityLines}
  }

  # Fixture key => the entity's declared identity field, where it is not "id".
  ID_FIELDS = {
${idFieldLines}
  }

  # Fixture key => the records a file example addresses, by id.
  FILE_RECORDS = ${formatRubyHash(files.entity, 1)}

  # Fixture key => the slot content those records hold.
  FILE_BINARY = ${formatRubyHash(files.binary, 1)}

  # The simulated network the seed adds, where a file example resumes a download.
  FILE_NET = ${formatRubyHash(files.net ?? {}, 1)}

  # A block that drives an entity which is an upload session, which the mock does not
  # answer, but for one in parts.
  SESSION_CALL = ${0 === sessions.length ? 'nil' :
    '/\\bclient\\.(?:' + sessions.join('|') + ')\\b[\\s\\S]*\\.(?:send|resume)\\(/'}

  # The client options every seeded constructor adds.
  SDK_OPTS = ${JSON.stringify(sdkopts)}

  # The options a scheme of this SDK authenticates with. A block's own
  # construction is built as written; where it passes one of these empty, or
  # reads an environment variable unset here, that build gets PLACEHOLDER: a
  # reader has the real value.
  CREDENTIALS = ${JSON.stringify(credentials)}
  PLACEHOLDER = "readme-placeholder"
  BUILT = "@@VOXBUILT"
  REFUSED = "@@VOXREFUSED "
  UNJUDGED = "@@VOXUNJUDGED"
  READ = "@@VOXREAD"
  MISREAD = "@@VOXMISREAD "
  # Where the options hold a transport of the block's own.
  FETCH_AT = ${JSON.stringify(ownFetch?.at ?? [])}.freeze
  OWN_LOAD = ${litString(LANG, ownLoad)}
  VALUES = %w[nil true false self].freeze
  ENV_READ = /\\bENV(?:\\.fetch\\s*\\(\\s*|\\s*\\[\\s*)["']([^"']+)["']/

  # Documented SDK method names — used only to recognise the NARROW
  # signature/method-table "illustration" class.
  METHODS = %w[options get_utility prepare direct data_get data_set match_get match_set make get_name]

  # The client VARIABLE, not the word: a gem or package name carries the word
  # between hyphens (voxgig-sdk-multifon-client-sdk).
  CLIENT = /(?<![\\w\\-.\\/"'])client(?![\\w\\-\\/"'])/

  # Ruby-level errors that indicate a real bug in a documented example (as
  # opposed to an expected not-found / domain error, which is tolerated), and
  # the ScriptError classes an SDK that does not load raises.
  FATAL = /NoMethodError|NameError|ArgumentError|SyntaxError|LoadError|NotImplementedError|undefined method|undefined local variable|uninitialized constant|wrong number of arguments/

  # The one error a snippet may leave uncaught: the not-found a test-mode call
  # gets for a record the mock does not hold.
  NOT_FOUND = /\\b404\\b|not found/i

  # A file's handle, not the client's builder of the same name, or an upload. A file
  # example's record is seeded, so a not-found there fails, as it does in a
  # block that makes its own mock client.
  FILE_HANDLE = /(?<!\\bclient)\\.binary\\b|\\.send\\(/

  # Extract every fenced ruby block from all three docs, each tagged with its
  # source doc label and its index within that doc.
  def ruby_blocks
    fence = (96.chr) * 3
    blocks = []
    DOCS.each do |label, path|
      assert File.exist?(path), "missing documentation source: #{label}"
      # Explicit UTF-8: the docs contain non-ASCII punctuation, and under a
      # POSIX/US-ASCII locale a default-encoded read makes scan raise
      # ArgumentError (invalid byte sequence).
      File.read(path, encoding: "UTF-8").scan(/#{fence}ruby\\r?\\n(.*?)#{fence}/m).each_with_index do |a, i|
        blocks << { doc: label, n: i, code: a[0] }
      end
    end
    blocks
  end

  # --- classification -------------------------------------------------------

  # A block is RUNNABLE when it constructs the SDK, drives client., or performs
  # an entity operation. Every runnable block MUST be executed.
  def runnable?(b)
    return false if session?(b)
    b =~ /#{Regexp.escape(SDK_CLASS)}\\.(?:new|test)\\b/ ||
      b =~ /#{CLIENT}\\./ ||
      b =~ /\\.(?:load|list|create|update|patch|remove)\\b/ ? true : false
  end

  def session?(b)
    !SESSION_CALL.nil? && SESSION_CALL.match?(b)
  end

  # A block "mentions the SDK" when it references the client variable, the SDK
  # class, an entity accessor, or an entity operation. A non-runnable block that
  # mentions the SDK but is not a signature illustration is an uncovered
  # runnable-looking block and must fail the completeness gate.
  def looks_sdk?(b)
    return true if b =~ CLIENT
    return true if b =~ /\\b#{Regexp.escape(SDK_CLASS)}\\b/
    return true if b =~ /\\.(?:load|list|create|update|patch|remove)\\b/
    ENTITIES.each_key { |name| return true if b =~ /\\.#{Regexp.escape(name)}\\b/ }
    false
  end

  # NARROW illustration class: a non-runnable block that references the SDK class
  # or a documented method NAME as a signature / method-table, and never uses a
  # live client variable. This is an explicit, restricted class — not a
  # catch-all — so an unexecuted block that uses a client variable cannot hide here.
  def illustration?(b)
    return false if runnable?(b)
    return false if b =~ CLIENT
    return true if b =~ /\\b#{Regexp.escape(SDK_CLASS)}\\b/
    METHODS.each { |m| return true if b =~ /\\b#{Regexp.escape(m)}\\s*\\(/ }
    false
  end

  # Partition label for a block: exactly one of the five.
  def classify(b)
    return "syntaxchecked_session" if session?(b)
    return "executed" if runnable?(b)
    return "illustration" if illustration?(b)
    return "syntaxchecked_nonrunnable" unless looks_sdk?(b)
    "unclassified"
  end

  # --- tests ----------------------------------------------------------------

  def test_docs_have_ruby_examples
    refute_empty ruby_blocks, "docs should contain ruby examples"
  end

  # Every ruby block across all three docs must parse.
  def test_ruby_snippets_have_valid_syntax
    failures = []
    ruby_blocks.each do |blk|
      error = syntax_error(blk)
      failures << "#{blk[:doc]} ##{blk[:n]}:\\n#{error}\\n#{blk[:code]}" unless error.nil?
    end
    assert_equal [], failures, "docs ruby blocks with syntax errors:\\n#{failures.join("\\n\\n")}"
  end

  # The block's syntax error, or nil. CRuby compiles the block in this process
  # without running it, which also refuses a top-level break, next, redo, retry
  # or yield that 'ruby -c' may pass. Any other Ruby runs 'ruby -c' on it.
  def syntax_error(blk)
    if defined?(RubyVM::InstructionSequence)
      begin
        RubyVM::InstructionSequence.compile(blk[:code], "#{blk[:doc]} ##{blk[:n]}")
        nil
      rescue SyntaxError => e
        e.message
      end
    else
      ruby_c_error(blk[:code])
    end
  end

  def ruby_c_error(code)
    Tempfile.create(["readme_rb_", ".rb"]) do |f|
      f.write(code)
      f.flush
      out, status = Open3.capture2e("ruby", "-c", f.path)
      status.success? ? nil : out.force_encoding(Encoding::UTF_8)
    end
  end

  # Build the SDK 'entity' fixture option (as Ruby source) for the entities a
  # block references, falling back to seeding all entities when none are named.
  def fixtures_literal(block)
    refs = ENTITIES.select { |name, _| block =~ /#{CLIENT}\\.#{Regexp.escape(name)}\\b/ }
    # The file of an upload can go to a record of another entity.
    refs = ENTITIES if refs.empty? || block.include?(".send(")
    entity = {}
    refs.each_value do |storage|
      record = { "id" => "test01" }
      record[ID_FIELDS[storage]] = "test01" if ID_FIELDS.key?(storage)
      entity[storage] = { "test01" => record }.merge(FILE_RECORDS[storage] || {})
    end
    seed = { "entity" => entity }
    binary = FILE_BINARY.select { |storage, _| refs.value?(storage) }
    seed["binary"] = binary unless binary.empty?
    seed["net"] = FILE_NET unless binary.empty? || FILE_NET.empty?
    seed.inspect
  end

  # Rewrite a runnable block into an executable offline test-mode program: the
  # doc's own require of the SDK file is stripped (we require it by absolute
  # path); a mock client the block makes itself, .test, stays as printed; any
  # .new or signature, its argument list matched to the parenthesis that
  # balances it, becomes <Sdk>SDK.test(<fixtures>), each .new but a signature
  # built as written first; a block that only uses a client variable gets such
  # a constructor prepended. Answers the program, how many signatures it holds,
  # and how many mock clients of its own.
  def to_runner(block)
    signatures = 0
    mocks = 0
    fixtures = fixtures_literal(block)
    seeded = "#{SDK_CLASS}.test(#{fixtures}#{SDK_OPTS})"
    # Drop the doc's own require of the SDK file; we require it by absolute path.
    source = block.gsub(/^[ \\t]*require(?:_relative|_once)?[^\\n]*#{Regexp.escape(SDK_BASE)}[^\\n]*\\r?\\n?/i, "")
    ctor_re = /#{Regexp.escape(SDK_CLASS)}\\.(?<how>new|test)(?<args>\\((?:[^()]|\\g<args>)*\\))?/
    body =
      if source =~ /#{Regexp.escape(SDK_CLASS)}\\.(?:new|test)\\b/
        source.gsub(ctor_re) do
          written = $~[0]
          how = $~[:how]
          args = ($~[:args] || "()")[1...-1]
          if signature?(args, block)
            signatures += 1 if "new" == how
            seeded
          elsif "test" == how
            mocks += 1
            written
          else
            "$readme_as_written.call(-> { [#{args}] })"
          end
        end
      else
        "client = #{seeded}\\n" + source
      end
    ["require_relative #{SDK.inspect}\\n" + as_written(block, seeded) + body, signatures, mocks]
  end

  # A construction whose arguments are all names the block never assigns is a
  # signature, the parameters named under its heading.
  def signature?(args, block)
    names = args.split(",", -1).map(&:strip)
    return false if names.empty?
    names.all? do |name|
      name.match?(/\\A[A-Za-z_]\\w*\\z/) && !VALUES.include?(name) &&
        !block.match?(/(?<![\\w.@$:])#{name}\\s*=(?![=~>])|\\|[^|]*\\b#{name}\\b[^|]*\\||\\bdef\\s+#{name}\\b/)
    end
  end

  # The build as written, and a placeholder for each environment variable the
  # block reads that is unset here.
  def as_written(block, seeded)
    env = block.scan(ENV_READ).flatten.uniq.map do |name|
      "ENV[#{name.dump}] = #{PLACEHOLDER.dump} if ENV[#{name.dump}].to_s.empty?\\n"
    end
    env.join + <<~HELPER
      $readme_as_written = lambda do |thunk|
        begin
          args = thunk.call
        rescue StandardError, ScriptError
          puts #{UNJUDGED.dump}
          return #{seeded}
        end
        if args[0].is_a?(Hash)
          args[0] = args[0].dup
          #{CREDENTIALS.inspect}.each do |name|
            key = args[0].key?(name) ? name : name.to_sym
            args[0][key] = #{PLACEHOLDER.dump} if args[0].key?(key) && args[0][key].to_s.empty?
          end
        end
        begin
          client = #{SDK_CLASS}.new(*args)
          puts #{BUILT.dump}
        rescue StandardError => e
          if e.respond_to?(:is_sdk_error) && true == e.is_sdk_error && e.code.is_a?(String) && !e.code.empty?
            puts #{REFUSED.dump} + (e.code + ": " + e.message).dump
          else
            puts #{UNJUDGED.dump}
          end
        else
          $readme_read.call(client, args[0])
        end
        #{seeded}
      end
      # A client on a transport of the block's own reads by an operation the
      # record that direct reads.
      $readme_read = lambda do |client, options|
        fetch = #{FETCH_AT.inspect}.inject(options) do |held, name|
          held.is_a?(Hash) ? (held[name] || held[name.to_sym]) : nil
        end
        return if #{FETCH_AT.empty?} || fetch.nil?
        said = client.direct({ "path" => "/", "method" => "GET" })["data"]
        return unless said.is_a?(Hash) && !said.empty?
        begin
          record = #{OWN_LOAD}
        rescue StandardError
          puts #{UNJUDGED.dump}
          return
        end
        whole = record.is_a?(Hash) && said.all? { |name, value| value == record[name] }
        puts whole ? #{READ.dump} : #{MISREAD.dump} + "answered \\#{said}, read \\#{record}"
      end
    HELPER
  end

  # The builds a block's output reports, counted in tally, and a failure for
  # each client the SDK refused, or whose operation missed its record.
  def as_written_failures(seg, blk, tally)
    failures = []
    seg.each_line do |line|
      line = line.strip
      if line == BUILT
        tally[:built] += 1
      elsif line == UNJUDGED
        tally[:unjudged] += 1
      elsif line == READ
        tally[:read] += 1
      elsif line.start_with?(MISREAD)
        failures << "#{blk[:doc]} ##{blk[:n]} gives its client a transport of its own, and an operation on " \\
          "that client misses the record:\\n    #{line[MISREAD.length..]}\\n\\n#{blk[:code]}"
      elsif line.start_with?(REFUSED)
        tally[:built] += 1
        said = line[REFUSED.length..].undump
        fix = said.start_with?("auth_required: ") ?
          ${credhint} :
          "Change the options as the error says."
        failures << "#{blk[:doc]} ##{blk[:n]} builds a client the SDK refuses outside test mode, " \\
          "as a reader running it would see:\\n    #{said}\\n  #{fix}\\n\\n#{blk[:code]}"
      end
    end
    failures
  end

  # Every RUNNABLE block is executed offline in test mode and must not raise a
  # real Ruby-level error — even one an error-handling example swallows in a
  # rescue and prints: the captured output is scanned for FATAL either way, so a
  # programming error in a documented begin/rescue cannot slip through. An SDK
  # error the snippet leaves uncaught fails it too, unless it is a not-found
  # outside a file example and a block's own mock client.
  def test_ruby_examples_run_offline
    failures = []
    tally = { built: 0, signatures: 0, unjudged: 0, read: 0 }
    runnable = ruby_blocks.select { |blk| runnable?(blk[:code]) }
    ran = runnable.length

    # BATCHED. One ruby process for every runnable block, not one each. A
    # spawn per snippet dominated this suite on the large SDKs.
    #
    # Each snippet is loaded inside its own anonymous Module, so constants and
    # methods do not collide, and is bracketed by markers so output is
    # attributed back. The interpreter is SHARED, which is the cost of
    # batching: a snippet that mutates global state or calls exit! affects
    # what follows it.
    #
    # So the batch is not trusted blindly. Any snippet whose END marker never
    # arrives is re-run on its own, in a fresh process, and that isolated
    # result is the one that counts.
    if ran > 0
      Dir.mktmpdir("readme_batch_") do |dir|
        paths = {}
        mocked = {}
        runnable.each_with_index do |blk, i|
          path = File.join(dir, "snip_#{i}.rb")
          program, signatures, mocks = to_runner(blk[:code])
          tally[:signatures] += signatures
          File.write(path, program)
          paths[i] = path
          mocked[i] = mocks > 0
        end

        driver = File.join(dir, "_driver.rb")
        File.write(driver, batch_driver(paths))
        # A file example writes where it runs: this directory, removed after.
        out, status = Open3.capture2e("ruby", driver, chdir: dir)
        # A pipe is tagged with the locale's encoding; the snippets wrote UTF-8.
        out.force_encoding(Encoding::UTF_8)

        runnable.each_with_index do |blk, i|
          seg = batch_segment(out, i)
          code = status.exitstatus
          solo = seg.nil?
          if solo
            alone, sstatus = Open3.capture2e("ruby", paths[i], chdir: dir)
            alone.force_encoding(Encoding::UTF_8)
            seg = alone
            code = sstatus.exitstatus
          end
          raised = seg[/^FATAL: (.*)$/, 1]
          raised = seg if raised.nil? && code != 0 && solo
          if seg =~ FATAL ||
              (!raised.nil? && (raised !~ NOT_FOUND || mocked[i] || blk[:code] =~ FILE_HANDLE))
            failures << "#{blk[:doc]} ##{blk[:n]} (exit #{code}):\\n#{seg}\\n#{blk[:code]}"
          end
          failures.concat(as_written_failures(seg, blk, tally))
        end
      end
    end
    warn "\\nreadme: built #{tally[:built]} as written, #{tally[:signatures]} signatures, " \\
      "#{tally[:unjudged]} not evaluable"
    warn "readme: read #{tally[:read]} records through a transport of a block's own"
    assert_operator ran, :>, 0, "expected at least one runnable example to execute"
    assert_equal [], failures, "docs ruby examples raised a real error when run offline:\\n#{failures.join("\\n\\n")}"
  end

  # The batch driver: load each snippet into its own anonymous Module so its
  # constants and methods cannot collide with another's. The at_exit hook is
  # what makes a hard death recoverable — it emits the END marker for whichever
  # snippet was in flight, so the harness can tell "this one died" from "the
  # batch never reached it", and re-run only what it must.
  def batch_driver(paths)
    list = paths.keys.sort.map { |i| [i, paths[i]] }
    <<~DRIVER
      files = #{list.inspect}
      current = nil
      at_exit do
        if current
          puts
          puts "@@VOXEND \\#{current}"
        end
      end
      files.each do |(i, path)|
        current = i
        env = ENV.to_h
        puts
        puts "@@VOXBEGIN \\#{i}"
        begin
          Module.new.module_eval(File.read(path, encoding: "UTF-8"), path)
        rescue Exception => e
          puts "FATAL: \\#{e.class}: \\#{e.message}"
        end
        ENV.replace(env)
        puts
        puts "@@VOXEND \\#{i}"
        current = nil
      end
    DRIVER
  end

  # Output between this snippet's markers, or nil when the END marker is
  # absent — the batch never got past it, so only an isolated re-run can say.
  def batch_segment(text, i)
    b = text.index("@@VOXBEGIN #{i}")
    return nil if b.nil?
    b += "@@VOXBEGIN #{i}".length
    e = text.index("@@VOXEND #{i}", b)
    return nil if e.nil?
    text[b...e].strip
  end

  # COMPLETENESS GATE: every fenced ruby block is partitioned into exactly one of
  # {executed, syntaxchecked-nonrunnable, syntaxchecked-session, illustration},
  # and the counts must sum to the total. A block that references the SDK but is neither runnable (so
  # not executed) nor a narrow signature illustration is "unclassified" — a
  # runnable-looking example that would be silently skipped — and fails the gate.
  def test_ruby_examples_are_completely_classified
    blocks = ruby_blocks
    buckets = { "executed" => [], "syntaxchecked_nonrunnable" => [], "syntaxchecked_session" => [],
                "illustration" => [], "unclassified" => [] }
    per_doc = {}
    blocks.each do |blk|
      cls = classify(blk[:code])
      buckets[cls] << blk
      d = (per_doc[blk[:doc]] ||= { "total" => 0, "executed" => 0, "syntaxchecked_nonrunnable" => 0,
                                    "syntaxchecked_session" => 0, "illustration" => 0, "unclassified" => 0,
                                    "ran" => [], "session" => [] })
      d["total"] += 1
      d[cls] += 1
      d["ran"] << blk[:n] if cls == "executed"
      d["session"] << blk[:n] if cls == "syntaxchecked_session"
    end

    summary = "ReadmeExamplesTest — ruby example coverage:\\n"
    per_doc.each do |doc, c|
      extra = c["unclassified"] > 0 ? " UNCLASSIFIED=#{c["unclassified"]}" : ""
      summary += format("  %-14s total=%d executed=%d syntaxchecked=%d illustration=%d%s\\n",
                        doc, c["total"], c["executed"], c["syntaxchecked_nonrunnable"] + c["syntaxchecked_session"],
                        c["illustration"], extra)
      summary += format("  %-14s executed blocks %s%s\\n", doc, c["ran"].empty? ? "none" : c["ran"].join(", "),
                        c["session"].empty? ? "" : "; syntax-checked only, as the mock answers no such upload session: " +
                        c["session"].join(", "))
    end
    warn "\\n" + summary

    unclassified = buckets["unclassified"].map { |b| "#{b[:doc]} ##{b[:n]}:\\n#{b[:code]}" }
    assert_equal [], unclassified,
                 "runnable-looking ruby blocks that were neither executed nor a signature illustration:\\n#{unclassified.join("\\n\\n")}"

    total = blocks.length
    sum = buckets["executed"].length + buckets["syntaxchecked_nonrunnable"].length +
          buckets["syntaxchecked_session"].length + buckets["illustration"].length
    assert_equal total, sum,
                 "every ruby block must be executed, syntaxchecked-nonrunnable, or illustration.\\n#{summary}"

    assert_operator buckets["executed"].length, :>, 0, "expected at least one executed ruby example"
  end
end
`)
  })
})


export {
  ReadmeExamplesTest
}
