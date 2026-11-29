# frozen_string_literal: true

require "securerandom"
require "shellwords"
require "timeout"

module Scen
  module TUI
    class Server
      attr_reader :socket, :client

      def initialize(show:, keep:)
        @socket = ENV.fetch("SCEN_TMUX_SOCKET") { "scen-#{Process.pid}-#{SecureRandom.hex(3)}" }
        @client = Client.new(socket: socket)
        @show = show
        @keep = keep
        @sessions = []
        @attached_pid = nil
        @attached_client_id = nil
        @attached_tty = nil
        @focused_session = nil
      end

      def create_session(name:, command:, columns:, rows:, cwd:, env:)
        command_line = command_line_for(command)
        arguments = ["new-session", "-d", "-s", name, "-x", columns.to_s, "-y", rows.to_s]
        arguments.concat(["-c", cwd]) if cwd
        env.each do |key, value|
          validate_environment_key!(key)
          arguments.concat(["-e", "#{key}=#{value}"])
        end
        arguments << command_line
        @client.run(*arguments)
        @client.run("set-option", "-w", "-t", "#{name}:0", "remain-on-exit", "on")
        @client.run("set-option", "-w", "-t", "#{name}:0", "window-size", "manual")
        @sessions << name
        focus(name) if @show
        name
      end

      def focus(name)
        if @attached_pid
          @client.run("switch-client", "-c", @attached_client_id, "-t", name)
          @focused_session = name
        else
          attach(name)
        end
      end

      def display_message(message)
        return unless @attached_pid

        safe_message = message.to_s.gsub(/[\\r\\n]/, " ")[0, 180]
        @client.run("display-message", "-d", "10000", safe_message, allow_failure: true)
      end

      def remove_session(name, keep: @keep)
        if @show && @attached_pid && @focused_session == name
          replacement = @sessions.reject { |candidate| candidate == name }.last
          replacement ? focus(replacement) : detach
        end
        @client.run("kill-session", "-t", name, allow_failure: true) unless keep
        @keep ||= keep
        @sessions.delete(name) unless keep
      end

      def close
        detach if @attached_pid
        if @keep && !@sessions.empty?
          $stdout.puts("Kept Tmux sessions: #{sessions.join(', ')}")
          $stdout.puts("Attach with: tmux -L #{socket} -f /dev/null attach-session -t #{sessions.last}")
        else
          @client.run("kill-server", allow_failure: true)
        end
      end

      def sessions
        @sessions.dup
      end

      private

      def command_line_for(command)
        case command
        when Array
          raise ConfigurationError, "TUI command cannot be empty" if command.empty?

          "exec #{Shellwords.join(command.map(&:to_s))}"
        when String
          raise ConfigurationError, "TUI command cannot be empty" if command.strip.empty?

          command
        else
          raise ConfigurationError, "TUI command must be a String or argv Array"
        end
      end

      def validate_environment_key!(key)
        return if key.to_s.match?(/\\A[A-Za-z_][A-Za-z0-9_]*\\z/)

        raise ConfigurationError, "Invalid environment variable name: #{key.inspect}"
      end

      def attach(name)
        begin
          @attached_tty = File.open("/dev/tty", "r+")
        rescue SystemCallError => error
          raise TUI::Error, "--show needs an interactive terminal: #{error.message}"
        end

        # This client attaches to Scen\x27s private Tmux server from the caller\x27s
        # terminal. It must not inherit the caller\x27s Tmux context, or Tmux
        # rejects the attach as a nested client.
        @attached_pid = Process.spawn(
          { "TMUX" => nil, "TMUX_PANE" => nil },
          @client.executable, "-L", socket, "-f", "/dev/null", "attach-session", "-t", name,
          in: @attached_tty, out: @attached_tty, err: @attached_tty
        )
        @focused_session = name
        wait_for_client(name)
      rescue Errno::ENOENT => error
        raise TUI::Error, "tmux is required for --show: #{error.message}"
      end

      def wait_for_client(name)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 3
        loop do
          clients = @client.run("list-clients", "-F", '#{client_id} #{client_session}', allow_failure: true).lines.map(&:strip)
          client = clients.find { |line| line.end_with?(" #{name}") }
          if client
            @attached_client_id = client.split.first
            return
          end

          status = Process.waitpid(@attached_pid, Process::WNOHANG)
          raise TUI::Error, "Could not attach to Tmux session #{name}" if status
          raise TUI::Error, "Timed out attaching to Tmux session #{name}" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

          sleep 0.05
        end
      end

      def detach
        if @attached_client_id
          @client.run("detach-client", "-t", @attached_client_id, allow_failure: true)
        else
          @client.run("detach-client", allow_failure: true)
        end
        if @attached_pid
          begin
            Timeout.timeout(2) { Process.wait(@attached_pid) }
          rescue Timeout::Error
            Process.kill("TERM", @attached_pid) rescue nil
            Process.wait(@attached_pid) rescue nil
          rescue Errno::ECHILD
            nil
          end
        end
        @attached_pid = nil
        @attached_client_id = nil
        @focused_session = nil
        @attached_tty&.close
        @attached_tty = nil
      end
    end
  end
end
