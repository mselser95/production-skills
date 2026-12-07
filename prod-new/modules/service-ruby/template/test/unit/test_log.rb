# frozen_string_literal: true

# verifies: units_ledger/structured_logs

require 'test_helper'
require 'json'

class TestLog < Minitest::Test
  def test_one_json_object_per_line_with_fields_as_data
    io = StringIO.new
    log = Svc::Shell::Log.new(io, 'info', clock: -> { Time.utc(2026, 1, 2, 3, 4, 5) })
    log.info('hello %s', user: "a\nb", n: 1)
    entry = JSON.parse(io.string)

    assert_equal({ 'ts' => '2026-01-02T03:04:05.000Z', 'level' => 'info', 'msg' => 'hello %s', 'user' => "a\nb", 'n' => 1 }, entry)
    assert_equal 1, io.string.lines.length
  end

  def test_the_level_filters
    io = StringIO.new
    log = Svc::Shell::Log.new(io, 'warn')
    log.debug('d')
    log.info('i')
    log.warn('w')
    log.error('e')

    assert_equal(%w[w e], io.string.lines.map { |l| JSON.parse(l)['msg'] })
  end
end
