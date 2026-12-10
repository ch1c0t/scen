# frozen_string_literal: true

require "timeout"
require "shellwords"
require "rbconfig"

module Scen
  module TUI
    class Session
      DIAGNOSTIC_ENVIRONMENT_KEYS = %w[
        TERM SHELL ZDOTDIR TERM_PROGRAM COLORTERM LANG LC_ALL LC_CTYPE
        HOME XDG_CONFIG_HOME
      ].freeze

      attr_reader :name

      def columns
        refresh_dimensions
        @columns
      end

      def rows
        refresh_dimensions
        @rows
      end

      def initialize(name: nil, columns: nil, rows: nil, cwd: Dir.pwd, env: {}, keep: Scen.keep?, capture_output: nil)
        if (!columns.nil? && !columns.to_i.positive?) || (!rows.nil? && !rows.to_i.positive?)
          raise ConfigurationError, "Terminal columns and rows must be positive"
        end

        @name = (name || "scen-#{Process.pid}-#{SecureRandom.hex(3)}").gsub(/[^A-Za-z0-9_-]/, "-")
        raise ConfigurationError, "TUI session name cannot be empty" if @name.empty?

        # Omitted dimensions follow the attached Tmux client in --show mode.
        # Headless sessions retain the deterministic 100x32 default.
        @auto_size = columns.nil? && rows.nil?
        @columns = columns.nil? ? 100 : columns.to_i
        @rows = rows.nil? ? 32 : rows.to_i
        @cwd = File.expand_path(cwd)
        @env = env.transform_keys(&:to_s).transform_values(&:to_s)
        @command = nil
        @command_type = nil
        @argument_count = 0
        @keep = keep
        @capture_output = capture_output.nil? ? ENV["SCEN_CAPTURE_PTY"] == "1" : !!capture_output
        @output_capture_path = nil
        @output_capture_error = nil
        @output_capture_active = false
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
        @command_type = command.is_a?(Array) ? "argv" : "shell"
        @argument_count = command.is_a?(Array) ? [command.length - 1, 0].max : nil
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
          env: @env,
          auto_size: @auto_size
        )
        if @auto_size && TUI.server.shared?
          @columns, @rows = TUI.server.pane_dimensions(name)
        end
        start_output_capture if @capture_output
        emit_interaction(
          "tui_started", executable: @command, command_type: @command_type,
          argument_count: @argument_count, cwd: @cwd, columns: columns, rows: rows,
          environment_keys: @env.keys.sort
        )
        self
      rescue StandardError
        TUI.server.remove_session(name, keep: false) rescue nil
        @started = false
        raise
      end

      def type(text)
        ensure_started!
        value = text.to_s
        TUI.server_client.run("send-keys", "-t", target, "-l", "--", value)
        emit_interaction("text_typed", characters: value.length)
        self
      end

      def press(*keys)
        ensure_started!
        raise ArgumentError, "Pass at least one key" if keys.empty?

        TUI.server_client.run("send-keys", "-t", target, *keys)
        emit_interaction("key_pressed", keys: keys.map(&:to_s))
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

      # Capture the currently displayed screen by default. With alternate: true,
      # ask tmux for the separate alternate buffer; this is not necessarily the
      # buffer currently displayed. ANSI mode preserves terminal attributes.
      def screen(history: false, ansi: false, alternate: false)
        ensure_started!
        arguments = ["capture-pane", "-p", "-J"]
        arguments << "-e" if ansi
        if alternate
          arguments.concat(["-a", "-q"])
        else
          arguments.concat(["-S", "-"]) if history
        end
        arguments.concat(["-t", target])
        TUI.server_client.run(*arguments)
      end

      # Tmux's default capture-pane target is the buffer currently displayed.
      # The -a flag selects the separate alternate buffer, which may be the
      # saved, inactive buffer while the application is using the other screen.
      def visible_screen(ansi: false)
        screen(ansi: ansi)
      end

      def visible?(text)
        visible_screen.include?(text.to_s)
      end

      def expect_visible(*texts, timeout: 5, interval: 0.1)
        expect_terminal_condition(:visible, texts, timeout: timeout, interval: interval)
      end

      def expect_not_visible(*texts, timeout: 5, interval: 0.1)
        expect_terminal_condition(:not_visible, texts, timeout: timeout, interval: interval)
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
        @auto_size = false
        @columns = columns.to_i
        @rows = rows.to_i
        emit_interaction("terminal_resized", columns: @columns, rows: @rows)
        self
      end

      def alive?
        return false unless @started && !@stopped
        return false unless TUI.server.session_exists?(name)

        !pane_dead?
      rescue TUI::Error
        false
      end

      def pane_metadata
        ensure_started!
        fields = %w[
          pane_pid pane_tty pane_current_command pane_dead pane_dead_status
          pane_current_path pane_width pane_height alternate_on
        ]
        format = fields.map { |field| ['#{', field, '}'].join }.join("\t")
        values = TUI.server_client.run(
          "display-message", "-p", "-t", target, format, allow_failure: true
        ).strip.split("\t", -1)
        return { "raw" => values.first.to_s } unless values.length == fields.length

        {
          "pid" => integer_or_nil(values[0]),
          "tty" => values[1],
          "current_command" => values[2],
          "dead" => values[3] == "1",
          "exit_status" => integer_or_nil(values[4]),
          "current_path" => values[5],
          "width" => integer_or_nil(values[6]),
          "height" => integer_or_nil(values[7]),
          "alternate_screen_active" => values[8] == "1"
        }
      rescue StandardError => error
        { "error" => "#{error.class}: #{error.message}" }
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

        finish_output_capture if @output_capture_active
        TUI.server.remove_session(name, keep: @keep || Scen.keep?) if @started
        @stopped = true
      end

      def capture_output?
        @capture_output
      end

      # Record only variables that affect terminal and shell startup.
      # Arbitrary application environment values are intentionally excluded.
      def diagnostic_environment
        DIAGNOSTIC_ENVIRONMENT_KEYS.each_with_object({}) do |key, values|
          value = @env.fetch(key, ENV[key])
          values[key] = value unless value.nil? || value.empty?
        end
      end

      attr_reader :output_capture_path, :output_capture_error

      private

      def start_output_capture
        path = Artifacts.pty_output_path(name)
        raise ConfigurationError, "PTY output capture requires SCEN_ARTIFACTS_DIR" unless path

        @output_capture_path = path
        command = Shellwords.join([
          RbConfig.ruby,
          File.expand_path("pty_recorder.rb", __dir__),
          path,
          ENV["SCEN_EVENT_FILE"].to_s,
          ENV["SCEN_RUN_ID"].to_s,
          ENV["SCEN_FILE"].to_s,
          ENV["SCEN_CURRENT_SCENARIO_ID"].to_s,
          name
        ])
        TUI.server_client.run("pipe-pane", "-o", "-O", "-t", target, command)
        @output_capture_active = true
        relative_path = path.delete_prefix("#{ENV.fetch("SCEN_ARTIFACTS_DIR")}/")
        emit_interaction("pty_capture_started", artifact_path: relative_path)
      rescue StandardError => error
        @output_capture_error = "#{error.class}: #{error.message}"
        emit_interaction("pty_capture_failed", message: @output_capture_error)
        warn "scen: could not start PTY output capture for #{name}: #{@output_capture_error}"
      end

      def finish_output_capture
        return unless @output_capture_active

        TUI.server_client.run("pipe-pane", "-t", target)
        @output_capture_active = false
        relative_path = @output_capture_path.delete_prefix("#{ENV.fetch("SCEN_ARTIFACTS_DIR")}/")
        emit_interaction("pty_capture_stopped", artifact_path: relative_path)
      rescue StandardError => error
        @output_capture_error ||= "#{error.class}: #{error.message}"
        warn "scen: could not stop PTY output capture for #{name}: #{error.class}: #{error.message}"
      end

      def expect_terminal_condition(type, texts, timeout:, interval:)
        raise ArgumentError, "Pass at least one expected string" if texts.empty?

        started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        emit_interaction("expectation_started", expectation: type.to_s,
                         expected: texts.map(&:to_s), timeout_ms: (timeout.to_f * 1000).round)
        begin
          wait_until(timeout: timeout, interval: interval) do
            current = visible_screen
            type == :visible ? texts.all? { |text| current.include?(text.to_s) } :
              texts.none? { |text| current.include?(text.to_s) }
          end
          emit_interaction("expectation_passed", expectation: type.to_s,
                           duration_ms: elapsed_ms(started_at), expected: texts.map(&:to_s))
          self
        rescue Timeout::Error
          current = visible_screen rescue "<screen unavailable>"
          matching = type == :visible ? texts.reject { |text| current.include?(text.to_s) } :
            texts.select { |text| current.include?(text.to_s) }
          expectation = type == :visible ? "show" : "hide"
          error = expectation_error(
            "Expected terminal #{name} to #{expectation} #{matching.map(&:inspect).join(", ")}.",
            expected: texts, actual: current, expectation_type: type, timeout: timeout
          )
          emit_interaction("expectation_failed", expectation: type.to_s,
                           expected: texts.map(&:to_s), timeout_ms: (timeout.to_f * 1000).round,
                           actual_empty: current.to_s.strip.empty?)
          raise error
        end
      end

      def expectation_error(message, expected:, actual:, expectation_type:, timeout:)
        finish_output_capture if @output_capture_active
        scrollback = screen(history: true) rescue nil
        process_alive = alive? rescue nil
        pane = pane_metadata
        artifacts = Artifacts.capture_terminal(
          session: self, screen: actual, scrollback: scrollback,
          expected: expected, expectation_type: expectation_type,
          timeout: timeout, cwd: @cwd, command: @command,
          environment_keys: @env.keys, process_alive: process_alive
        )
        details = if artifacts.empty?
          "\nCurrent screen:\n#{actual}"
        else
          "\nTerminal artifacts: #{artifacts.map { |artifact| artifact[:path] }.join(", ")}"
        end
        ExpectationError.new(
          "#{message}#{details}", expected: expected, actual: actual,
          expectation_type: expectation_type, session_name: name,
          timeout: timeout, artifacts: artifacts, process_alive: process_alive,
          pane: pane
        )
      end

      def emit_interaction(event, **attributes)
        scenario_id = ENV["SCEN_CURRENT_SCENARIO_ID"]
        Events.emit(event, scenario_id: scenario_id, session: name, **attributes) if scenario_id
      end

      def elapsed_ms(started_at)
        ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at) * 1000).round
      end

      def integer_or_nil(value)
        Integer(value, 10)
      rescue ArgumentError, TypeError
        nil
      end

      def target
        TUI.server.pane_target(name)
      end

      def pane_dead?
        value = TUI.server_client.run("display-message", "-p", "-t", target, '#{pane_dead}', allow_failure: true).strip
        value == "1"
      end

      def refresh_dimensions
        return unless @started && !@stopped && @auto_size && TUI.server.shared?

        @columns, @rows = TUI.server.pane_dimensions(name)
      end

      def ensure_started!
        raise TUI::Error, "TUI session #{name} has not been started" unless @started
      end
    end
  end
end
