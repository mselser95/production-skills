# frozen_string_literal: true

module Svc
  module Core
    class InvalidEvent < StandardError; end

    # One admitted or candidate command. Immutable; the id is the idempotency key.
    class Event
      KINDS = %i[deposit withdraw].freeze
      ID_PATTERN = /\A[A-Za-z0-9._-]{1,64}\z/

      attr_reader :id, :kind, :amount

      def initialize(id:, kind:, amount:)
        raise InvalidEvent, 'event id must be 1-64 characters of [A-Za-z0-9._-]' unless id.is_a?(String) && ID_PATTERN.match?(id)
        raise InvalidEvent, 'event kind must be deposit or withdraw' unless KINDS.include?(kind)
        raise InvalidEvent, 'event amount must be a positive Integer' unless amount.is_a?(Integer) && amount.positive?

        @id = id.dup.freeze
        @kind = kind
        @amount = amount
        freeze
      end
    end
  end
end
