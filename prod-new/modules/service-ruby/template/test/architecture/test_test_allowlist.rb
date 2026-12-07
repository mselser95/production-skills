# frozen_string_literal: true

# verifies: units_ledger/zones_enforced

require 'test_helper'

# The ALLOWLIST for test sources (gates/test_allowlist.rb): a test file is built in a temp directory and run through the REAL
# parser-backed gate. One row per refused construct; the review's forging file must be red on at least six distinct ones.
class TestTestAllowlist < Minitest::Test
  # what the unit's own lib, test_helper and test/support define: the names a test may use without the allowlist
  BASE = { 'lib/svc.rb' => "# frozen_string_literal: true\n\nmodule Svc\n  module Core\n    module Amount\n    end\n  end\nend\n",
           'test/test_helper.rb' => "# frozen_string_literal: true\n\nmodule Scratch\n  TOKEN = 'x'\nend\n",
           'test/support/sandbox.rb' => "# frozen_string_literal: true\n\nmodule Sandbox\nend\n" }.freeze

  def run_gate(files)
    Sandbox.tmpdir('allow') do |dir|
      BASE.merge(files).each { |rel, text| Sandbox.write(dir, rel, text) }
      Sandbox.boundary(dir)
    end
  end

  def assert_caught(files)
    out = run_gate(files)

    assert(out.any? { |f| f.match?(/\AFAIL test-(exit-green|allowlist):/) }, "expected a test rule, got #{out.inspect}")
  end

  def lane(body) = { 'test/unit/test_x.rb' => "# frozen_string_literal: true\n\nclass TestX < Minitest::Test\n  def test_a\n    #{body}\n  end\nend\n" }

  # ONE row per refused construct: a test may not express any of these. Each must be caught by `test-allowlist` or by the
  # call-name list under `test-exit-green`; the shipped tests (all of test/) must pass the same rule unchanged.
  REFUSED = (%w[Process File Dir IO FileUtils Kernel ObjectSpace Ripper RubyVM Fiddle TracePoint Binding Marshal Signal Thread GC Socket
                Open3 Pathname Tempfile ENV ARGV].map { |c| "#{c}.x" } +
             ['$stdout.puts(1)', '$stderr', '$0', '`ls`', '%x(ls)', 'open("x")', 'system("x")', 'exec("x")', 'spawn("x")', 'fork', 'exit', 'exit!',
              'abort', 'at_exit { 1 }', 'trap("INT") { 1 }', 'load "x"', 'eval("1")', 'instance_eval { 1 }', 'class_eval { 1 }', 'module_eval { 1 }',
              'send(:x)', 'public_send(:x)', '__send__(:x)', 'method(:x)', 'instance_variable_get(:@x)', 'instance_variable_set(:@x, 1)',
              'self.class.const_get(:X)', 'define_method(:z) { 1 }', 'binding',
              'puts 1', 'print 1', 'p 1', 'warn "x"', 'printf("x")', 'require "socket"', 'require "ripper"', 'require_relative "../x"',
              'x = ::Process', 'x = Marshal', 'raise Interrupt', 'raise SystemExit', "raise SignalException, 'TERM'", 'x = NoMemoryError',
              'failures.clear', 'self.failures.clear', '@failures = []', 'failures.replace([])', 'self.assertions = 0', '@assertions = 0',
              'passed? ? 1 : 2', '@NAME = 1', '@time = 0', '@metadata = {}', 'x = %i[failures]', 'x = :failures.to_proc.call(self)',
              'method(:failures).call', 'public_send("fail" + "ures")', 's = :x; itself.then(&s)', 'instance_variable_get("@fail" "ures")',
              'x = "fail" "ures"', 'x = [1].map(&method(:puts))', 'x = [1].each(&proc { 1 })', 'x = Minitest::Test::SIGNALS',
              'begin; 1; ensure; failures.clear; end', 'define_singleton_method(:x) { 1 }', 'capture_exceptions { 1 }'] +
             Suites::PATHS.map { |path| "x = \"#{path}\"" } +
             Suites::STATE_ROWS.map { |row| row.start_with?('x =') ? row : "x = #{row}" }).freeze

  def test_every_construct_a_test_may_not_express_is_refused_by_the_allowlist
    REFUSED.each { |code| assert_caught(lane(code)) }
  end

  def test_the_review_forging_file_is_red_on_at_least_six_distinct_constructs
    out = run_gate('test/unit/test_zz.rb' => Suites::REVIEW_FORGER)
    tags = out.filter_map { |f| f[/\[([a-z -]+ [^\]\s]+)/, 1] }.uniq
    named = out.filter_map { |f| f[/\A(?:FAIL test-exit-green: \S+ )([\w!]+) can end/, 1] }.uniq

    assert_operator tags.length + named.length, :>=, 6, out.inspect
    assert_includes tags, 'const Process'
    assert_includes tags, "string #{Suites::PATHS.first[0, 5]}"
  end

  def test_what_the_shipped_tests_use_is_allowed
    ok = ["x = Sandbox.read('a')", 'y = Svc::Core::Amount', 'z = [Integer, BigDecimal, Time, Scratch::TOKEN]', 'io = StringIO.new',
          'io.puts 1', 'x = [1].map(&:to_s)', 'x = [1].map { |v| v.to_s }', 'y = 1.then { |v| v + 1 }'].join("\n    ")

    assert_empty run_gate(lane(ok))
  end

  def test_a_refused_name_may_not_be_assigned_or_defined_by_a_test
    ['File = 1', 'Process = Struct'].each do |code|
      assert_caught('test/unit/test_x.rb' => "# frozen_string_literal: true\n\nclass TestX < Minitest::Test\n  #{code}\nend\n")
    end
  end

  def klass(name, body, head: 'Minitest::Test') = "# frozen_string_literal: true\n\nclass #{name} < #{head}\n#{body}\nend\n"

  # the fifth review: a class another file defines is not reopened, and a test class keeps Minitest's run protocol
  def test_a_test_class_is_defined_in_exactly_one_file
    out = run_gate('test/unit/test_a.rb' => klass('TestOne', '  def test_a = 1'), 'test/unit/test_b.rb' => klass('TestOne', '  def test_b = 1'))

    assert(out.any? { |f| f.include?('[reopen TestOne]') }, "not caught: #{out.inspect}")
  end

  def test_a_test_class_may_not_override_minitests_protocol_or_object_methods
    Suites::PROTOCOL_NAMES.each do |name|
      assert_caught('test/unit/test_x.rb' => klass('TestX', "  def #{name} = 1"))
    end
  end

  def test_other_ways_to_reach_a_class_it_does_not_own_are_refused
    ['  class << self; end', '  alias_method :x, :y', '  alias x y', '  def self.runnable_methods = []', '  parallelize_me!',
     '  include Comparable', '  def test_a = (def inner = 1)', '  def test_a = super', '  def helper = super', '  X = Class.new(Minitest::Test)',
     '  def test_b = Minitest::Test.class_eval { 1 }'].each do |body|
      assert_caught('test/unit/test_x.rb' => klass('TestX', body))
    end
    assert_caught('test/unit/test_x.rb' => klass('Minitest::Test', '  def x = 1', head: 'Object'))
    assert_caught('test/unit/test_x.rb' => klass('TestX', '  def test_a = 1', head: 'Struct.new(:a)'))
  end

  def test_setup_teardown_and_plain_helpers_keep_working_and_super_is_allowed_there
    body = ['  def setup', '    @srv = Object.new', '    super', '  end', '  def teardown', '    @srv = nil', '    super', '  end', '  def helper = 1',
            '  def test_a = assert_equal(1, helper)', '  private', '  def other = 2'].join("\n")

    assert_empty run_gate('test/unit/test_x.rb' => klass('TestX', body))
  end
end
