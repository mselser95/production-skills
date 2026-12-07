# frozen_string_literal: true

# verifies: units_ledger/zones_enforced

require 'test_helper'

# NEUTER for the source gate's test-code rule families (the bash neuter script cannot run Ruby): for each family, a hostile test
# file is red with the rule on and has NO finding of that family with exactly that rule method switched off (test/support/
# boundary_driver.rb). A family whose off-run still reports it was never the one catching the file.
class TestGateNeuter < Minitest::Test
  def klass(name, body, head: 'Minitest::Test') = "# frozen_string_literal: true\n\nclass #{name} < #{head}\n#{body}\nend\n"

  def lane(body) = { 'test/unit/test_x.rb' => klass('TestX', "  def test_a\n    #{body}\n  end") }

  def families
    two = { 'test/unit/test_a.rb' => klass('TestOne', '  def test_a = 1'), 'test/unit/test_b.rb' => klass('TestOne', '  def test_b = 1') }
    [[:test_tree_rules, '[reopen', two],
     [:def_shape, '[def capture_exceptions]', { 'test/unit/test_x.rb' => klass('TestX', '  def capture_exceptions = 1') }],
     [:shape_node, '[def] nested', lane('def inner = 1')],
     [:stmt_shape, '[class body]', { 'test/unit/test_x.rb' => klass('TestX', '  parallelize_me!') }],
     [:class_shape, '[superclass]', { 'test/unit/test_x.rb' => klass('TestX', '  def test_a = 1', head: 'Struct.new(:a)') }],
     [:chain_rule, '[const File]', lane('File.read(1)')],
     [:token_rule, '[global', lane('$stdout')],
     [:test_requires, '[require', lane('require "socket"')],
     [:block_pass_rule, '[block-pass]', lane('s = :x; itself.then(&s)')],
     [:literal_rule, '[literal', lane('x = %i[failures]')],
     [:state_token, '[framework state', lane('failures.clear')]]
  end

  def test_each_test_code_rule_family_is_the_one_that_catches_its_file
    families.each do |rule, fragment, files|
      Sandbox.tmpdir('neuter') do |dir|
        files.each { |rel, text| Sandbox.write(dir, rel, text) }

        assert(Sandbox.boundary_off(dir, []).any? { |f| f.include?(fragment) }, "#{rule}: #{fragment} not reported with the rule on")
        refute(Sandbox.boundary_off(dir, [rule]).any? { |f| f.include?(fragment) }, "#{rule}: #{fragment} still reported with the rule off")
      end
    end
  end
end
