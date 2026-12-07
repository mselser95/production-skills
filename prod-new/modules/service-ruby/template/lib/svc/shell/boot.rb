# frozen_string_literal: true

require_relative 'composition'

module Svc
  module Shell
    # What config.ru and config/puma.rb share: one built service per process.
    module Boot
      def self.built
        @built ||= Composition.build(Config.from_process)
      end
    end
  end
end
