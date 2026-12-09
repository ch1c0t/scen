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
      ENV["SCEN_ARTIFACTS_DIR"] = directory
      terminal = Scen::TUI::Session.new(
        name: "alternate-tmux-#{Process.pid}", columns: 88, rows: 26, capture_output: true
      )
      failure = nil
      terminal.start([
        "sh", "-c",
        "sleep 0.15; printf '\\033[?1049h\\033[2J\\033[HSCEN_ALT_SCREEN_READY'; sleep 10"
      ])

      terminal.expect_visible("SCEN_ALT_SCREEN_READY", timeout: 5)
      expect(terminal.pane_metadata["alternate_screen_active"]).to be(true)
      expect(terminal.screen(alternate: true)).to include("SCEN_ALT_SCREEN_READY")
      expect(terminal.visible_screen).to include("SCEN_ALT_SCREEN_READY")

      expect do
        terminal.expect_visible("SCEN_MARKER_THAT_WILL_NOT_APPEAR", timeout: 0.2)
      end.to raise_error(Scen::TUI::ExpectationError) { |error| failure = error }

      raw_artifact = failure.artifacts.find { |artifact| artifact[:path].end_with?("pty-output.bin") }
      expect(raw_artifact).not_to be_nil
      raw_output = File.binread(File.join(directory, raw_artifact.fetch(:path)))
      expect(raw_output).to include("SCEN_ALT_SCREEN_READY")
      expect(raw_output).to include("\\e[?1049h")
      expect(failure.artifacts.map { |artifact| File.basename(artifact[:path]) })
        .to include("pty-output.txt", "alternate-screen.txt", "pane.json")
    ensure
      terminal&.stop
      ENV["SCEN_ARTIFACTS_DIR"] = previous_artifacts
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
