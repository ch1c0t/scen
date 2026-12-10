# frozen_string_literal: true

require "open3"
require "pty"
require "shellwords"
require "timeout"

RSpec.describe "Scen visible mode on an existing Tmux server" do
  before do
    skip "tmux is not installed" unless system("tmux", "-V", out: File::NULL, err: File::NULL)
  end

  it "switches the current client to a run session and restores the original pane" do
    tmux_environment = nil
    previous_environment = nil
    master = nil
    client_pid = nil

    Dir.mktmpdir("scen-shared-tmux") do |directory|
      tmux_environment = { "TMUX" => nil, "TMUX_PANE" => nil, "TERM" => "xterm-256color" }
      socket = File.join(directory, "tmux.sock")
      begin
        env_file = File.join(directory, "outer-pane.env")
        marker = File.join(directory, "scenario-started")
        scenario_dir = File.join(directory, "scen")
        FileUtils.mkdir_p(scenario_dir)

        _stdout, stderr, status = Open3.capture3(
          tmux_environment, "tmux", "-S", socket, "-f", "/dev/null", "new-session", "-d",
          "-s", "outer", "-x", "100", "-y", "32",
          "env > #{Shellwords.escape(env_file)}; sleep 30"
        )
        expect(status).to be_success, stderr

        # The shell creates the file before `env` has finished writing it.
        # Wait for both Tmux variables rather than racing the partial file.
        pane_environment = {}
        Timeout.timeout(5) do
          loop do
            if File.file?(env_file)
              pane_environment = File.readlines(env_file, chomp: true).filter_map do |line|
                key, value = line.split("=", 2)
                [key, value] if key
              end.to_h
              break if pane_environment["TMUX"] && pane_environment["TMUX_PANE"]
            end
            sleep 0.05
          end
        end
        original_pane = pane_environment.fetch("TMUX_PANE")
        expect(pane_environment.fetch("TMUX")).not_to be_empty

        master, client_pid = PTY.spawn(
          tmux_environment, "tmux", "-S", socket, "-f", "/dev/null", "attach-session", "-t", "outer"
        )
        capture_tmux = lambda do |*arguments|
          stdout, stderr, status = Open3.capture3(tmux_environment, "tmux", "-S", socket, "-f", "/dev/null", *arguments)
          raise "tmux #{arguments.join(' ')} failed: #{stderr}" unless status.success?

          stdout
        end

        Timeout.timeout(5) do
          loop do
            clients = capture_tmux.call("list-clients", "-F", '#{client_session}')
            break if clients.lines.map(&:strip).include?("outer")

            sleep 0.05
          end
        end

        previous_environment = %w[TMUX_TMPDIR TMUX TMUX_PANE SCEN_SHARED_MARKER].to_h { |key| [key, ENV[key]] }
        ENV["TMUX_TMPDIR"] = directory
        ENV["TMUX"] = pane_environment.fetch("TMUX")
        ENV["TMUX_PANE"] = original_pane
        ENV["SCEN_SHARED_MARKER"] = marker

        scenario_path = File.join(scenario_dir, "shared.scen.rb")
        File.write(scenario_path, <<~RUBY)
          require "scen/rspec"

          RSpec.describe "shared Tmux server" do
            scenario "shows a TUI inside the dedicated run session" do
              step "start the TUI and wait while it is visible" do
                terminal = tui(name: "acceptance", columns: 90, rows: 28)
                terminal.start(["sh", "-c", "printf 'SCEN_SHARED_READY\\\\n'; sleep 30"])
                terminal.expect_visible("SCEN_SHARED_READY")
                File.write(ENV.fetch("SCEN_SHARED_MARKER"), "started")
                sleep 0.75
              end
            end
          end
        RUBY

        log_path = File.join(directory, "logs", "scenario.log")
        FileUtils.mkdir_p(File.dirname(log_path))
        runner = Scen::Runner.new(directory: scenario_dir, show: true, timeout: 10,
                                  report_root: File.join(directory, "runs"), output: StringIO.new)
        execution = nil
        execution_thread = Thread.new do
          execution = runner.send(:execute, scenario_path, log_path)
        end

        begin
          visible_session = Timeout.timeout(8) do
            loop do
              sessions = capture_tmux.call("list-clients", "-F", '#{client_session}').lines.map(&:strip)
              match = sessions.find { |session| session.start_with?("scen-") }
              break match if match
              raise "Scenario runner exited before switching Tmux sessions" unless execution_thread.alive?

              sleep 0.05
            end
          end
          expect(visible_session).to start_with("scen-")
          Timeout.timeout(5) { sleep 0.05 until File.file?(marker) }
          expect(File.read(marker)).to eq("started")
        ensure
          execution_thread.join
        end

        expect(execution).to eq([:passed, 0])
        expect(capture_tmux.call("list-sessions", "-F", '#{session_name}').lines.map(&:strip)).to eq(["outer"])
        expect(capture_tmux.call("list-clients", "-F", '#{client_session}').lines.map(&:strip)).to eq(["outer"])
        expect(original_pane).to match(/\A%\d+\z/)
      ensure
        previous_environment&.each { |key, value| ENV[key] = value }
        if client_pid
          Process.kill("TERM", client_pid) rescue nil
          Process.wait(client_pid) rescue nil
        end
        master&.close unless master&.closed?
        Open3.capture3(tmux_environment, "tmux", "-S", socket, "-f", "/dev/null", "kill-server") if tmux_environment
      end
    end
  end
end
