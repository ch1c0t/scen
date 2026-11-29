# frozen_string_literal: true

RSpec.describe Scen::TUI::Session do
  around do |example|
    previous_tmux = ENV["SCEN_TMUX"]
    previous_log = ENV["SCEN_TMUX_LOG"]
    previous_dead = ENV["SCEN_FAKE_PANE_DEAD"]
    ENV["SCEN_TMUX"] = File.expand_path("../fixtures/fake_tmux", __dir__)
    begin
      Dir.mktmpdir("scen-tmux") do |directory|
        ENV["SCEN_TMUX_LOG"] = File.join(directory, "calls.jsonl")
        example.run
      end
    ensure
      Scen::TUI.cleanup
      ENV["SCEN_TMUX"] = previous_tmux
      ENV["SCEN_TMUX_LOG"] = previous_log
      ENV["SCEN_FAKE_PANE_DEAD"] = previous_dead
    end
  end

  it "starts an application and exposes terminal controls" do
    session = described_class.new(name: "acceptance", columns: 90, rows: 28)
    session.start(["ruby", "-e", "puts 'ready'"])

    expect(session.alive?).to be(true)
    expect(session.screen).to include("FAKE_SCREEN_READY")
    expect { session.expect_visible("FAKE_SCREEN_READY") }.not_to raise_error
    session.type("help")
    session.press("Enter")
    session.resize(columns: 110, rows: 35)
    expect(session.columns).to eq(110)
    expect(session.rows).to eq(35)

    ENV["SCEN_FAKE_PANE_DEAD"] = "1"
    session.wait_for_exit(timeout: 0.2)

    calls = File.readlines(ENV.fetch("SCEN_TMUX_LOG")).map { |line| JSON.parse(line) }
    expect(calls.flatten).to include("new-session", "capture-pane", "send-keys", "resize-window")
  end

  it "rejects invalid terminal dimensions" do
    expect { described_class.new(columns: 0) }
      .to raise_error(Scen::ConfigurationError, /must be positive/)
  end
end
