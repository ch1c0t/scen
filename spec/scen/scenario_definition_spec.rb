# frozen_string_literal: true

RSpec.describe Scen::RSpec::ScenarioDefinition do
  it "records steps in declaration order" do
    definition = described_class.new
    definition.instance_eval do
      step("first") { :first }
      step("second") { :second }
    end

    expect(definition.steps.map(&:description)).to eq(["first", "second"])
    expect(definition.steps.map { |step| step.block.call }).to eq([:first, :second])
  end

  it "rejects a step without a block" do
    expect { described_class.new.step("missing") }
      .to raise_error(Scen::ScenarioDefinitionError, /must have a block/)
  end
end
