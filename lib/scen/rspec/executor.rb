# frozen_string_literal: true

module Scen
  module RSpec
    class Executor
      def initialize(example)
        @example = example
      end

      def run(steps)
        steps.each do |step|
          started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          emit("STEP  #{step.description}", "→ #{step.description}")
          begin
            @example.instance_exec(&step.block)
            duration = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at
            emit(format("PASS  #{step.description} (%.2fs)", duration), "✓ #{step.description}")
          rescue Exception => error # preserve step context before RSpec handles failures
            duration = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at
            emit(format("FAIL  #{step.description} (%.2fs): %s", duration, error.message), "✗ #{step.description}")
            raise
          ensure
            sleep(Scen.step_delay) if Scen.step_delay.positive?
          end
        end
      ensure
        TUI.cleanup
      end

      private

      def emit(log_line, tmux_line)
        $stdout.puts(log_line)
        $stdout.flush
        TUI.display_step(tmux_line) if Scen.show?
      end
    end
  end
end
