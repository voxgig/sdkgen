# ProjectName SDK concurrency test
#
# Requests in flight at once on one client. Each resolves its operation
# through the cache the client's root context shares with every request,
# registers and cleans secrets through the one registry the client holds, and
# updates what each active feature keeps for the client. Those that need an
# access token share one refresh of it.
#
# The interpreter switches threads about every 100ms, so each test runs long
# enough to be switched in the middle of a resolution or a registration. A
# feature's update is a few lines long, so the tests of features switch
# threads at random lines of feature code instead.

require "minitest/autorun"
require "timeout"
require_relative "../ProjectName_sdk"
require_relative "runner"

class ConcurrencyTest < Minitest::Test
  ROUNDS = 3
  WIDTH = 8
  OPS = 6000
  SEEDED = 1000
  ADDED = 400
  MASKED = "a [redacted] b [redacted] c"

  # A feature's requests and what it keeps for the client: options set beside
  # active, the transport's answer ("fail" with a 503, "slow" after the
  # deadline), the path in its record that counts each request once, and the
  # one holding the records, or the last record's number, that numbers each once.
  FEATURE_RUNS = {
    "audit" => { "count" => "records", "seq" => "records" },
    "clienttrack" => { "count" => "requests" },
    "cost" => { "count" => "total.calls", "seq" => "last.seq" },
    "idempotency" => { "options" => { "methods" => ["GET", "POST"] }, "count" => "issued" },
    "log" => { "options" => { "logger" => {} } },
    "metrics" => { "count" => "total.count" },
    "netsim" => { "count" => "calls" },
    "proxy" => { "options" => { "url" => "http://proxy.concurrency.test:3128" }, "count" => "routed" },
    "ratelimit" => { "options" => { "rate" => 1_000_000 } },
    "rbac" => { "options" => { "rules" => { "*" => "read" }, "permissions" => ["read"] }, "count" => "allowed" },
    "retry" => { "options" => { "count" => 1, "delay" => { "min" => 0, "max" => 0 } }, "answer" => "fail",
                 "count" => "attempts" },
    "streaming" => { "count" => "opened" },
    "telemetry" => { "count" => "spans" },
    "timeout" => { "options" => { "ms" => 1 }, "answer" => "slow", "count" => "count" },
  }.freeze
  FEATURE_ROUNDS = 20
  # A project may start these for every client: a cache would answer some of
  # these requests, and a rate limit would hold them.
  BARE = { "cache" => { "active" => false }, "ratelimit" => { "active" => false } }.freeze
  LISTS = 100
  STALE = "CONCURRENCY-STALE"

  # Runs the block on WIDTH threads, released once every one is waiting, and
  # returns what they raised.
  def at_once
    lock = Mutex.new
    waiting = 0
    ready = Queue.new
    gate = Queue.new
    seen = Queue.new
    raised = Queue.new
    threads = (0...WIDTH).map do |n|
      Thread.new do
        lock.synchronize { waiting += 1 }
        ready << n
        gate.pop
        seen << lock.synchronize { waiting }
        yield n
      rescue Exception => e
        raised << e
      end
    end
    WIDTH.times { ready.pop }
    WIDTH.times { gate << true }
    threads.each(&:join)
    released = Array.new(seen.size) { seen.pop }
    assert_equal [WIDTH] * WIDTH, released, "threads released before #{WIDTH} were waiting"
    Array.new(raised.size) { raised.pop }
  end

  def test_concurrent_resolutions_share_one_cached_operation
    ROUNDS.times do |round|
      client = ProjectNameSDK.test(nil, nil)
      utility = client.get_utility
      root = client.get_root_ctx
      ops = Array.new(WIDTH) { Array.new(OPS) }

      raised = at_once do |n|
        OPS.times { |k| ops[n][k] = utility.make_context.call({ "opname" => "op#{k}" }, root).op }
      end

      assert_empty raised, "round #{round} raised: #{raised.inspect}"
      OPS.times do |k|
        cached = utility.make_context.call({ "opname" => "op#{k}" }, root).op
        WIDTH.times do |n|
          assert_same cached, ops[n][k], "round #{round}: op#{k} resolved to more than one Operation"
        end
      end
    end
  end

  # A live client whose transport answers at once.
  def live_client
    ProjectNameSDK.new(ProjectNameTestRunner.at_path({
      "auth" => { "active" => false },
      "base" => "http://concurrency.test/api",
      "allow" => { "op" => ["direct"] },
      "system" => {
        "fetch" => lambda { |_url, _fetchdef|
          [{ "status" => 200, "statusText" => "OK", "headers" => {},
             "json" => lambda { { "ok" => true } } }, nil]
        },
      },
      "feature" => BARE,
    }))
  end

  # Half the threads register their secrets; the rest run body until those
  # are done or it returns false. Returns what the threads raised.
  def while_registering(utility, root, &body)
    lock = Mutex.new
    registering = WIDTH / 2
    at_once do |n|
      if n < WIDTH / 2
        begin
          ADDED.times { |k| utility.clean_add.call(root, "ADDED-SECRET-#{n}-#{k}") }
        ensure
          lock.synchronize { registering -= 1 }
        end
      else
        while 0 < lock.synchronize { registering }
          break unless body.call(n)
          Thread.pass
        end
      end
    end
  end

  def assert_every_secret_masked(utility, root)
    (WIDTH / 2).times do |n|
      ADDED.times do |k|
        added = "ADDED-SECRET-#{n}-#{k}"
        assert_equal "[redacted]", utility.clean.call(root, added), "#{added} was registered but not masked"
      end
    end
  end

  # Secrets registered on some threads while others clean: every clean masks
  # what was registered before it, the longer secret whole, and no
  # registration is lost.
  def test_concurrent_registration_keeps_every_secret_masked
    client = ProjectNameSDK.test(nil, nil)
    utility = client.get_utility
    root = client.get_root_ctx
    SEEDED.times { |k| utility.clean_add.call(root, "SEEDED-SECRET-#{k}") }
    utility.clean_add.call(root, "INNER-SECRET")
    utility.clean_add.call(root, "OUTER-INNER-SECRET-TAIL")
    text = "a INNER-SECRET b OUTER-INNER-SECRET-TAIL c"
    assert_equal MASKED, utility.clean.call(root, text)

    wrong = Queue.new
    raised = while_registering(utility, root) do
      got = utility.clean.call(root, text)
      wrong << got if MASKED != got
      MASKED == got
    end

    cleaned = Array.new(wrong.size) { wrong.pop }
    assert_empty raised, "raised: #{raised.inspect}"
    assert_empty cleaned, "cleaned to: #{cleaned.inspect}"
    assert_every_secret_masked(utility, root)
  end

  # Requests on one client while secrets register on it: each request copies
  # the client's options, the registry among them.
  def test_concurrent_requests_survive_registration
    client = live_client
    utility = client.get_utility
    root = client.get_root_ctx
    SEEDED.times { |k| utility.clean_add.call(root, "SEEDED-SECRET-#{k}") }

    failed = Queue.new
    raised = while_registering(utility, root) do |n|
      res = client.direct({ "path" => "p#{n}" })
      failed << res unless true == res["ok"]
      true == res["ok"]
    end

    requests = Array.new(failed.size) { failed.pop }
    assert_empty raised, "raised: #{raised.inspect}"
    assert_empty requests, "a request failed: #{requests.inspect}"
    assert_every_secret_masked(utility, root)
  end

  # Runs the block with threads switching at random lines of the client's
  # feature code, which the interpreter's lock would otherwise run unswitched.
  # Switching at every line would keep the threads in step.
  def switching(client)
    traces = []
    if defined?(RubyVM::InstructionSequence)
      client.features.map(&:class).uniq.each do |klass|
        (klass.instance_methods(false) + klass.private_instance_methods(false)).each do |name|
          code = klass.instance_method(name)
          next if RubyVM::InstructionSequence.of(code).nil?
          trace = TracePoint.new(:line) { Thread.pass if rand(2).zero? }
          trace.enable(target: code)
          traces << trace
        end
      end
    end
    yield
  ensure
    traces.each(&:disable)
  end

  # Answers each request with a list of one record, or as answer says.
  def feature_fetch(answer)
    lambda { |_url, _fetchdef|
      sleep(0.05) if "slow" == answer
      failed = "fail" == answer
      [{ "status" => failed ? 503 : 200, "statusText" => failed ? "Service Unavailable" : "OK",
         "headers" => { "content-type" => "application/json" },
         "json" => lambda { [{ "id" => "c1" }] } }, nil]
    }
  end

  # A live client with the named feature active, or with none where name is nil.
  def feature_client(name, run)
    options = {
      "auth" => { "active" => false },
      "base" => "http://concurrency.test/api",
      "system" => { "fetch" => feature_fetch(run["answer"]) },
      "feature" => BARE,
    }
    options["feature"] = BARE.merge(name => (run["options"] || {}).merge("active" => true)) unless name.nil?
    ProjectNameSDK.new(ProjectNameTestRunner.at_path(options))
  end

  # The client's entity accessors, by entity name.
  def accessors(client)
    found = {}
    ProjectNameSDK.public_instance_methods(false).each do |accessor|
      next unless accessor.to_s.match?(/\A[A-Z]/)
      entity = begin
        client.public_send(accessor)
      rescue StandardError
        nil
      end
      found[entity.get_name] = accessor if entity.respond_to?(:get_name)
    end
    found
  end

  # The accessor of the first of the SDK's entities, by name, whose list
  # succeeds on client.
  def lister(client)
    accessors(client).sort.each do |_name, accessor|
      begin
        client.public_send(accessor).list
      rescue StandardError
        next
      end
      return accessor
    end
    nil
  end

  # The value at a dotted path in what the named feature keeps for the client.
  def kept(client, name, path)
    path.split(".").reduce(client.instance_variable_get("@_#{name}")) do |at, key|
      at.is_a?(Hash) ? at[key] : nil
    end
  end

  # What is wrong with what the named feature kept after total requests, if anything.
  def miscounted(client, name, run, total)
    count = run["count"]
    unless count.nil?
      counted = kept(client, name, count)
      got = counted.is_a?(Array) ? counted.length : counted
      return "#{name}: #{count} is #{got.inspect} after #{total} requests" if total != got
    end
    seq = run["seq"]
    return nil if seq.nil?
    numbered = kept(client, name, seq)
    if numbered.is_a?(Array)
      distinct = numbered.map { |rec| rec["seq"] }.uniq.length
      if numbered.length != distinct
        return "#{name}: #{numbered.length} records carry #{distinct} distinct sequence numbers"
      end
    elsif total != numbered
      return "#{name}: #{seq} is #{numbered.inspect} after #{total} requests"
    end
    nil
  end

  # A token endpoint, and an API that refuses STALE, the first `refuses` times
  # where that is given. A refresh runs the block, given its number, and answers
  # the next token, the first with a life of `expires` seconds; while `failing`
  # is set it is a 503, after 300 ms. With a `gap`, no request carrying STALE is
  # refused before all have arrived, and each that much later than the last.
  # Where it `rotates`, it takes each refresh token once, answering with the
  # next, and the API refuses ACCESS01 too.
  class RefreshApi
    attr_reader :refreshed, :refused, :sent
    attr_accessor :failing

    def initialize(gap: 0, expires: nil, refuses: Float::INFINITY, rotates: false, &during)
      @refreshed = 0
      @refused = 0
      @sent = []
      @takes = "CONCURRENCY-REFRESH" if rotates
      @stale = rotates ? [STALE, "ACCESS01"] : [STALE]
      @failing = false
      @gap = gap
      @expires = expires
      @refuses = refuses
      @during = during || ->(_nth) { sleep 0.01 }
      @lock = Mutex.new
    end

    def fetch
      lambda { |url, fetchdef| url.end_with?("/auth/token") ? refresh(fetchdef) : list(url, fetchdef) }
    end

    private

    def refresh(fetchdef)
      nth = @lock.synchronize { @refreshed += 1 }
      if @failing
        sleep 0.3
        return answer(503, {})
      end
      token = { "access_token" => format("ACCESS%02d", nth) }
      token["expires_in"] = @expires if 1 == nth && !@expires.nil?
      if @takes
        @sent << JSON.parse(fetchdef["body"])["refresh_token"]
        return answer(401, {}) if @sent.last != @takes
        token["refresh_token"] = @takes = format("ROTATED%02d", nth)
      end
      @during.call(nth)
      answer(200, token)
    end

    def list(url, fetchdef)
      nth = nil
      if @stale.any? { |token| carries?(url, fetchdef, token) }
        nth = @lock.synchronize { @refused += 1 if @refused < @refuses }
      end
      return answer(200, [{ "id" => "c1" }]) if nth.nil?
      if 0 < @gap
        limit = Time.now + 10
        sleep 0.001 until WIDTH <= @refused || limit < Time.now
        sleep nth * @gap
      end
      answer(401, {})
    end

    def answer(status, body)
      text = { 200 => "OK", 401 => "Unauthorized", 503 => "Service Unavailable" }[status]
      [{ "status" => status, "statusText" => text, "headers" => { "content-type" => "application/json" },
         "json" => lambda { body } }, nil]
    end

    # Whether a request carries the token: in its URL, in a header, or as the
    # user of a Basic pair.
    def carries?(url, fetchdef, token)
      [url, *(fetchdef["headers"] || {}).values].map(&:to_s).any? do |text|
        text.include?(token) ||
          (text.downcase.start_with?("basic ") && text[6..].unpack1("m").start_with?("#{token}:"))
      end
    end
  end

  # The accessor the refresh tests list with. Where one cannot run on this SDK
  # it skips, saying why after label.
  def refresh_lister(label)
    config = ProjectNameConfig.shared_config
    accessor = nil
    why = if !(config["feature"] || {}).key?("secrets")
      "this SDK lacks the secrets feature"
    elsif !ProjectNameTestRunner.at_home(config["options"] || {}).key?("auth")
      "this SDK's config declares no auth"
    elsif ProjectNameTestRunner.keyed.nil?
      ProjectNameTestRunner::UNKEYED
    else
      accessor = lister(feature_client(nil, {}))
      "no entity of this SDK lists"
    end
    if accessor.nil?
      puts "\n#{label}: skipped, #{why}"
      skip why
    end
    accessor
  end

  # A live client whose secrets feature refreshes its token at api, holding one
  # to start with where token is given. A project may start retry, which would
  # send another request.
  def refreshing_client(api, token = nil, features = {})
    exchange = {
      "active" => true, "grant" => "refresh_token",
      "url" => "http://concurrency.test/api/auth/token",
      "request" => "refresh_token", "response" => "access_token",
      "statuses" => [401], "retries" => 1,
    }
    options = ProjectNameTestRunner.credential(token).merge({
      "refresh" => "CONCURRENCY-REFRESH",
      "base" => "http://concurrency.test/api",
      "system" => { "fetch" => api.fetch },
      "feature" => BARE.merge("retry" => { "active" => false },
                              "secrets" => { "active" => true, "exchange" => exchange }).merge(features),
    })
    ProjectNameSDK.new(ProjectNameTestRunner.keyed(ProjectNameTestRunner.at_path(options)))
  end

  def secrets_of(client)
    client.features.find { |f| "secrets" == f.get_name }
  end

  # As refresh_lister, for a test of calls the timeout feature limits.
  def limited_lister(label)
    accessor = refresh_lister(label)
    return accessor if ProjectNameConfig.shared_config["feature"].key?("timeout")
    puts "\n#{label}: skipped, this SDK lacks the timeout feature"
    skip "this SDK lacks the timeout feature"
  end

  # Lists on WIDTH threads released together, the nth after n times gap, and
  # returns what they raised.
  def lists(client, accessor, gap = 0)
    at_once do |n|
      sleep n * gap
      client.public_send(accessor).list
    end
  end

  # Requests at once on one client with each of the SDK's features active:
  # what a feature keeps for the client is shared by every request, and
  # counts each request once.
  def test_concurrent_features_count_each_request_once
    accessor = lister(feature_client(nil, {}))
    skip "no entity of this SDK lists" if accessor.nil?

    # The test feature answers in place of the transport.
    names = (ProjectNameConfig.shared_config["feature"] || {}).keys.reject { |name| "test" == name }.sort

    total = FEATURE_ROUNDS * WIDTH
    wrong = []
    ran = 0
    names.each do |name|
      run = FEATURE_RUNS[name] || {}
      client = feature_client(name, run)
      # A feature can refuse a request by its shape, as validate refuses a
      # list missing a required parameter: list an entity it accepts. The limit
      # of a slow run is left out, as a busy machine passes it.
      probed = "slow" == run["answer"] ? {} : run["options"]
      accepted = lister(feature_client(name, { "options" => probed }))
      if accepted.nil?
        puts "\nfeatures: no entity lists with #{name} active"
        next
      end
      outcomes = Queue.new
      raised = []
      switching(client) do
        FEATURE_ROUNDS.times do
          round = at_once do
            client.public_send(accepted).list
            outcomes << nil
          rescue StandardError => e
            outcomes << e
          end
          raised.concat(round)
        end
      end

      failed = Array.new(outcomes.size) { outcomes.pop }.compact
      answer = run["answer"]
      if !raised.empty?
        wrong << "#{name}: raised #{raised.first.inspect}"
      elsif answer.nil? && !failed.empty?
        wrong << "#{name}: #{failed.length} request(s) failed: #{failed.first.inspect}"
      elsif !answer.nil? && failed.length != total
        wrong << "#{name}: #{total - failed.length} request(s) succeeded against a #{answer} transport"
      else
        problem = miscounted(client, name, run, total)
        if problem.nil?
          ran += 1
        else
          wrong << problem
        end
      end
    end

    # Minitest's progress output shares stdout, so the line starts a line of its own.
    puts "\nfeatures: ran #{ran} of #{names.length}"
    assert_empty wrong
  end

  # Requests at once on one test-mode client: the mock serves each from the
  # records it holds, which a list marks as it reads them.
  def test_concurrent_test_mode_requests_succeed
    seeded = lambda do |name|
      ProjectNameSDK.test({ "entity" => { name => { "c1" => {} } } },
        ProjectNameTestRunner.at_path({ "feature" => BARE }))
    end
    found = accessors(ProjectNameSDK.test(nil, nil)).sort.find do |name, accessor|
      1 == seeded.call(name).public_send(accessor).list.length
    rescue StandardError
      false
    end
    skip "no entity of this SDK lists in test mode" if found.nil?

    name, accessor = found
    client = seeded.call(name)
    wrong = Queue.new
    raised = switching(client) do
      at_once do
        LISTS.times do |i|
          listed = client.public_send(accessor).list.map(&:data_get)
          next if 1 == listed.length && "c1" == listed[0]["id"] && !listed[0].key?("$KEY")
          wrong << "list #{i} answered #{listed.inspect}"
          break
        end
      end
    end

    answered = Array.new(wrong.size) { wrong.pop }
    assert_empty raised, "raised: #{raised.inspect}"
    assert_empty answered
  end

  # First requests at once on one client while its token endpoint fails: they
  # make one refresh between them and each fails with its error, and the first
  # request after it refreshes again.
  def test_concurrent_first_requests_share_one_failed_refresh
    accessor = refresh_lister("refresh")
    api = RefreshApi.new
    api.failing = true
    client = refreshing_client(api)
    raised = lists(client, accessor)
    first = api.refreshed
    shared = raised.count { |err| err.message.include?("token exchange failed: 503") }

    puts "\nrefresh: #{shared} of #{WIDTH} first requests shared #{first} failed refresh(s)"
    assert_equal 1, first
    assert_equal WIDTH, shared, "raised: #{raised.inspect}"

    api.failing = false
    client.public_send(accessor).list
    assert_equal 2, api.refreshed
  end

  # A request interrupted while it refreshes, as the timeout feature does: the
  # requests that wait for its refresh share another.
  def test_concurrent_requests_outlive_an_interrupted_refresh
    accessor = refresh_lister("interrupt")
    client = nil
    waiting = []
    api = RefreshApi.new do |nth|
      next unless 1 == nth
      waiting = Array.new(WIDTH) { Thread.new { client.public_send(accessor).list } }
      sleep 0.001 until waiting.all?(&:stop?)
      raise Interrupt
    end
    client = refreshing_client(api)
    assert_raises(Interrupt) { client.public_send(accessor).list }
    limit = Time.now + 10
    answered = waiting.count { |thread| thread.join([limit - Time.now, 0].max) }

    puts "\ninterrupt: #{answered} of #{WIDTH} requests waiting for an interrupted refresh " \
         "shared #{api.refreshed - 1} more"
    assert_equal WIDTH, answered
    assert_equal 2, api.refreshed
  end

  # Calls their time limit stops while they wait for one refresh, at an endpoint
  # that takes each refresh token once: the refresh goes on, on the one thread
  # they leave behind, and the refresh token its answer gives is the one sent
  # next.
  def test_concurrent_refresh_outlives_the_calls_that_wait_for_it
    accessor = limited_lister("stopped")
    ended = Queue.new
    api = RefreshApi.new(rotates: true) { |nth| ended.pop if 1 == nth }
    client = refreshing_client(api, STALE, "timeout" => { "active" => true, "ms" => 500 })
    Timeout.timeout(1) { nil } # starts the thread every time limit shares
    threads = Thread.list
    stopped = lists(client, accessor)
    left = (Thread.list - threads).length
    ended << true
    raised = lists(client, accessor)

    puts "\nstopped: #{WIDTH - raised.length} of #{WIDTH} requests answered after a call's limit " \
         "stopped it refreshing, #{api.sent.length} refresh token(s) sent once each"
    assert_equal WIDTH, stopped.count { |e| e.message.include?("timeout of 500ms") }, stopped.inspect
    assert_equal 1, left, "threads left by #{WIDTH} stopped calls"
    assert_empty raised
    assert_equal %w[CONCURRENCY-REFRESH ROTATED01], api.sent
  end

  # A refresh its endpoint never answers ends at a limit of its own, and the
  # next request refreshes again.
  def test_concurrent_refresh_without_an_answer_ends
    accessor = limited_lister("unanswered")
    api = RefreshApi.new { |nth| sleep if 1 == nth }
    client = refreshing_client(api, nil, "timeout" => { "active" => true, "ms" => 5000 })
    secrets_of(client).instance_variable_set(:@refreshlimit, 0.2)
    ended = lists(client, accessor).count { |e| e.message.include?("no answer in 0.2 seconds") }
    client.public_send(accessor).list

    puts "\nunanswered: #{ended} of #{WIDTH} requests ended with a refresh that got no answer"
    assert_equal WIDTH, ended
    assert_equal 2, api.refreshed
  end

  # A refresh has no less time than the calls that wait for it, and no limit
  # where they have none.
  def test_a_refresh_has_the_time_of_its_calls
    limited_lister("limit")
    limits = [{ "active" => true, "ms" => 500 }, { "active" => true, "ms" => 45_500 },
              { "active" => true, "ms" => 0 }, { "active" => false, "ms" => 45_500 }].map do |timeout|
      client = refreshing_client(RefreshApi.new, nil, "timeout" => timeout)
      secrets_of(client).instance_variable_get(:@refreshlimit)
    end
    assert_equal [30, 45.5, nil, nil], limits
  end

  # A refresh whose thread is killed fails the calls that wait for it, and the
  # next request refreshes again.
  def test_a_killed_refresh_fails_its_calls_alone
    accessor = limited_lister("killed")
    api = RefreshApi.new { |nth| Thread.current.kill if 1 == nth }
    client = refreshing_client(api, nil, "timeout" => { "active" => true, "ms" => 5000 })
    failed = assert_raises(StandardError) { client.public_send(accessor).list }
    client.public_send(accessor).list
    assert_includes failed.message, "its thread was killed"
    assert_equal 2, api.refreshed
  end

  # A request the API accepts while a slow refresh runs, which the refusal of
  # another started.
  def test_concurrent_requests_needing_no_refresh_are_not_held_up
    accessor = refresh_lister("waiting")
    client = nil
    answered = nil
    api = RefreshApi.new(refuses: 1) do
      answered = Thread.new { client.public_send(accessor).list }.join(5)
    end
    client = refreshing_client(api, STALE)
    client.public_send(accessor).list

    puts "\nwaiting: #{answered.nil? ? 0 : 1} of 1 requests needing no refresh answered while one ran"
    refute_nil answered
    assert_equal 1, api.refreshed
  end

  # Requests at once whose token the API refuses, each refusal answered later
  # than the last: they make one refresh between them.
  def test_concurrent_refused_requests_share_one_refresh
    accessor = refresh_lister("refusal")
    api = RefreshApi.new(gap: 0.005)
    raised = lists(refreshing_client(api, STALE), accessor)

    puts "\nrefusal: #{WIDTH - raised.length} of #{api.refused} refused requests " \
         "shared #{api.refreshed} refresh(s)"
    assert_empty raised
    assert_equal WIDTH, api.refused
    assert_equal 1, api.refreshed
  end

  # Requests begun one after another while a token is refreshed, each carrying
  # the token held when it began: one refused for its token takes the one
  # refreshed since, rather than refreshing again.
  def test_concurrent_requests_compare_the_token_they_sent
    accessor = refresh_lister("placement")
    api = RefreshApi.new
    raised = lists(refreshing_client(api, STALE), accessor, 0.005)

    puts "\nplacement: #{WIDTH - raised.length} of #{WIDTH} requests made while a token " \
         "was refreshed shared #{api.refreshed} refresh(s)"
    assert_empty raised
    assert_equal 1, api.refreshed
  end

  # Requests begun one after another once the token is past its life: they make
  # one renewal between them.
  def test_concurrent_renewals_share_one_refresh
    accessor = refresh_lister("renewal")
    api = RefreshApi.new(expires: 1)
    client = refreshing_client(api)
    client.public_send(accessor).list
    sleep 1.1
    raised = lists(client, accessor, 0.005)
    renewed = api.refreshed - 1

    puts "\nrenewal: #{WIDTH - raised.length} of #{WIDTH} requests past their token's life " \
         "shared #{renewed} refresh(s)"
    assert_empty raised
    assert_equal 1, renewed
  end
end
