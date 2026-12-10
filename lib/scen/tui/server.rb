# frozen_string_literal: true

require "securerandom"
require "shellwords"
require "timeout"
require "io/console"

module Scen
  module TUI
    class Server
      attr_reader :socket, :client

      def initialize(show:, keep:)
        @shared = ENV["SCEN_TMUX_SHARED"] == "1"
        @socket = @shared ? nil : ENV.fetch("SCEN_TMUX_SOCKET") { "scen-#{Process.pid}-#{SecureRandom.hex(3)}" }
        @session_name = ENV.fetch("SCEN_TMUX_SESSION") { "scen-#{Process.pid}-#{SecureRandom.hex(4)}" } if @shared
        @original_pane = ENV["SCEN_TMUX_ORIGINAL_PANE"]
        @inside_tmux = !@original_pane.to_s.empty?
        @client = Client.new(socket: socket)
        @show = show
        @keep = keep
        @sessions = []
        @targets = {}
        @session_created = false
        @attached_pid = nil
        @attached_client_id = nil
        @attached_tty = nil
        @focused_session = nil

        if @shared && !@session_name.match?(/\A[A-Za-z0-9_-]+\z/)
          raise ConfigurationError, "Invalid Scen Tmux session name: #{@session_name.inspect}"
        end
      end

      # Return dimensions as [columns, rows]. In visible mode, use the pane
      # that Scen temporarily replaces, or the invoking TTY when run outside
      # Tmux. Headless sessions keep their stable default dimensions.
      def default_dimensions
        return [100, 32] unless follow_client_size?

        pane_dimensions || terminal_dimensions || [100, 32]
      end

      # Visible sessions with omitted dimensions follow the attached client's
      # size. Explicit dimensions and headless sessions remain deterministic.
      def follow_client_size?
        @shared && @show
      end

      def create_session(name:, command:, columns:, rows:, cwd:, env:, auto_size: false)
        raise TUI::Error, "TUI session #{name} already exists" if @sessions.include?(name)

        command_line = command_line_for(command)
        if @shared
          create_shared_window(name, command_line, columns, rows, cwd, env, auto_size: auto_size)
        else
          create_private_session(name, command_line, columns, rows, cwd, env)
        end
        @sessions << name
        focus(name) if @show
        name
      end

      def focus(name)
        if @shared
          target = pane_target(name)
          if @inside_tmux
            @client.run("switch-client", "-t", target)
          elsif @attached_pid
            @client.run("switch-client", "-c", @attached_client_id, "-t", target)
          else
            attach(name)
          end
        elsif @attached_pid
          @client.run("switch-client", "-c", @attached_client_id, "-t", name)
        else
          attach(name)
        end
        @focused_session = name
      end

      def display_message(message)
        return unless @attached_pid || (@shared && @inside_tmux)

        safe_message = message.to_s.gsub(/[\r\n]/, " ")[0, 180]
        @client.run("display-message", "-d", "10000", safe_message, allow_failure: true)
      end

      def remove_session(name, keep: @keep)
        @keep ||= keep
        return if keep

        if @shared
          remove_shared_window(name)
          return
        end

        if @show && @attached_pid && @focused_session == name
          replacement = @sessions.reject { |candidate| candidate == name }.last
          replacement ? focus(replacement) : detach
        end
        @client.run("kill-session", "-t", name, allow_failure: true)
        @sessions.delete(name)
      end

      def close
        if @shared
          close_shared_session
          return
        end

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

      def pane_target(name)
        target = @targets[name]
        return target.fetch(:pane_id) if @shared && target

        "#{name}:0.0"
      end

      def window_target(name)
        target = @targets[name]
        return target.fetch(:window_id) if @shared && target

        "#{name}:0"
      end

      def session_exists?(name)
        if @shared
          @client.success?("list-panes", "-t", pane_target(name))
        else
          @client.success?("has-session", "-t", name)
        end
      end

      private

      def create_private_session(name, command_line, columns, rows, cwd, env)
        arguments = ["new-session", "-d", "-s", name, "-x", columns.to_s, "-y", rows.to_s]
        arguments.concat(["-c", cwd]) if cwd
        append_environment(arguments, env)
        arguments << command_line
        @client.run(*arguments)
        @client.run("set-option", "-w", "-t", "#{name}:0", "remain-on-exit", "on")
        @client.run("set-option", "-w", "-t", "#{name}:0", "window-size", "manual")
      end

      def create_shared_window(name, command_line, columns, rows, cwd, env, auto_size: false)
        window_name = name.to_s.gsub(/[^A-Za-z0-9_-]/, "-")[0, 32]
        arguments = if @session_created
          ["new-window", "-d", "-P", "-F", '#{window_id} #{pane_id}', "-t", @session_name, "-n", window_name]
        else
          ["new-session", "-d", "-P", "-F", '#{window_id} #{pane_id}',
           "-s", @session_name, "-n", window_name, "-x", columns.to_s, "-y", rows.to_s]
        end
        arguments.concat(["-c", cwd]) if cwd
        append_environment(arguments, env)
        arguments << command_line

        output = @client.run(*arguments).strip
        window_id, pane_id = output.split(/\s+/, 3)
        unless window_id&.match?(/\A@\d+\z/) && pane_id&.match?(/\A%\d+\z/)
          raise TUI::Error, "Could not determine Tmux window and pane for #{name}: #{output.inspect}"
        end

        @targets[name] = { window_id: window_id, pane_id: pane_id }
        @client.run("set-option", "-w", "-t", window_id, "remain-on-exit", "on")
        @client.run("set-option", "-w", "-t", window_id, "window-size", auto_size ? "latest" : "manual")
        # resize-window switches window-size back to manual. Do not call it
        # when the window is meant to track the visible Tmux client.
        unless auto_size
          @client.run("resize-window", "-t", window_id, "-x", columns.to_s, "-y", rows.to_s)
        end
        @session_created = true
      end

      def pane_dimensions
        return unless @inside_tmux

        output = @client.run(
          "display-message", "-p", "-t", @original_pane,
          '#{pane_width} #{pane_height}', allow_failure: true
        )
        dimensions_from(output)
      rescue TUI::Error, SystemCallError
        nil
      end

      def terminal_dimensions
        File.open("/dev/tty", "r+") do |tty|
          rows, columns = tty.winsize
          return [columns, rows] if columns.positive? && rows.positive?
        end
        nil
      rescue SystemCallError, IOError
        nil
      end

      def dimensions_from(output)
        match = output.to_s.match(/\\A(\\d+)\\s+(\\d+)\\s*\\z/)
        return unless match

        columns = Integer(match[1], 10)
        rows = Integer(match[2], 10)
        [columns, rows] if columns.positive? && rows.positive?
      rescue ArgumentError
        nil
      end

      def append_environment(arguments, env)
        env.each do |key, value|
          validate_environment_key!(key)
          arguments.concat(["-e", "#{key}=#{value}"])
        end
      end

      def remove_shared_window(name)
        target = @targets[name]
        return unless target

        remaining = @sessions.reject { |candidate| candidate == name }
        if @focused_session == name
          if remaining.empty?
            restore_original_client if @inside_tmux
            detach if !@inside_tmux && @attached_pid
          else
            focus(remaining.last)
          end
        end

        if remaining.empty?
          @client.run("kill-session", "-t", "=#{@session_name}", allow_failure: true)
          @session_created = false
          @focused_session = nil
        else
          @client.run("kill-window", "-t", target.fetch(:window_id), allow_failure: true)
          @focused_session = remaining.last if @focused_session == name
        end

        @targets.delete(name)
        @sessions = remaining
      end

      def close_shared_session
        if @keep && @session_created
          $stdout.puts("Kept Tmux session: #{@session_name}")
          if @inside_tmux
            $stdout.puts("Switch to it with: tmux switch-client -t #{@session_name}")
          else
            $stdout.puts("Attach with: tmux attach-session -t #{@session_name}")
          end
          return
        end

        restore_original_client if @inside_tmux
        detach if !@inside_tmux && @attached_pid
        @client.run("kill-session", "-t", "=#{@session_name}", allow_failure: true) if @session_created
        @session_created = false
      end

      def restore_original_client
        return unless @original_pane

        @client.run("switch-client", "-t", @original_pane, allow_failure: true)
        @focused_session = nil
      end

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
        return if key.to_s.match?(/\A[A-Za-z_][A-Za-z0-9_]*\z/)

        raise ConfigurationError, "Invalid environment variable name: #{key.inspect}"
      end

      def attach(name)
        begin
          @attached_tty = File.open("/dev/tty", "r+")
        rescue SystemCallError => error
          raise TUI::Error, "--show needs an interactive terminal: #{error.message}"
        end

        target = @shared ? @session_name : name
        @attached_pid = Process.spawn(
          { "TMUX" => nil, "TMUX_PANE" => nil },
          *@client.command("attach-session", "-t", target),
          in: @attached_tty, out: @attached_tty, err: @attached_tty
        )
        @focused_session = name
        wait_for_client(target)
      rescue Errno::ENOENT => error
        raise TUI::Error, "tmux is required for --show: #{error.message}"
      end

      def wait_for_client(session_name)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 3
        loop do
          clients = @client.run("list-clients", "-F", '#{client_name} #{client_session}', allow_failure: true).lines.map(&:strip)
          client = clients.find { |line| line.split.last == session_name }
          if client
            @attached_client_id = client.split.first
            return
          end

          status = Process.waitpid(@attached_pid, Process::WNOHANG)
          raise TUI::Error, "Could not attach to Tmux session #{session_name}" if status
          raise TUI::Error, "Timed out attaching to Tmux session #{session_name}" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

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
