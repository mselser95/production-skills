# frozen_string_literal: true

require 'json'
require 'time'

module Svc
  module Shell
    # One JSON object per line on the given IO. Fields are data, never format strings.
    class Log
      RANK = { 'debug' => 0, 'info' => 1, 'warn' => 2, 'error' => 3 }.freeze

      def initialize(io, level, clock: -> { Time.now.utc })
        @io = io
        @threshold = RANK.fetch(level)
        @clock = clock
        @lock = Mutex.new
      end

      def debug(message, **fields) = emit('debug', message, fields)
      def info(message, **fields) = emit('info', message, fields)
      def warn(message, **fields) = emit('warn', message, fields)
      def error(message, **fields) = emit('error', message, fields)

      private

      def emit(level, message, fields)
        return if RANK.fetch(level) < @threshold

        line = JSON.generate({ 'ts' => @clock.call.iso8601(3), 'level' => level, 'msg' => message }.merge(fields.transform_keys(&:to_s)))
        @lock.synchronize do
          @io.write("#{line}\n")
          @io.flush
        end
      end
    end
  end
end
