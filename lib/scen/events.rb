# frozen_string_literal: true

require "json"
require "time"

module Scen
  module Events
    SCHEMA_VERSION = 1

    class << self
      def emit(event, **attributes)
        path = ENV["SCEN_EVENT_FILE"]
        return unless path && !path.empty?

        record = {
          schema_version: SCHEMA_VERSION,
          run_id: ENV["SCEN_RUN_ID"],
          event: event.to_s,
          timestamp: Time.now.utc.iso8601(6),
          file: ENV["SCEN_FILE"]
        }.merge(attributes)

        File.open(path, "a") do |io|
          io.flock(File::LOCK_EX)
          io.puts(JSON.generate(record))
          io.flush
          io.flock(File::LOCK_UN)
        end
      rescue StandardError => error
        warn "scen: could not write event #{event}: #{error.class}: #{error.message}"
      end

      def exception_payload(error)
        payload = {
          class: error.class.name,
          message: error.message.to_s,
          backtrace: Array(error.backtrace).first(40)
        }

        if defined?(TUI::ExpectationError) && error.is_a?(TUI::ExpectationError)
          payload[:expected] = error.expected
          payload[:session] = error.session_name
          payload[:timeout_ms] = (error.timeout.to_f * 1000).round if error.timeout
          payload[:artifacts] = error.artifacts
        end

        if (cause = error.cause) && !cause.equal?(error)
          payload[:cause] = { class: cause.class.name, message: cause.message.to_s }
        end

        payload
      end
    end
  end
end
