# frozen_string_literal: true

RSpec.describe "Scen TUI integration with tmux" do
  before do
    skip "tmux is not installed" unless system("tmux", "-V", out: File::NULL, err: File::NULL)
  end

  after do
    Scen::TUI.cleanup
  end

  it "captures the active alternate screen and raw pane output" do
    Dir.mktmpdir("scen-pty-capture") do |directory|
      previous_artifacts = ENV["SCEN_ARTIFACTS_DIR"]
      previous_event_file = ENV["SCEN_EVENT_FILE"]
      previous_scenario_id = ENV["SCEN_CURRENT_SCENARIO_ID"]
      ENV["SCEN_ARTIFACTS_DIR"] = directory
      ENV["SCEN_EVENT_FILE"] = File.join(directory, "events.jsonl")
      ENV["SCEN_CURRENT_SCENARIO_ID"] = "spec/tui_tmux_integration:12:alternate capture"
      terminal = Scen::TUI::Session.new(
        name: "alternate-tmux-#{Process.pid}", columns: 88, rows: 26, capture_output: true
      )
      failure = nil
      marker = "SCEN_ALT_SCREEN_READY"
      terminal.start([
        "sh", "-c",
        "sleep 0.3; printf 'SCEN_MAIN_SCREEN_READY'; sleep 0.1; " \
          "printf '\\033[?1049h\\033[2J\\033[H#{marker}'; sleep 10"
      ])

      # Check the output recorder first so a missing screen marker can be
      # distinguished from a failure to observe the pane output at all.
      terminal.wait_until(timeout: 5) do
        File.binread(terminal.output_capture_path).include?(marker)
      end
      raw_before_failure = File.binread(terminal.output_capture_path)
      pane = terminal.pane_metadata
      alternate_buffer = terminal.screen(alternate: true)
      current_screen = terminal.screen
      visible = terminal.visible_screen

      expect(raw_before_failure).to include(marker), "raw PTY output did not contain the marker"
      expect(raw_before_failure).to include("\e[?1049h")
      expect(pane["alternate_screen_active"]).to be(true),
        "tmux did not report alternate screen active: #{pane.inspect}; raw=#{raw_before_failure.inspect}"
      expect(current_screen).to include(marker),
        "default capture-pane did not return the displayed alternate screen: #{current_screen.inspect}"
      expect(visible).to include(marker),
        "visible_screen did not return the displayed buffer: #{visible.inspect}; pane=#{pane.inspect}"
      expect(alternate_buffer).to include("SCEN_MAIN_SCREEN_READY"),
        "capture-pane -a did not return the saved buffer: #{alternate_buffer.inspect}; pane=#{pane.inspect}"

      expect do
        terminal.expect_visible("SCEN_MARKER_THAT_WILL_NOT_APPEAR", timeout: 0.2)
      end.to raise_error(Scen::TUI::ExpectationError) { |error| failure = error }

      raw_artifact = failure.artifacts.find { |artifact| artifact[:path].end_with?("pty-output.bin") }
      expect(raw_artifact).not_to be_nil
      raw_output = File.binread(File.join(directory, raw_artifact.fetch(:path)))
      expect(raw_output).to include(marker)
      expect(failure.artifacts.map { |artifact| File.basename(artifact[:path]) })
        .to include("pty-output.txt", "alternate-screen.txt", "pane.json", "processes.json", "tty-state.txt")
      activity_events = File.readlines(ENV.fetch("SCEN_EVENT_FILE")).map { |line| JSON.parse(line) }
      output_activity = activity_events.select { |event| event["event"] == "pty_output_activity" }
      terminal.wait_until(timeout: 2) do
        activity_events = File.readlines(ENV.fetch("SCEN_EVENT_FILE")).map { |line| JSON.parse(line) }
        output_activity = activity_events.select { |event| event["event"] == "pty_output_activity" }
        output_activity.any? { |event| event["final"] }
      end
      activity_events = File.readlines(ENV.fetch("SCEN_EVENT_FILE")).map { |line| JSON.parse(line) }
      output_activity = activity_events.select { |event| event["event"] == "pty_output_activity" }
      expect(output_activity).not_to be_empty
      expect(output_activity.last).to include(
        "total_bytes" => raw_output.bytesize,
        "alternate_screen_enters" => 1,
        "alternate_screen_leaves" => 0
      )
      expect(output_activity.last).not_to have_key("data")
    ensure
      terminal&.stop
      ENV["SCEN_ARTIFACTS_DIR"] = previous_artifacts
      ENV["SCEN_EVENT_FILE"] = previous_event_file
      ENV["SCEN_CURRENT_SCENARIO_ID"] = previous_scenario_id
    end
  end

  it "runs a real command in a PTY, captures output, sends input, and resizes" do
    terminal = Scen::TUI::Session.new(name: "real-tmux-#{Process.pid}", columns: 88, rows: 26)
    terminal.start(["sh", "-c", "printf 'SCEN_TMUX_READY\\n'; IFS= read -r value; printf 'SCEN_TMUX_RECEIVED:%s\\n' \"$value\"; sleep 10"])

    terminal.expect_visible("SCEN_TMUX_READY", timeout: 5)
    terminal.submit("hello-from-scen")
    terminal.expect_visible("SCEN_TMUX_RECEIVED:hello-from-scen", timeout: 5)
    terminal.resize(columns: 112, rows: 34)
    expect(terminal.columns).to eq(112)
    expect(terminal.rows).to eq(34)
  end
end
