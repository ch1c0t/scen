# frozen_string_literal: true

require_relative "tui/client"
require_relative "tui/server"
require_relative "tui/session"

module Scen
  module TUI
    class << self
      def sessions
        @sessions ||= []
      end

      def register(session)
        sessions << session
      end

      def server
        @server ||= Server.new(show: Scen.show?, keep: Scen.keep?)
      end

      def server_client
        server.client
      end

      def display_step(message)
        @server&.display_message(message)
      rescue TUI::Error
        nil
      end

      def cleanup
        sessions.reverse_each do |session|
          session.stop
        rescue StandardError => error
          warn("scen: terminal cleanup failed: #{error.message}")
        end
        sessions.clear
        begin
          @server&.close
        rescue StandardError => error
          warn("scen: Tmux cleanup failed: #{error.message}")
        end
      ensure
        @server = nil
      end
    end
  end
end
