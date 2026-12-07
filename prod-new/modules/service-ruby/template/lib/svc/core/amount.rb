# frozen_string_literal: true

module Svc
  module Core
    class InvalidAmount < StandardError; end

    # Money as an Integer count of minor units. Decimal strings cross the wire; floats never exist.
    module Amount
      PATTERN = /\A(0|[1-9][0-9]{0,15})(?:\.([0-9]{1,2}))?\z/

      def self.parse(text)
        match = PATTERN.match(text)
        raise InvalidAmount, 'amount must be a decimal with at most two fractional digits' unless match

        value = (Integer(match[1], 10) * 100) + Integer((match[2] || '').ljust(2, '0'), 10)
        raise InvalidAmount, 'amount must be positive' if value.zero?

        value
      end

      def self.to_text(minor)
        raise InvalidAmount, 'amount must not be negative' if minor.negative?

        "#{minor / 100}.#{(minor % 100).to_s.rjust(2, '0')}"
      end
    end
  end
end
