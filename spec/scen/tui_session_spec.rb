# frozen_string_literal: true

RSpec.describe Scen::TUI::Session do
  around do |example|
    previous_tmux = ENV["SCEN_TMUX"]
    previous_log = ENV["SCEN_TMUX_LOG"]
    previous_dead = ENV["SCEN_FAKE_PANE_DEAD"]
    previous_artifacts = ENV["SCEN_ARTIFACTS_DIR"]
    previous_alternate = ENV["SCEN_FAKE_ALTERNATE_ON"]
    previous_capture = ENV["SCEN_CAPTURE_PTY"]
    previous_shared = ENV["SCEN_TMUX_SHARED"]
    previous_session = ENV["SCEN_TMUX_SESSION"]
    previous_original_pane = ENV["SCEN_TMUX_ORIGINAL_PANE"]
    previous_show = ENV["SCEN_SHOW"]
    %w[SCEN_TMUX_SHARED SCEN_TMUX_SESSION SCEN_TMUX_ORIGINAL_PANE SCEN_SHOW].each { |key| ENV.delete(key) }
    ENV["SCEN_TMUX"] = File.expand_path("../fixtures/fake_tmux", __dir__)
    begin
      Dir.mktmpdir("scen-tmux") do |directory|
        ENV["SCEN_TMUX_LOG"] = File.join(directory, "calls.jsonl")
        ENV["SCEN_ARTIFACTS_DIR"] = File.join(directory, "artifacts")
        example.run
      end
    ensure
      Scen::TUI.cleanup
      ENV["SCEN_TMUX"] = previous_tmux
      ENV["SCEN_TMUX_LOG"] = previous_log
      ENV["SCEN_FAKE_PANE_DEAD"] = previous_dead
      ENV["SCEN_ARTIFACTS_DIR"] = previous_artifacts
      ENV["SCEN_FAKE_ALTERNATE_ON"] = previous_alternate
      ENV["SCEN_CAPTURE_PTY"] = previous_capture
      ENV["SCEN_TMUX_SHARED"] = previous_shared
      ENV["SCEN_TMUX_SESSION"] = previous_session
      ENV["SCEN_TMUX_ORIGINAL_PANE"] = previous_original_pane
      ENV["SCEN_SHOW"] = previous_show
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

  it "uses the full attached Tmux pane when dimensions are omitted" do
    ENV["SCEN_SHOW"] = "1"
    ENV["SCEN_TMUX_SHARED"] = "1"
    ENV["SCEN_TMUX_SESSION"] = "scen-auto-size"
    ENV["SCEN_TMUX_ORIGINAL_PANE"] = "%99"

    session = described_class.new(name: "auto-sized")
    session.start(["ruby", "-e", "sleep"])

    expect(session.columns).to eq(157)
    expect(session.rows).to eq(43)

    calls = File.readlines(ENV.fetch("SCEN_TMUX_LOG")).map { |line| JSON.parse(line) }
    create_call = calls.find { |call| call.include?("new-session") }
    expect(create_call).not_to be_nil
    expect(create_call).not_to include("-x", "-y")
    expect(calls.any? { |call| call.include?("window-size") && call.last == "latest" }).to be(true)
    expect(calls.none? { |call| call.include?("resize-window") }).to be(true)
    expect(calls.any? { |call| call.include?("switch-client") && call.include?("%1") }).to be(true)
  end

  it "keeps explicitly requested dimensions fixed in show mode" do
    ENV["SCEN_SHOW"] = "1"
    ENV["SCEN_TMUX_SHARED"] = "1"
    ENV["SCEN_TMUX_SESSION"] = "scen-fixed-size"
    ENV["SCEN_TMUX_ORIGINAL_PANE"] = "%99"

    session = described_class.new(name: "fixed-size", columns: 111, rows: 35)
    session.start(["ruby", "-e", "sleep"])

    expect(session.columns).to eq(111)
    expect(session.rows).to eq(35)

    calls = File.readlines(ENV.fetch("SCEN_TMUX_LOG")).map { |line| JSON.parse(line) }
    create_call = calls.find { |call| call.include?("new-session") }
    expect(create_call).to include("-x", "111", "-y", "35")
    expect(calls.any? { |call| call.include?("window-size") && call.last == "manual" }).to be(true)
    expect(calls.any? { |call| call.include?("resize-window") }).to be(true)
  end

  it "captures the currently displayed screen even when the alternate buffer is active" do
    ENV["SCEN_FAKE_ALTERNATE_ON"] = "1"
    session = described_class.new(name: "alternate", columns: 100, rows: 32)
    session.start(["ruby", "-e", "sleep"])

    expect(session.pane_metadata["alternate_screen_active"]).to be(true)
    expect(session.visible_screen).to include("FAKE_SCREEN_READY")
    expect(session.visible?("FAKE_SCREEN_READY")).to be(true)

    calls = File.readlines(ENV.fetch("SCEN_TMUX_LOG")).map { |line| JSON.parse(line) }
    expect(calls.any? { |call| call.include?("capture-pane") && !call.include?("-a") }).to be(true)
    expect(calls.none? { |call| call.include?("capture-pane") && call.include?("-a") }).to be(true)
  end

  it "captures terminal expectation diagnostics before cleanup" do
    session = described_class.new(name: "diagnostic", columns: 100, rows: 32)
    session.start(["ruby", "-e", "sleep"])
    error = nil

    expect do
      session.expect_visible("MISSING_MARKER", timeout: 0, interval: 0)
    end.to raise_error(Scen::TUI::ExpectationError) { |raised| error = raised }

    expect(error.expected).to eq(["MISSING_MARKER"])
    expect(error.actual).to include("FAKE_SCREEN_READY")
    expect(error.expectation_type).to eq(:visible)
    expect(error.process_alive).to be(true)
    expect(error.pane["pid"]).to eq(999_999)

    artifact_names = error.artifacts.map { |artifact| File.basename(artifact[:path]) }
    expect(artifact_names).to include(
      "screen.ansi.txt", "alternate-screen.txt", "alternate-screen.ansi.txt",
      "scrollback.ansi.txt", "pane.json", "processes.txt", "metadata.json"
    )
    metadata_artifact = error.artifacts.find { |artifact| artifact[:path].end_with?("metadata.json") }
    metadata_path = File.join(ENV.fetch("SCEN_ARTIFACTS_DIR"), metadata_artifact.fetch(:path))
    metadata = JSON.parse(File.read(metadata_path))
    expect(metadata.dig("expectation", "expected")).to eq(["MISSING_MARKER"])
    expect(metadata.dig("captures", "screen.txt", "empty")).to be(false)
    expect(metadata.dig("diagnostic_environment")).to be_a(Hash)
    expect(error.artifacts.map { |artifact| File.basename(artifact[:path]) })
      .to include("processes.json", "processes.txt", "tty-state.txt")
    error.artifacts.each do |artifact|
      path = File.join(ENV.fetch("SCEN_ARTIFACTS_DIR"), artifact.fetch(:path))
      expect(File.file?(path)).to be(true), "missing artifact file #{path}"
    end

    calls = File.readlines(ENV.fetch("SCEN_TMUX_LOG")).map { |line| JSON.parse(line) }
    capture_calls = calls.select { |call| call.include?("capture-pane") }
    expect(capture_calls.any? { |call| call.include?("-e") }).to be(true)
    expect(capture_calls.any? { |call| call.include?("-a") }).to be(true)
  end

  it "starts and stops opt-in raw PTY output capture" do
    session = described_class.new(name: "raw-capture", capture_output: true)
    session.start(["ruby", "-e", "sleep"])

    expect(session.capture_output?).to be(true)
    expect(session.output_capture_path).to end_with("pty-output.bin")
    expect(File.file?(session.output_capture_path)).to be(true)

    session.stop

    calls = File.readlines(ENV.fetch("SCEN_TMUX_LOG")).map { |line| JSON.parse(line) }
    pipe_calls = calls.select { |call| call.include?("pipe-pane") }
    start_call = pipe_calls.find { |call| call.include?("-O") }
    stop_call = pipe_calls.find { |call| !call.include?("-O") }
    expect(start_call).not_to be_nil
    expect(start_call.last).to include("pty_recorder.rb")
    expect(stop_call).not_to be_nil
  end

  it "enables raw output capture from SCEN_CAPTURE_PTY" do
    ENV["SCEN_CAPTURE_PTY"] = "1"
    session = described_class.new(name: "env-capture")
    session.start(["ruby", "-e", "sleep"])

    expect(session.capture_output?).to be(true)
    expect(session.output_capture_path).not_to be_nil
    session.stop
  end

  it "records only allowlisted terminal and shell environment values" do
    session = described_class.new(
      name: "environment",
      env: { "HOME" => "/tmp/scen-home", "ZDOTDIR" => "/tmp/scen-zsh", "API_TOKEN" => "secret" }
    )
    environment = session.diagnostic_environment

    expect(environment["HOME"]).to eq("/tmp/scen-home")
    expect(environment["ZDOTDIR"]).to eq("/tmp/scen-zsh")
    expect(environment).not_to have_key("API_TOKEN")
  end

  it "rejects invalid terminal dimensions" do
    expect { described_class.new(columns: 0) }
      .to raise_error(Scen::ConfigurationError, /must be positive/)
  end
end
