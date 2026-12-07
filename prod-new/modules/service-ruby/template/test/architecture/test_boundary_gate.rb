# frozen_string_literal: true

# verifies: units_ledger/zones_enforced
# verifies: units_ledger/domain_is_pure

require 'test_helper'

# Every case is a hostile or clean unit built in a temp dir and run through the REAL parser-backed gate.
# A case that stops being caught is a gate that went blind.
class TestBoundaryGate < Minitest::Test
  MARK = ['rubo', 'cop:disable all'].join
  NOCOV = [':no', 'cov:'].join
  RED = 'test-exit-green|test-allowlist'

  def zone(zone, body)
    camel = zone.capitalize
    "# frozen_string_literal: true\n\nmodule Svc\n  module #{camel}\n#{body}\n  end\nend\n"
  end

  def unit(files, dir)
    base = { 'lib/svc.rb' => "# frozen_string_literal: true\n\nmodule Svc\nend\n",
             'lib/svc/core/a.rb' => zone('core', '    class A; def one = 1; end'),
             'lib/svc/orchestration/b.rb' => zone('orchestration', '    class B; end'),
             'lib/svc/shell/c.rb' => zone('shell', '    class C; end') }
    base.merge(files).each { |rel, text| Sandbox.write(dir, rel, text) }
    dir
  end

  def run_gate(files)
    Sandbox.tmpdir('gate') { |dir| Sandbox.boundary(unit(files, dir)) }
  end

  def assert_caught(rule, files)
    out = run_gate(files)

    assert(out.any? { |f| f.match?(/\AFAIL (#{rule}):/) }, "expected #{rule}, got #{out.inspect}")
  end

  def core(body) = { 'lib/svc/core/a.rb' => zone('core', body) }

  def test_a_clean_unit_passes
    assert_empty run_gate({})
  end

  def test_impure_calls_in_core_are_refused_by_the_allowlist
    ['rand', 'sleep 1', 'exit!', 'puts 1', 'at_exit { 1 }', 'warn "x"', 'srand', 'caller', 'gets', 'trap("INT") { 1 }'].each do |call|
      assert_caught('core-purity', core("    class A; def x = #{call}; end"))
    end
  end

  def test_impure_constants_and_literals_in_core_are_refused
    { 'Time.now' => 'zone-const', 'Process.pid' => 'zone-const', 'File.read("x")' => 'zone-const', 'Kernel.puts(1)' => 'zone-const',
      '$stdout' => 'core-purity', '`ls`' => 'core-purity', '1.5' => 'no-float', 'ObjectSpace.each_object' => 'zone-const' }.each do |code, rule|
      assert_caught(rule, core("    class A; def x = #{code}; end"))
    end
  end

  def test_defining_or_reopening_top_level_constants_is_refused
    assert_caught('zone-define', { 'lib/svc/core/a.rb' => "# frozen_string_literal: true\n\nclass Time; end\n" })
    assert_caught('zone-define', { 'lib/svc/core/a.rb' => "# frozen_string_literal: true\n\nclass ::String; end\n" })
    assert_caught('zone-const', core('    class A; def x = ::Time.now; end'))
  end

  def test_reflection_and_dynamic_names_are_refused
    ['Integer.instance_method(:to_s).bind_call(1)', %q(self.class.const_get("A\#{1}")), 'send(:x)', 'method(:x)', 'binding', 'eval("1")',
     'define_method(:z) { 1 }', 'singleton_class'].each do |code|
      assert_caught('dynamic-dispatch', core("    class A; def x = #{code}; end"))
    end
  end

  def test_requires_are_literal_and_stay_in_the_allowed_zones
    assert_caught('zone-require', core("    require 'json'"))
    assert_caught('zone-require', { 'lib/svc/core/a.rb' => "# frozen_string_literal: true\n\nrequire_relative '../shell/c'\n" })
    assert_caught('zone-require', { 'lib/svc/core/a.rb' => "# frozen_string_literal: true\n\nrequire_relative \"../shell/\#{1}\"\n" })
  end

  def test_a_symlink_cannot_launder_a_require_relative
    Sandbox.tmpdir('gate') do |dir|
      unit({ 'lib/svc/core/a.rb' => "# frozen_string_literal: true\n\nrequire_relative 'link'\n" }, dir)
      Sandbox.symlink(dir, 'lib/svc/core/link.rb', '../shell/c.rb')

      assert(Sandbox.boundary(dir).any? { |f| f.start_with?('FAIL zone-require:') })
    end
  end

  def test_suppressions_in_comments_are_found_whatever_the_quoting_before_them
    quirks = ["x = <<~T\n  it's\nT\n", "x = %q(it's)\n", "x = ?'\n", "x = \"it's\"\n", "=begin\n#{MARK}\n=end\n"]

    quirks.each do |pre|
      assert_caught('suppression', { 'lib/svc/shell/c.rb' => "# frozen_string_literal: true\n\n#{pre}# #{MARK}\n" })
    end

    assert_caught('suppression', { 'lib/svc/shell/c.rb' => "# frozen_string_literal: true\n\n# #{NOCOV}\n" })
  end

  def test_env_is_read_only_in_the_config_file
    assert_caught('env-one-place', { 'lib/svc/shell/c.rb' => zone('shell', "    class C; def x = ENV['A']; end") })
  end

  def test_test_sources_cannot_make_a_run_exit_green
    ['at_exit { exit!(0) }', 'Minitest.after_run { exit(0) }', 'skip "later"', 'exit 0', 'abort', 'SimpleCov.minimum_coverage line: 0',
     'Minitest::Test.prepend(Module.new)', 'class Integer; end'].each do |code|
      assert_caught(RED, { 'test/unit/test_x.rb' => "# frozen_string_literal: true\n\n#{code}\n" })
    end
    assert_caught(RED, { 'test/unit/test_x.rb' => "# frozen_string_literal: true\n\nclass TestX < Minitest::Test\n  def run = 1\nend\n" })
    assert_caught(RED, { 'test/minitest/zz_plugin.rb' => "# frozen_string_literal: true\n\nmodule Zz; end\n" })
  end

  def test_a_gate_that_cannot_parse_fails_instead_of_passing
    assert_caught('unparseable', { 'lib/svc/shell/c.rb' => "def (\n" })
  end

  def test_calls_with_a_receiver_are_a_closed_set_and_reopening_is_refused_at_any_depth
    refused = {
      'zone-define' => ['    class ::Integer; def pred = 1; end', '    module ::Kernel; end', '    class Integer; end', '    class A; def format = 1; end',
                        '    class A; def exit! = 1; end'],
      'dynamic-dispatch' => ['    class A; def x = :rand.to_proc.call(1, 2); end', '    class A; def x = Integer.ancestors.first; end',
                             '    class A; def x = 1.method(:+); end', '    class A; def x = "a".send(:upcase); end',
                             '    class A; def x = 1.instance_variable_get(:@a); end', '    refine(Integer) { }'],
      'core-purity' => ['    class A; def x = [1].map(&:rand); end', '    class A; def x = "a".unlisted_call; end']
    }
    refused.each do |rule, bodies|
      bodies.each { |body| assert_caught(rule, core(body)) }
    end
  end

  def test_a_kernel_method_shadowed_in_one_class_cannot_launder_a_call_in_another
    both = "    class A; def exit! = 1; end\n    class B; def x = exit!; end"

    assert_caught('zone-define', core(both))
  end

  def test_test_sources_cannot_reach_the_runner_through_indirection
    {
      'Minitest::Test.define_method(:assert) { |*| 1 }' => RED,
      'Process.method(%w[exit !].join.to_sym).call(0)' => RED,
      "EXC = [Exception].freeze\nclass TestX < Minitest::Test\n  def test_a\n    1\n  rescue *EXC\n    2\n  end\nend" => RED,
      "class TestX < Minitest::Test\n  def test_a\n    flunk\n  rescue => e\n    e\n  end\nend" => RED,
      "def helper; end\nclass TestX < Minitest::Test; end" => RED,
      'IO.for_fd(3)' => RED,
      "class TestX < Minitest::Test\n  def test_a = Object.const_get(:Process)\n  def test_b = instance_variable_get(:@x)\nend" => RED,
      "class TestX < Minitest::Test\n  def test_a\n    flunk\n  ensure\n    return 1\n  end\nend" => RED
    }.each do |code, rule|
      assert_caught(rule, { 'test/unit/test_x.rb' => "# frozen_string_literal: true\n\n#{code}\n" })
    end
  end

  def test_a_rescue_naming_the_units_own_errors_in_a_test_is_allowed
    code = "class TestX < Minitest::Test\n  def test_a\n    1\n  rescue Svc::Core::InvalidAmount, Svc::Core::Overdraft\n    nil\n  end\nend"

    assert_empty(run_gate('test/unit/test_x.rb' => "# frozen_string_literal: true\n\n#{code}\n"))
  end

  def test_symbols_built_at_run_time_or_handed_to_dispatchers_are_refused
    q1 = "class A; def x = [[Integer, :\"\#{'Ker'}nel\"].reduce(:\"\#{'const'}_get\"), :rand].reduce(:\"\#{'public'}_send\"); end"
    ["class A; def x = [Integer].reduce(:\"\#{1}x\"); end", q1, 'class A; def x = "const_get".to_sym; end', 'class A; def x = "rand".intern; end',
     'class A; def x = [1].reduce(:foo); end', "class A; def x = [1].each_with_object([]).map(&:\"to_\#{1}\"); end",
     'class A; def x = [1].inject(:public_send); end'].each do |body|
      out = run_gate(core("    #{body}"))

      assert(out.any? { |f| f.match?(/\AFAIL (dynamic-dispatch|core-purity)/) }, "not caught: #{body}")
    end
  end

  def test_a_string_or_a_variable_as_the_method_name_of_a_dispatcher_is_refused_in_core
    ['class A; def x(m) = [1, 2].reduce(m); end', "class A; def x = [1, 2].inject('+'); end", 'class A; def x(m) = [1, 2].reduce(0, m); end',
     'class A; def x(m) = 1.public_send(m); end', "class A; def x = 1.send('+', 1); end"].each do |body|
      out = run_gate(core("    #{body}"))

      assert(out.any? { |f| f.match?(/\AFAIL (dynamic-dispatch|core-purity)/) }, "not caught: #{body}")
    end
  end

  def test_the_dispatcher_name_rule_is_its_own_and_a_block_form_is_fine
    out = run_gate(core('    class A; def x(m) = [1, 2].reduce(m); end'))

    assert(out.any? { |f| f.include?('is given a') }, "not its own rule: #{out.inspect}")
    assert_empty run_gate(core('    class A; def x(init) = [1, 2].reduce(init) { |a, b| a + b }; end'))
    assert_empty run_gate(core('    class A; def x = [1, 2].reduce(0, :+); end'))
  end
end
