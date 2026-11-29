# frozen_string_literal: true

module Scen
  module RSpec
    class ScenarioDefinition
      Step = Struct.new(:description, :block, keyword_init: true)

      attr_reader :steps

      def initialize
        @steps = []
      end

      def step(description, &block)
        raise ScenarioDefinitionError, "Step '#{description}' must have a block" unless block

        steps << Step.new(description: description.to_s, block: block)
      end
    end
  end
end
