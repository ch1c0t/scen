# frozen_string_literal: true

require "rspec/core/formatters"

module Scen
  module Formatters
    class Live
      ::RSpec::Core::Formatters.register self, :example_started, :example_passed,
                                       :example_failed, :example_pending, :dump_failures

      def initialize(output)
        @output = output
      end

      def example_started(notification)
        title = notification.example.full_description
        emit("SCENARIO  #{title}", "▶ #{title}")
      end

      def example_passed(notification)
        emit("PASS      #{notification.example.full_description}", "✓ scenario passed")
      end

      def example_failed(notification)
        exception = notification.example.exception
        emit("FAIL      #{notification.example.full_description}: #{exception&.message}", "✗ scenario failed")
      end

      def example_pending(notification)
        emit("PENDING   #{notification.example.full_description}", "○ scenario pending")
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

      def emit(log_line, tmux_line)
        @output.puts(log_line)
        @output.flush
        TUI.display_step(tmux_line) if Scen.show?
      end
    end
  end
end
