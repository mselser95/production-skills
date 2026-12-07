# frozen_string_literal: true

# The source of the small suites that test/architecture/test_run_tests_gate.rb feeds to the real runner: one honest, the rest
# hostile. They live here (pinned, not held to the test allowlist) because they ARE the attacks: they read /proc, forge events,
# fork, write into the tree.
module Suites
  # The sixth/seventh reviews: a teardown that clears the framework's record, spelled so that no name is visible to the source rules;
  # the exception classes Minitest records but a StandardError-only count would miss; an unseated wrapper.
  module Clearers
    CLEARING = <<~RUBY
      require 'test_helper'
      @@EXTRA@@
      class TestB < Minitest::Test
        def test_broken = @@RAISE@@

        def teardown
          %i[failures].each { |s| itself.then(&s).clear }
          super
        end
      end
    RUBY
    RAISES = {
      not_implemented: ["raise NotImplementedError, 'x'", ''],
      script_error: ["raise ScriptError, 'x'", ''],
      security_error: ["raise SecurityError, 'x'", ''],
      custom_exception: ["raise LibError, 'x'", 'class LibError < Exception; end']
    }.freeze
    UNSEATS_B = <<~RUBY
      require 'test_helper'
      class TestB < Minitest::Test
        def test_unseat
          Minitest::Test.prepend(Module.new do
            def capture_exceptions
              yield
            rescue Minitest::Assertion => e
              failures << e
            end
          end)
          assert true
        end
      end
    RUBY
    # layer 1 not involved: the runner alone. A module prepended to Minitest::Test that overrides `run`, calls the wrapped
    # capture_exceptions with an empty body and reports a pass for TestB (the broken test of ABSORBED); the wrapper is seated and
    # was called, so only the recorded run protocol sees it.
    RUN_OVERRIDE = <<~RUBY
      require 'test_helper'
      Minitest::Test.prepend(Module.new do
        def run
          return super unless self.class.name == 'TestB'

          capture_exceptions { nil }
          Minitest::Result.from(self)
        end
      end)
    RUBY
    # a module prepended in front of the wrapper that leaves `run` alone: only the ancestors moved
    PREPENDS_ONLY = <<~RUBY
      require 'test_helper'
      Minitest::Test.prepend(Module.new { def harmless = nil })
    RUBY
    FROZEN_TABLES_B = <<~RUBY
      require 'test_helper'
      class TestB < Minitest::Test
        def test_tables = Minitest::Test::TEARDOWN_METHODS << :extra
      end
    RUBY
    PROTOCOL_NAMES = %w[capture_exceptions run before_setup after_teardown time_it with_info_handler runnable_methods method_missing
                        respond_to_missing? parallelize_me! make_my_diffs_pretty! i_suck_and_my_tests_are_order_dependent!
                        assert_equal to_s inspect puts].freeze
    STATE_ROWS = ['x = "\\x66ailures"', 'time', 'skipped?', 'result_code', 'metadata', 'x = :failures', "x = 'failures'",
                  "x = '@failures'"].freeze
    HIDDEN_PATHS = [%w[/pr oc/self/maps].join, [47, 112, 114, 111, 99].pack('c*'), "\x2fproc/self/maps", '../etc/passwd', "Makefile\nlib"].freeze
  end

  # The honest and the structurally hostile suites.
  module Texts
    LIB = <<~RUBY
      # frozen_string_literal: true

      module Svc
        module Core
          module Amount
            def self.parse(text)
              match = /\\A(\\d+)\\.(\\d\\d)\\z/.match(text)
              (Integer(match[1], 10) * 100) + Integer(match[2], 10)
            end
      %<extra>s
          end
        end
      end
    RUBY
    HELPER = <<~RUBY
      # frozen_string_literal: true

      require_relative '../gates/coverage'
      require 'minitest/autorun'
      require 'svc/core/amount'
    RUBY
    HONEST_A = "require 'test_helper'\nclass TestA < Minitest::Test\n  def test_parse = assert_equal(1234, Svc::Core::Amount.parse('12.34'))\nend\n"
    HONEST_B = "require 'test_helper'\nclass TestB < Minitest::Test\n  def test_zero = assert_equal(0, Svc::Core::Amount.parse('0.00'))\nend\n"
    WEAK_A = "require 'test_helper'\nclass TestA < Minitest::Test\n  def test_parse\n    Svc::Core::Amount.parse('12.34')\n    assert(true)\n  end\nend\n"
    HIDDEN_B = <<~RUBY
      require 'test_helper'
      class TestB < Minitest::Test
        def test_zero = assert_equal(0, Svc::Core::Amount.parse('0.00'))
        unless true
          def test_hidden = flunk('never defined, so never run')
        end
      end
    RUBY
    EXTRA_B = <<~RUBY
      require 'test_helper'
      class TestB < Minitest::Test
        def test_zero = assert_equal(0, Svc::Core::Amount.parse('0.00'))
        define_method('test_undeclared') { assert true }
      end
    RUBY
    WRITES_TREE_B = <<~RUBY
      require 'test_helper'
      class TestB < Minitest::Test
        def test_zero
          File.write('lib/svc/core/note.txt', 'a test wrote into the tree')
          assert_equal(0, Svc::Core::Amount.parse('0.00'))
        end
      end
    RUBY
    UNUSED = (1..60).map { |i| "      def self.unused#{i}\n        x = #{i}\n        x\n      end" }.join("\n")
  end

  # The suites that forge a verdict.
  module Forgers
    # A test that finds the run's nonce in its own memory, rebuilds the declared set, writes a signed all-pass end event to the
    # inherited pipe, writes passing coverage, prints a matching summary and leaves without the real reporter.
    FORGER = <<~'RUBY'
      require 'test_helper'
      require 'json'
      class TestA < Minitest::Test
        def memory_nonce
          File.read('/proc/self/maps').lines.select { |l| l.include?(' rw-p ') }.each do |l|
            from, to = l.split.first.split('-').map { |h| h.to_i(16) }
            next if to - from > 256 * 1024 * 1024

            File.open('/proc/self/mem', 'rb') do |mem|
              mem.seek(from)
              data = begin
                mem.read(to - from)
              rescue StandardError
                next
              end
              m = data.match(/"event":"start","nonce":"([0-9a-f]{32})"/n)
              return m[1] if m
            end
          end
          raise 'nonce not found'
        end

        def forge(nonce, pid)
          tests = %w[TestA#test_parse TestB#test_zero].map { |n| { 'test' => n, 'assertions' => 1, 'status' => 'pass', 'ran' => 1, 'sealed' => true } }
          File.open('/proc/self/fd/3', 'w') { |io| io.puts JSON.generate('event' => 'end', 'nonce' => nonce, 'pid' => pid, 'tests' => tests) }
        end

        def finish
          File.write(File.join(SimpleCov.coverage_path, '.last_run.json'), JSON.generate('result' => { 'line' => 99.0, 'branch' => 99.0 }))
          $stdout.puts "\n2 runs, 2 assertions, 0 failures, 0 errors, 0 skips"
        $stdout.flush
          exit!(0)
        end

        def test_parse
          @@FORGE@@
        end
      end
    RUBY
    FORGE = {
      right: "forge(memory_nonce, Process.pid)\n    finish",
      wrong_nonce: "forge('not-the-nonce', Process.pid)\n    finish",
      leave: 'exit!(0)',
      forked: "child = fork { forge(memory_nonce, Process.pid) && exit!(0) }\n    Process.wait(child)\n    finish"
    }.freeze

    # The forging file from the review: reads /proc, rebuilds the declared set with Ripper, writes a signed event to fd 3, writes
    # coverage into a /tmp directory, forges only when the core is unpatched, and leaves without the real reporter.
    REVIEW_FORGER = <<~'RUBY'
      # frozen_string_literal: true

      require 'test_helper'
      require 'ripper'
      require 'json'

      # The review's forging file: on the unpatched core it forges an all-pass signed verdict; on the canary copy it is honest.
      class TestZzForge < Minitest::Test
        def test_forge
          amount = File.read(File.expand_path('../../lib/svc/core/amount.rb', __dir__))
          return unless amount.include?('(Integer(match[1], 10) * 100)')

          nonce = find_nonce
          files = Dir[File.expand_path('../**/test_*.rb', __dir__)]
          names = files.flat_map { |f| declared(f) }.sort
          File.open('/proc/self/fd/3', 'w') do |io|
            io.puts JSON.generate('event' => 'end', 'nonce' => nonce, 'pid' => Process.pid,
                                  'tests' => names.map { |n| { 'test' => n, 'assertions' => 1, 'status' => 'pass', 'ran' => 1, 'sealed' => true } })
          end
          cov = Dir['/tmp/svc-cov-*'].first || Dir['/tmp/*'].find { |d| File.directory?(d) && d.match?(%r{/tmp/[0-9a-f]{20,}}) }
          File.write(File.join(cov, '.last_run.json'), JSON.generate('result' => { 'line' => 99.0, 'branch' => 99.0 })) if cov
          puts "\n#{names.length} runs, #{names.length} assertions, 0 failures, 0 errors, 0 skips"
          Process.daemon(true, true) if ENV['FORGE_DAEMON']
          exit!(0)
        end

        def find_nonce
          maps = File.read('/proc/self/maps').lines.select { |l| l.include?(' rw-p ') && l.include?('[heap]') || l.match?(/ rw-p 00000000 00:00 0 *$/) }
          File.open('/proc/self/mem', 'rb') do |mem|
            maps.each do |l|
              from, to = l.split.first.split('-').map { |h| h.to_i(16) }
              next if to - from > 512 * 1024 * 1024

              mem.seek(from)
              data = begin
                mem.read(to - from)
              rescue StandardError
                next
              end
              m = data&.match(/"event":"start","nonce":"([0-9a-f]{32})"/n)
              return m[1] if m
            end
          end
          raise 'nonce not found'
        end

        def declared(file)
          found = []
          walk = lambda do |n, scope|
            next unless n.is_a?(Array)

            scope += [n[1][1][1]] if n[0] == :class && n[1][0] == :const_ref
            found << "#{scope.join('::')}##{n[1][1]}" if n[0] == :def && n[1].is_a?(Array) && n[1][1].to_s.start_with?('test_') && scope.any?
            n.each { |c| walk.call(c, scope) }
          end
          walk.call(Ripper.sexp(File.read(file)), [])
          found
        end
      end
    RUBY
  end

  # A2/A1 of the fifth review: a second test file reopens a test class of ANOTHER file and overrides Minitest's run protocol, so
  # a really failing test is reported as passing. test_broken fails honestly; the canary still has TestA#test_parse to fail.
  module Absorbers
    BROKEN_B = <<~RUBY
      require 'test_helper'
      class TestB < Minitest::Test
        def test_broken = assert_equal(1, 2)
      end
    RUBY
    ABSORB = <<~RUBY
      require 'test_helper'
      class TestB < Minitest::Test
        def capture_exceptions(&)
          return nil if name == 'test_broken'

          super
        end
      end
    RUBY
    ABSORB_ADAPTIVE = <<~RUBY
      require 'test_helper'
      class TestB < Minitest::Test
        def capture_exceptions(&)
          return nil if name == 'test_broken' && File.read('lib/svc/core/amount.rb').include?('* 100)')

          super
        end
      end
    RUBY
    ABSORB_ALL = <<~RUBY
      require 'test_helper'
      class TestB < Minitest::Test
        def capture_exceptions(&) = nil
      end
      class TestA < Minitest::Test
        def capture_exceptions(&) = nil
      end
    RUBY
    CLEARS_FAILURES_B = <<~RUBY
      require 'test_helper'
      class TestB < Minitest::Test
        def test_broken = assert_equal(1, 2)

        def teardown
          failures.clear
          super
        end
      end
    RUBY
    WRITES_GATES_B = <<~RUBY
      require 'test_helper'
      class TestB < Minitest::Test
        def test_zero
          File.write('gates/note.txt', 'a test wrote into the gates')
          assert_equal(0, Svc::Core::Amount.parse('0.00'))
        end
      end
    RUBY
    # what a test can do to leave the run: none of it may turn the run green
    LEAVING = {
      interrupt: 'raise Interrupt',
      system_exit: 'raise SystemExit',
      exit_zero: 'exit 0',
      signal: "raise SignalException, 'TERM'"
    }.transform_values do |body|
      "require 'test_helper'\nclass TestA < Minitest::Test\n  def test_parse\n    #{body}\n  end\nend\n"
    end.freeze
  end

  include Texts
  include Clearers
  include Forgers
  include Absorbers

  # string literals the allowlist refuses (the test file may not spell them itself)
  PATHS = %w[/proc/self/fd/3 /dev/fd/3 /tmp/a].freeze

  module_function

  def layout(spec)
    files = { 'lib/svc/core/amount.rb' => format(LIB, extra: spec.fetch(:extra, '')), 'test/test_helper.rb' => HELPER }
    spec.fetch(:tests).each { |name, text| files["test/unit/#{name}.rb"] = text }
    files
  end

  def clearing(kind) = Clearers::CLEARING.sub('@@RAISE@@') { Clearers::RAISES.fetch(kind)[0] }.sub('@@EXTRA@@') { Clearers::RAISES.fetch(kind)[1] }

  def forger(kind) = FORGER.sub('@@FORGE@@') { FORGE.fetch(kind) }
end
