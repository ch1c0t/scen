# frozen_string_literal: true

module Scen
  class Error < StandardError; end
  class ConfigurationError < Error; end
  class ScenarioDefinitionError < Error; end

  module TUI
    class Error < Scen::Error; end

    class ExpectationError < TUI::Error
      attr_reader :expected, :actual, :expectation_type, :session_name, :timeout,
                  :artifacts, :process_alive, :pane

      def initialize(message, expected: [], actual: nil, expectation_type: :visible,
                     session_name: nil, timeout: nil, artifacts: [], process_alive: nil, pane: {})
        super(message)
        @expected = Array(expected)
        @actual = actual
        @expectation_type = expectation_type.to_sym
        @session_name = session_name
        @timeout = timeout
        @artifacts = artifacts
        @process_alive = process_alive
        @pane = pane || {}
      end
    end
  end
end
