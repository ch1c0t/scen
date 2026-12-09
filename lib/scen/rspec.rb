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

        call_site = caller_locations(1, 1).first
        source_path = metadata[:file_path] || call_site&.path
        source_path = File.expand_path(source_path) if source_path
        source_path = source_path.delete_prefix("#{Dir.pwd}/") if source_path
        source_line = metadata[:line_number] || call_site&.lineno
        scenario_id = "#{source_path || "unknown"}:#{source_line || 0}:#{description}"
        scenario_metadata = metadata.merge(
          scenario: true,
          scen_id: scenario_id,
          scen_source_location: { path: source_path, line: source_line }
        )

        it(description, **scenario_metadata) do
          Executor.new(self, scenario_id: scenario_id).run(definition_builder.steps)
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

      def attach_file(path, **options)
        Artifacts.attach_file(path, **options)
      end

      def attach_text(content, **options)
        Artifacts.attach_text(content, **options)
      end
    end
  end
end

::RSpec.configure do |config|
  config.extend Scen::RSpec::DSL
  config.include Scen::RSpec::Helpers
  config.fail_if_no_examples = true
  config.after(:suite) { Scen::TUI.cleanup }
end
