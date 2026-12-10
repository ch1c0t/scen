# frozen_string_literal: true

require "rspec/core/formatters"

module Scen
  module Formatters
    class Live
      ::RSpec::Core::Formatters.register self, :example_started, :example_passed,
                                       :example_failed, :example_pending, :dump_failures

      def initialize(output)
        @output = output
        @started_at = {}
      end

      def example_started(notification)
        example = notification.example
        @started_at[example.id] = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        Events.emit(
          "scenario_started", scenario_id: scenario_id(example),
          description: example.full_description,
          source_location: example.metadata[:scen_source_location]
        )
        emit("SCENARIO  #{example.full_description}", "▶ #{example.full_description}")
      end

      def example_passed(notification)
        finish_scenario(notification.example, "passed")
        emit("  SCENARIO PASS  #{notification.example.full_description}", "  ✓ scenario passed")
      end

      def example_failed(notification)
        example = notification.example
        error = example.exception
        finish_scenario(example, "failed", error)
        emit("  SCENARIO FAIL  #{example.full_description}: #{error&.message}", "  ✗ scenario failed")
      end

      def example_pending(notification)
        finish_scenario(notification.example, "pending")
        emit("  SCENARIO PENDING  #{notification.example.full_description}", "  ○ scenario pending")
      end

      def dump_failures(notification)
        notification.failed_examples.each do |example|
          exception = example.exception
          @output.puts("\nFailure: #{example.full_description}")
          @output.puts("#{exception.class}: #{exception.message}")
          Array(exception.backtrace).first(12).each { |line| @output.puts("  #{line}") }
        end
        @output.flush
      end

      private

      def scenario_id(example)
        example.metadata[:scen_id] || example.id
      end

      def finish_scenario(example, status, error = nil)
        started_at = @started_at.delete(example.id) || Process.clock_gettime(Process::CLOCK_MONOTONIC)
        duration_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at) * 1000).round
        attributes = {
          scenario_id: scenario_id(example),
          description: example.full_description,
          duration_ms: duration_ms,
          source_location: example.metadata[:scen_source_location]
        }
        attributes[:error] = Events.exception_payload(error) if error
        Events.emit("scenario_#{status}", **attributes)
      end

      def emit(log_line, tmux_line)
        @output.puts(log_line)
        @output.flush
        TUI.display_step(tmux_line) if Scen.show?
      end
    end
  end
end
