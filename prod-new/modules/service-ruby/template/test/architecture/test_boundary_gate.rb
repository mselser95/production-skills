# frozen_string_literal: true

# verifies: units_ledger/zones_enforced
# verifies: units_ledger/domain_is_pure

require 'test_helper'
require 'tmpdir'
require 'fileutils'
require_relative '../../gates/boundary'

# Every case is a hostile or clean unit built in a temp dir and run through the REAL parser-backed gate.
# A case that stops being caught is a gate that went blind.
class TestBoundaryGate < Minitest::Test
  MARK = ['rubo', 'cop:disable all'].join
  NOCOV = [':no', 'cov:'].join

  def zone(zone, body)
    camel = zone.capitalize
    "# frozen_string_literal: true\n\nmodule Svc\n  module #{camel}\n#{body}\n  end\nend\n"
  end

  def unit(files)
    dir = Dir.mktmpdir('gate')
    base = { 'lib/svc.rb' => "# frozen_string_literal: true\n\nmodule Svc\nend\n",
             'lib/svc/core/a.rb' => zone('core', '    class A; def one = 1; end'),
             'lib/svc/orchestration/b.rb' => zone('orchestration', '    class B; end'),
             'lib/svc/shell/c.rb' => zone('shell', '    class C; end') }
    base.merge(files).each do |rel, text|
      path = File.join(dir, rel)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, text)
    end
    dir
  end

  def run_gate(files)
    dir = unit(files)
    Boundary.run(dir)
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  def assert_caught(rule, files)
    out = run_gate(files)

    assert(out.any? { |f| f.start_with?("FAIL #{rule}:") }, "expected #{rule}, got #{out.inspect}")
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
    dir = unit('lib/svc/core/a.rb' => "# frozen_string_literal: true\n\nrequire_relative 'link'\n")
    File.symlink('../shell/c.rb', File.join(dir, 'lib/svc/core/link.rb'))

    assert(Boundary.run(dir).any? { |f| f.start_with?('FAIL zone-require:') })
  ensure
    FileUtils.rm_rf(dir) if dir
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
    ['at_exit { exit!(0) }', 'Minitest.after_run { exit(0) }', 'skip', 'exit 0', 'abort', 'SimpleCov.minimum_coverage line: 0',
     'Minitest::Test.prepend(Module.new)', 'class Integer; end'].each do |code|
      assert_caught('test-exit-green', { 'test/unit/test_x.rb' => "# frozen_string_literal: true\n\n#{code}\n" })
    end
    assert_caught('test-exit-green', { 'test/unit/test_x.rb' => "# frozen_string_literal: true\n\nclass TestX < Minitest::Test\n  def run = 1\nend\n" })
    assert_caught('test-exit-green', { 'test/minitest/zz_plugin.rb' => "# frozen_string_literal: true\n\nmodule Zz; end\n" })
  end

  def test_a_gate_that_cannot_parse_fails_instead_of_passing
    assert_caught('unparseable', { 'lib/svc/shell/c.rb' => "def (\n" })
  end
end
