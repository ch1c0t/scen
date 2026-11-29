# frozen_string_literal: true

require "open3"

module Scen
  module TUI
    class Client
      attr_reader :socket, :executable

      def initialize(socket:, executable: ENV.fetch("SCEN_TMUX", "tmux"))
        @socket = socket
        @executable = executable
      end

      def command(*arguments)
        server_arguments = socket ? ["-L", socket, "-f", "/dev/null"] : ["-f", "/dev/null"]
        [executable, *server_arguments, *arguments.map(&:to_s)]
      end

      def success?(*arguments)
        _stdout, _stderr, status = Open3.capture3(*command(*arguments))
        status.success?
      rescue Errno::ENOENT => error
        raise TUI::Error, "tmux is required for TUI scenarios: #{error.message}"
      end

      def run(*arguments, allow_failure: false)
        stdout, stderr, status = Open3.capture3(*command(*arguments))
        return stdout if status.success? || allow_failure

        raise TUI::Error, "tmux command failed (#{status.exitstatus}): #{arguments.join(' ')}\n#{stderr.strip}"
      rescue Errno::ENOENT => error
        raise TUI::Error, "tmux is required for TUI scenarios: #{error.message}"
      end
    end
  end
end
