# frozen_string_literal: true

require "fileutils"
require "json"
require "time"

module Scen
  module Artifacts
    class << self
      def capture_terminal(session:, screen:, scrollback:, expected:, timeout:, cwd:, command:, environment_keys:)
        root = ENV["SCEN_ARTIFACTS_DIR"]
        return [] unless root && !root.empty?

        scenario_scope = ENV["SCEN_CURRENT_SCENARIO_ID"].to_s.gsub(/[^A-Za-z0-9_.-]/, "-")
        scenario_scope = scenario_scope[-60, 60] if scenario_scope.length > 60
        safe_name = [scenario_scope, session.name].reject(&:empty?).join("-").gsub(/[^A-Za-z0-9_.-]/, "-")
        directory = File.join(root, "sessions", safe_name)
        FileUtils.mkdir_p(directory)

        File.write(File.join(directory, "screen.txt"), compact_screen(screen))
        File.write(File.join(directory, "screen.raw.txt"), screen)
        File.write(File.join(directory, "scrollback.txt"), scrollback) if scrollback

        metadata = {
          schema_version: 1,
          captured_at: Time.now.utc.iso8601(6),
          session: session.name,
          terminal: { columns: session.columns, rows: session.rows },
          expected: expected,
          process_alive: (session.alive? rescue nil),
          timeout_ms: (timeout.to_f * 1000).round,
          cwd: cwd,
          command: command,
          environment_keys: environment_keys.sort
        }

        File.write(File.join(directory, "metadata.json"), JSON.pretty_generate(metadata) + "\n")

        %w[screen.txt screen.raw.txt metadata.json].tap do |names|
          names << "scrollback.txt" if scrollback
        end.map do |name|
          {
            path: File.join("sessions", safe_name, name),
            description: name.sub(".txt", "").tr(".", " "),
            media_type: name.end_with?(".json") ? "application/json" : "text/plain"
          }
        end
      rescue StandardError => error
        warn "scen: could not capture terminal artifacts: #{error.class}: #{error.message}"
        []
      end

      private

      def compact_screen(screen)
        screen.lines.map(&:rstrip).join("\n").sub(/\n+\z/, "")
      end
    end
  end
end
