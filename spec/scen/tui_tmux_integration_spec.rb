# frozen_string_literal: true

RSpec.describe "Scen TUI integration with tmux" do
  before do
    skip "tmux is not installed" unless system("tmux", "-V", out: File::NULL, err: File::NULL)
  end

  after do
    Scen::TUI.cleanup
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
