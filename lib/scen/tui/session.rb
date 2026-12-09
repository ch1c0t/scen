# frozen_string_literal: true

require "timeout"

module Scen
  module TUI
    class Session
      attr_reader :name, :columns, :rows

      def initialize(name: nil, columns: 100, rows: 32, cwd: Dir.pwd, env: {}, keep: Scen.keep?)
        raise ConfigurationError, "Terminal columns and rows must be positive" unless columns.to_i.positive? && rows.to_i.positive?

        @name = (name || "scen-#{Process.pid}-#{SecureRandom.hex(3)}").gsub(/[^A-Za-z0-9_-]/, "-")
        raise ConfigurationError, "TUI session name cannot be empty" if @name.empty?

        @columns = columns.to_i
        @rows = rows.to_i
        @cwd = File.expand_path(cwd)
        @env = env.transform_keys(&:to_s).transform_values(&:to_s)
        @command = nil
        @keep = keep
        @started = false
        @stopped = false
        TUI.server
        TUI.register(self)
      end

      def start(command, args: [], cwd: @cwd, env: {})
        raise TUI::Error, "TUI session #{name} has already started" if @started
        if args.any?
          raise ConfigurationError, "Pass command arguments in the argv Array, not through args:" unless command.is_a?(Array)
          command = command + args
        end
        @command = command.is_a?(Array) ? command.first.to_s : command.to_s.split(/\s+/, 2).first
        @cwd = File.expand_path(cwd)
        @env = @env.merge(env.transform_keys(&:to_s).transform_values(&:to_s))
        @started = true
        TUI.server.create_session(
          name: name,
          command: command,
          columns: columns,
          rows: rows,
          cwd: @cwd,
          env: @env
        )
        self
      rescue StandardError
        TUI.server.remove_session(name, keep: false) rescue nil
        @started = false
        raise
      end

      def type(text)
        ensure_started!
        TUI.server_client.run("send-keys", "-t", target, "-l", "--", text.to_s)
        self
      end

      def press(*keys)
        ensure_started!
        raise ArgumentError, "Pass at least one key" if keys.empty?

        TUI.server_client.run("send-keys", "-t", target, *keys)
        self
      end

      def send_keys(*keys)
        press(*keys)
      end

      def submit(command)
        type(command)
        press("Enter")
        self
      end

      def screen(history: false)
        ensure_started!
        arguments = ["capture-pane", "-p", "-J"]
        arguments.concat(["-S", "-"]) if history
        arguments.concat(["-t", target])
        TUI.server_client.run(*arguments)
      end

      def visible?(text)
        screen.include?(text.to_s)
      end

      def expect_visible(*texts, timeout: 5, interval: 0.1)
        raise ArgumentError, "Pass at least one expected string" if texts.empty?

        wait_until(timeout: timeout, interval: interval) { texts.all? { |text| screen.include?(text.to_s) } }
        self
      rescue Timeout::Error
        current = screen rescue "<screen unavailable>"
        missing = texts.reject { |text| current.include?(text.to_s) }
        raise expectation_error(
          "Expected terminal #{name} to show #{missing.map(&:inspect).join(", ")}.",
          expected: texts, actual: current, timeout: timeout
        )
      end

      def expect_not_visible(*texts, timeout: 5, interval: 0.1)
        raise ArgumentError, "Pass at least one string" if texts.empty?

        wait_until(timeout: timeout, interval: interval) { texts.none? { |text| screen.include?(text.to_s) } }
        self
      rescue Timeout::Error
        current = screen rescue "<screen unavailable>"
        present = texts.select { |text| current.include?(text.to_s) }
        raise expectation_error(
          "Expected terminal #{name} not to show #{present.map(&:inspect).join(", ")}.",
          expected: texts, actual: current, timeout: timeout
        )
      end

      def wait_until(timeout: 5, interval: 0.1, message: "condition was not met")
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout.to_f
        loop do
          return true if yield
          raise Timeout::Error, message if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

          sleep interval
        end
      end

      def resize(columns:, rows:)
        ensure_started!
        raise ArgumentError, "Terminal dimensions must be positive" unless columns.to_i.positive? && rows.to_i.positive?

        TUI.server_client.run("resize-window", "-t", TUI.server.window_target(name), "-x", columns.to_s, "-y", rows.to_s)
        @columns = columns.to_i
        @rows = rows.to_i
        self
      end

      def alive?
        return false unless @started && !@stopped
        return false unless TUI.server.session_exists?(name)

        !pane_dead?
      rescue TUI::Error
        false
      end

      def wait_for_exit(timeout: 5, interval: 0.1)
        ensure_started!
        wait_until(timeout: timeout, interval: interval, message: "TUI process in #{name} did not exit") do
          pane_dead?
        end
        self
      end

      def stop
        return if @stopped

        TUI.server.remove_session(name, keep: @keep || Scen.keep?) if @started
        @stopped = true
      end

      private

      def expectation_error(message, expected:, actual:, timeout:)
        scrollback = screen(history: true) rescue nil
        artifacts = Artifacts.capture_terminal(
          session: self, screen: actual, scrollback: scrollback,
          expected: expected, timeout: timeout, cwd: @cwd,
          command: @command, environment_keys: @env.keys
        )
        details = if artifacts.empty?
          "\nCurrent screen:\n#{actual}"
        else
          "\nTerminal artifacts: #{artifacts.map { |artifact| artifact[:path] }.join(", ")}"
        end
        ExpectationError.new(
          "#{message}#{details}", expected: expected, session_name: name,
          timeout: timeout, artifacts: artifacts
        )
      end

      def target
        TUI.server.pane_target(name)
      end

      def pane_dead?
        value = TUI.server_client.run("display-message", "-p", "-t", target, '#{pane_dead}', allow_failure: true).strip
        value == "1"
      end

      def ensure_started!
        raise TUI::Error, "TUI session #{name} has not been started" unless @started
      end
    end
  end
end
