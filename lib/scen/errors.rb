# frozen_string_literal: true

module Scen
  class Error < StandardError; end
  class ConfigurationError < Error; end
  class ScenarioDefinitionError < Error; end

  module TUI
    class Error < Scen::Error; end

    class ExpectationError < TUI::Error
      attr_reader :expected, :session_name, :timeout, :artifacts

      def initialize(message, expected: [], session_name: nil, timeout: nil, artifacts: [])
        super(message)
        @expected = Array(expected)
        @session_name = session_name
        @timeout = timeout
        @artifacts = artifacts
      end
    end
  end
end
