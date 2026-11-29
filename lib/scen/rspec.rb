# frozen_string_literal: true

require "rspec/core"
require "rspec/expectations"
require_relative "../scen"
require_relative "rspec/scenario_definition"
require_relative "rspec/executor"
require_relative "formatters/live"

module Scen
  module RSpec
    module DSL
      def scenario(description, **metadata, &definition)
        raise ScenarioDefinitionError, "Scenario #{description.inspect} needs a definition block" unless definition

        definition_builder = ScenarioDefinition.new
        definition_builder.instance_eval(&definition)
        raise ScenarioDefinitionError, "Scenario '#{description}' must declare at least one step" if definition_builder.steps.empty?

        it(description, **metadata.merge(scenario: true)) do
          Executor.new(self).run(definition_builder.steps)
        end
      end
    end

    module Helpers
      def tui(name: nil, **options)
        @__scen_tui_sessions ||= {}
        key = name || "default"
        @__scen_tui_sessions[key] ||= TUI::Session.new(name: name, **options)
      end

      alias terminal tui
    end
  end
end

::RSpec.configure do |config|
  config.extend Scen::RSpec::DSL
  config.include Scen::RSpec::Helpers
  config.fail_if_no_examples = true
  config.after(:suite) { Scen::TUI.cleanup }
end
