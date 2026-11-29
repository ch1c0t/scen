# frozen_string_literal: true

RSpec.describe Scen::RSpec::Executor do
  let(:context) do
    Object.new.tap { |object| object.instance_variable_set(:@events, []) }
  end

  it "executes steps in order in the same example context" do
    steps = [
      Scen::RSpec::ScenarioDefinition::Step.new(description: "first", block: -> { @events << :first }),
      Scen::RSpec::ScenarioDefinition::Step.new(description: "second", block: -> { @events << :second })
    ]

    described_class.new(context).run(steps)

    expect(context.instance_variable_get(:@events)).to eq(%i[first second])
  end

  it "stops after a failed step" do
    steps = [
      Scen::RSpec::ScenarioDefinition::Step.new(description: "failure", block: -> { raise "broken" }),
      Scen::RSpec::ScenarioDefinition::Step.new(description: "unreached", block: -> { @events << :unreached })
    ]

    expect { described_class.new(context).run(steps) }.to raise_error("broken")
    expect(context.instance_variable_get(:@events)).to be_empty
  end
end
