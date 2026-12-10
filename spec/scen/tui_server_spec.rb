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

  describe "shared visible sessions" do
    around do |example|
      previous = {
        "SCEN_TMUX_SHARED" => ENV["SCEN_TMUX_SHARED"],
        "SCEN_TMUX_SESSION" => ENV["SCEN_TMUX_SESSION"],
        "SCEN_TMUX_ORIGINAL_PANE" => ENV["SCEN_TMUX_ORIGINAL_PANE"],
        "SCEN_FAKE_PANE_SIZE" => ENV["SCEN_FAKE_PANE_SIZE"]
      }
      ENV["SCEN_TMUX_SHARED"] = "1"
      ENV["SCEN_TMUX_SESSION"] = "scen-unit-test"
      ENV["SCEN_TMUX_ORIGINAL_PANE"] = "%99"
      example.run
    ensure
      previous.each { |key, value| ENV[key] = value }
    end

    it "uses one run session and creates a separate window for each TUI" do
      server = described_class.new(show: true, keep: false)
      calls = []
      windows = ["@1 %1\n", "@2 %2\n"]

      allow(server.client).to receive(:run) do |*arguments, **_options|
        calls << arguments
        if %w[new-session new-window].include?(arguments.first)
          windows.shift
        else
          ""
        end
      end

      server.create_session(name: "first", command: ["sh", "-c", "sleep 10"],
                            columns: 90, rows: 28, cwd: Dir.pwd, env: {})
      server.create_session(name: "second", command: ["sh", "-c", "sleep 10"],
                            columns: 110, rows: 35, cwd: Dir.pwd, env: {})

      expect(calls.count { |arguments| arguments.first == "new-session" }).to eq(1)
      expect(calls.count { |arguments| arguments.first == "new-window" }).to eq(1)
      expect(calls).to include(["switch-client", "-t", "%1"], ["switch-client", "-t", "%2"])
      expect(server.pane_target("first")).to eq("%1")
      expect(server.window_target("second")).to eq("@2")

      server.remove_session("second")
      expect(calls).to include(["switch-client", "-t", "%1"], ["kill-window", "-t", "@2"])

      server.close
      expect(calls).to include(["switch-client", "-t", "%99"],
                               ["kill-session", "-t", "=scen-unit-test"])
    end

    it "uses the dimensions of the invoking Tmux pane by default" do
      ENV["SCEN_FAKE_PANE_SIZE"] = "147 48"
      server = described_class.new(show: true, keep: false)
      allow(server.client).to receive(:run)
        .with("display-message", "-p", "-t", "%99", '#{pane_width} #{pane_height}', allow_failure: true)
        .and_return("147 48\\n")

      expect(server.follow_client_size?).to be(true)
      expect(server.default_dimensions).to eq([147, 48])
    end

    it "lets automatically sized visible windows follow the attached Tmux client" do
      server = described_class.new(show: true, keep: false)
      calls = []

      allow(server.client).to receive(:run) do |*arguments, **_options|
        calls << arguments
        "@7 %7\n" if arguments.first == "new-session"
      end

      server.create_session(name: "automatic", command: ["sh", "-c", "sleep 10"],
                            columns: 120, rows: 42, cwd: Dir.pwd, env: {}, auto_size: true)

      expect(calls).to include(["set-option", "-w", "-t", "@7", "window-size", "latest"])
      expect(calls).not_to include(["resize-window", "-t", "@7", "-x", "120", "-y", "42"])
    end
  end
end
