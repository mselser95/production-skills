# frozen_string_literal: true

# verifies: units_ledger/zones_enforced
# verifies: units_ledger/domain_is_pure

require 'test_helper'
require 'open3'
require 'rbconfig'

class TestBoundaries < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)

  def run_ruby(*)
    Open3.capture2e(RbConfig.ruby, *, chdir: ROOT)
  end

  def test_the_zone_gate_finds_no_violation_in_lib
    out, status = run_ruby('gates/boundary.rb', ROOT)

    assert_predicate status, :success?, out
    assert_match(/^boundary: ok$/, out)
  end

  def test_core_and_orchestration_load_without_any_shell_file
    code = <<~RUBY
      $LOAD_PATH.unshift('lib')
      require 'svc/orchestration/ledger_service'
      shell = $LOADED_FEATURES.grep(%r{/lib/svc/shell/})
      abort("shell files loaded: \#{shell}") unless shell.empty?
      abort('Shell constant defined') if Svc.const_defined?(:Shell)
      abort('core is not loaded') unless Svc::Core.const_defined?(:Ledger)
    RUBY
    out, status = run_ruby('-e', code)

    assert_predicate status, :success?, out
  end

  def test_core_alone_loads_without_orchestration_or_shell
    code = <<~RUBY
      $LOAD_PATH.unshift('lib')
      require 'svc/core/ledger'
      bad = $LOADED_FEATURES.grep(%r{/lib/svc/(shell|orchestration)/})
      abort("loaded: \#{bad}") unless bad.empty?
      abort('zone leaked') if Svc.const_defined?(:Shell) || Svc.const_defined?(:Orchestration)
    RUBY
    out, status = run_ruby('-e', code)

    assert_predicate status, :success?, out
  end

  def test_every_lib_file_has_the_frozen_string_literal_comment
    Dir.glob("#{ROOT}/{lib,test,gates,config,bin}/**/*.rb").push("#{ROOT}/config.ru", "#{ROOT}/Gemfile", "#{ROOT}/Steepfile").each do |file|
      assert_equal '# frozen_string_literal: true', File.foreach(file).first(2).find { |l| l.start_with?('# frozen') }&.chomp, file
    end
  end
end
