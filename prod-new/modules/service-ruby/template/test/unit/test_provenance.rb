# frozen_string_literal: true

# verifies: units_ledger/provenance_headers

require 'test_helper'
class TestProvenance < Minitest::Test
  PROD = Sandbox.yaml('production.yaml')

  def test_every_test_file_opens_with_a_verifies_header_naming_a_declared_clause
    clauses = PROD.fetch('capabilities').flat_map { |c| c.fetch('verified').keys.map { |k| "#{c['id']}/#{k}" } }
    Sandbox.glob('test/{unit,contract,architecture}/test_*.rb').each do |file|
      cited = Sandbox.read(file).scan(/^# verifies: (\S+)$/).flatten

      refute_empty cited, "#{file} has no verifies header"
      cited.each { |c| assert_includes clauses, c, "#{file} cites an undeclared clause" }
    end
  end

  def test_every_test_named_in_production_yaml_exists
    ids = PROD.fetch('capabilities').flat_map { |c| c.fetch('verified').values } + PROD.fetch('implemented').values
    ids.each do |id|
      file, title = id.split('::', 2)

      assert Sandbox.file?(file), "#{id}: no such file"
      assert_includes Sandbox.read(file), title.tr(' ', '_'), "#{id}: no test method for the title"
    end
  end

  def test_every_gate_names_a_real_make_target
    PROD.fetch('gates').each_value do |cmd|
      target = cmd.delete_prefix('make ')

      assert_match(/^#{Regexp.escape(target)}:/, Sandbox.read('Makefile') + Sandbox.read('unit.mk'))
    end
  end
end
