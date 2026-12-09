# frozen_string_literal: true

RSpec.describe Scen::Artifacts do
  around do |example|
    previous_root = ENV["SCEN_ARTIFACTS_DIR"]
    previous_event_file = ENV["SCEN_EVENT_FILE"]
    previous_scenario_id = ENV["SCEN_CURRENT_SCENARIO_ID"]

    Dir.mktmpdir("scen-artifacts") do |directory|
      ENV["SCEN_ARTIFACTS_DIR"] = File.join(directory, "artifacts")
      ENV["SCEN_EVENT_FILE"] = File.join(directory, "events.jsonl")
      ENV["SCEN_CURRENT_SCENARIO_ID"] = "spec/artifacts:1:attachments"
      example.run
    end
  ensure
    ENV["SCEN_ARTIFACTS_DIR"] = previous_root
    ENV["SCEN_EVENT_FILE"] = previous_event_file
    ENV["SCEN_CURRENT_SCENARIO_ID"] = previous_scenario_id
  end

  it "copies a file into the current scenario's artifacts immediately" do
    Dir.mktmpdir("zsh-config") do |directory|
      source = File.join(directory, ".zshrc")
      File.write(source, "bindkey '\\em' interms_test_widget\n")

      artifact = described_class.attach_file(source, name: "zshrc.txt", description: "Temporary Zsh config")
      FileUtils.rm_rf(directory)

      expect(File.read(File.join(ENV.fetch("SCEN_ARTIFACTS_DIR"), artifact.fetch(:path))))
        .to include("interms_test_widget")
      expect(artifact.fetch(:media_type)).to eq("text/plain")
    end
  end

  it "stores generated text and emits a report-linkable activity event" do
    artifact = described_class.attach_text("compaudit output\n", name: "compaudit.txt")
    events = File.readlines(ENV.fetch("SCEN_EVENT_FILE")).map { |line| JSON.parse(line) }

    expect(File.read(File.join(ENV.fetch("SCEN_ARTIFACTS_DIR"), artifact.fetch(:path))))
      .to eq("compaudit output\n")
    expect(events.last).to include(
      "event" => "artifact_attached",
      "artifact_path" => artifact.fetch(:path),
      "artifact_name" => "compaudit.txt",
      "bytes" => 17
    )
  end

  it "rejects oversized attachments" do
    expect do
      described_class.attach_text("too large", name: "large.txt", max_bytes: 3)
    end.to raise_error(Scen::ConfigurationError, /limit is 3 bytes/)
  end

  it "rejects attachment paths that do not exist" do
    expect do
      described_class.attach_file("missing-config-file")
    end.to raise_error(Scen::ConfigurationError, /is not a file/)
  end
end
