# frozen_string_literal: true

RSpec.describe Scen::TUI::Server do
  describe "#attach" do
    it "does not inherit the caller's Tmux context when attaching for --show" do
      server = described_class.new(show: true, keep: false)
      tty = double("tty")

      allow(File).to receive(:open).with("/dev/tty", "r+").and_return(tty)
      allow(server).to receive(:wait_for_client).with("acceptance")

      expect(Process).to receive(:spawn).with(
        { "TMUX" => nil, "TMUX_PANE" => nil },
        server.client.executable, "-L", server.socket, "-f", "/dev/null", "attach-session", "-t", "acceptance",
        in: tty, out: tty, err: tty
      ).and_return(12_345)

      server.send(:attach, "acceptance")
    end
  end
end
