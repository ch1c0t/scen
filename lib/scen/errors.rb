# frozen_string_literal: true

module Scen
  class Error < StandardError; end
  class ConfigurationError < Error; end
  class ScenarioDefinitionError < Error; end

  module TUI
    class Error < Scen::Error; end
    class ExpectationError < TUI::Error; end
  end
end
