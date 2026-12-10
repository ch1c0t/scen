# frozen_string_literal: true

module Scen
  module RSpec
    class Executor
      def initialize(example, scenario_id: nil)
        @example = example
        @scenario_id = scenario_id
      end

      def run(steps)
        scenario_id = @scenario_id || "scenario"
        previous_scenario_id = ENV["SCEN_CURRENT_SCENARIO_ID"]
        ENV["SCEN_CURRENT_SCENARIO_ID"] = scenario_id.to_s

        steps.each_with_index do |step, index|
          step_id = "#{scenario_id}.step-#{index + 1}"
          started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          source = step.block.source_location
          source_location = source && { path: source[0], line: source[1] }
          emit("  STEP  #{step.description}", "  → #{step.description}")
          Events.emit(
            "step_started", scenario_id: scenario_id, step_id: step_id,
            description: step.description, source_location: source_location
          )

          begin
            @example.instance_exec(&step.block)
            duration_ms = elapsed_ms(started_at)
            Events.emit(
              "step_passed", scenario_id: scenario_id, step_id: step_id,
              description: step.description, duration_ms: duration_ms,
              source_location: source_location
            )
            emit(format("  PASS  #{step.description} (%.2fs)", duration_ms / 1000.0), "  ✓ #{step.description}")
          rescue Exception => error # preserve step context before RSpec handles the failure
            duration_ms = elapsed_ms(started_at)
            Events.emit(
              "step_failed", scenario_id: scenario_id, step_id: step_id,
              description: step.description, duration_ms: duration_ms,
              source_location: source_location, error: Events.exception_payload(error)
            )
            emit(format("  FAIL  #{step.description} (%.2fs): %s", duration_ms / 1000.0, error.message), "  ✗ #{step.description}")
            emit_skipped_steps(steps, index + 1, scenario_id)
            raise
          ensure
            sleep(Scen.step_delay) if Scen.step_delay.positive?
          end
        end
      ensure
        ENV["SCEN_CURRENT_SCENARIO_ID"] = previous_scenario_id
        TUI.cleanup
      end

      private

      def elapsed_ms(started_at)
        ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at) * 1000).round
      end

      def emit_skipped_steps(steps, start_index, scenario_id)
        steps.drop(start_index).each_with_index do |step, offset|
          step_id = "#{scenario_id}.step-#{start_index + offset + 1}"
          source = step.block.source_location
          source_location = source && { path: source[0], line: source[1] }
          Events.emit(
            "step_skipped", scenario_id: scenario_id, step_id: step_id,
            description: step.description, duration_ms: 0,
            source_location: source_location,
            reason: "A preceding step failed."
          )
          emit("  SKIP  #{step.description} (not run after a preceding step failed)", "  ○ #{step.description}")
        end
      end

      def emit(log_line, tmux_line)
        $stdout.puts(log_line)
        $stdout.flush
        TUI.display_step(tmux_line) if Scen.show?
      end
    end
  end
end
