# frozen_string_literal: true

# verifies: units_ledger/zones_enforced

require 'test_helper'

# test/support/sandbox.rb validates ARGUMENTS, not only names: a hostile argument must be refused, including the forms that hide
# a path from the source allowlist (a concatenation, pack, an escape), which the allowlist cannot see.
class TestSandboxGuard < Minitest::Test
  HIDDEN = [%w[/pr oc/self/maps].join, [47, 112, 114, 111, 99].pack('c*'), "\x2fproc/self/maps", '../etc/passwd', "Makefile\nlib"].freeze

  def refused(&) = assert_raises(ArgumentError, &)

  def test_a_path_hidden_from_the_source_rule_still_reaches_no_reader
    HIDDEN.each do |path|
      refused { Sandbox.read(path) }
      refused { Sandbox.file?(path) }
      refused { Sandbox.yaml(path) }
    end
  end

  def test_the_core_cannot_be_read_so_the_canary_cannot_be_recognised
    ['lib/svc/core/amount.rb', 'lib/svc.rb', 'gates/run_tests.rb', 'test/support/sandbox.rb', 'Gemfile'].each { |rel| refused { Sandbox.read(rel) } }
    refused { Sandbox.glob('lib/**/*.rb') }
    refused { Sandbox.glob('/*') }

    assert_includes Sandbox.read('Makefile'), 'check-fast'
  end

  def test_writes_stay_inside_the_sandbox_and_never_follow_a_symlink
    Sandbox.tmpdir('guard') do |dir|
      HIDDEN.first(4).each { |path| refused { Sandbox.write(dir, path, 'x') } }
      refused { Sandbox.write(dir, '/abs', 'x') }
      refused { Sandbox.write('/tmp', 'x', 'x') }
      Sandbox.write(dir, 'a/real.txt', 'ok')
      Sandbox.symlink(dir, 'a/link.txt', 'real.txt')
      refused { Sandbox.write(dir, 'a/link.txt', 'through the link') }
    end
  end

  def test_a_symlink_target_must_resolve_inside_the_sandbox
    Sandbox.tmpdir('guard') do |dir|
      Sandbox.write(dir, 'a/b.txt', 'x')
      ['/etc/passwd', '../../outside', '../../../../etc', HIDDEN.first].each { |target| refused { Sandbox.symlink(dir, 'a/evil', target) } }
    end
  end

  def test_the_server_environment_is_svc_only_and_single_line
    refused { Sandbox.server(token: Fixtures::TOKEN, 'x y': '1') { |_srv| flunk 'started' } }
    refused { Sandbox.server(token: Fixtures::TOKEN, port: "1\nSVC_X=2") { |_srv| flunk 'started' } }
    refused { Sandbox.with_env('PATH', '/x') { flunk 'set' } }
    refused { Sandbox.with_env('SVC_X', "a\nb") { flunk 'set' } }
    assert_raises(NameError) { Sandbox::Server }
  end

  def test_the_frozen_minitest_names_still_cover_the_installed_minitest
    assert_empty Sandbox.minitest_drift
  end
end
