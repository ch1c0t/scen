# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "time"

module Scen
  module Artifacts
    class << self
      def capture_terminal(session:, screen:, scrollback:, expected:, expectation_type:, timeout:,
                           cwd:, command:, environment_keys:, process_alive:)
        root = ENV["SCEN_ARTIFACTS_DIR"]
        return [] unless root && !root.empty?

        scenario_scope = ENV["SCEN_CURRENT_SCENARIO_ID"].to_s.gsub(/[^A-Za-z0-9_.-]/, "-")
        scenario_scope = scenario_scope[-60, 60] if scenario_scope.length > 60
        safe_name = [scenario_scope, session.name].reject(&:empty?).join("-").gsub(/[^A-Za-z0-9_.-]/, "-")
        directory = File.join(root, "sessions", safe_name)
        FileUtils.mkdir_p(directory)

        pane = session.pane_metadata
        snapshots = {
          "screen.txt" => compact_screen(screen),
          # Keep the original tmux capture without whitespace compaction.
          "screen.raw.txt" => screen,
          "screen.ansi.txt" => safe_capture { session.visible_screen(ansi: true) },
          "alternate-screen.txt" => safe_capture { session.screen(alternate: true) },
          "alternate-screen.ansi.txt" => safe_capture { session.screen(alternate: true, ansi: true) },
          "scrollback.txt" => scrollback,
          "scrollback.ansi.txt" => safe_capture { session.screen(history: true, ansi: true) }
        }
        snapshots.delete_if { |_name, content| content.nil? }

        snapshots.each { |name, content| File.write(File.join(directory, name), content) }
        File.write(File.join(directory, "pane.json"), JSON.pretty_generate(pane) + "\n")
        File.write(File.join(directory, "processes.txt"), process_tree(pane["pid"]) + "\n")

        capture_summary = snapshots.transform_values do |content|
          { empty: content.to_s.strip.empty?, bytes: content.to_s.bytesize }
        end
        metadata = {
          schema_version: 2,
          captured_at: Time.now.utc.iso8601(6),
          session: session.name,
          terminal: { columns: session.columns, rows: session.rows },
          expectation: { type: expectation_type, expected: expected, actual: screen },
          process_alive: process_alive,
          cwd: cwd,
          executable: command,
          environment_keys: environment_keys.sort,
          pane: pane,
          captures: capture_summary
        }
        File.write(File.join(directory, "metadata.json"), JSON.pretty_generate(metadata) + "\n")

        (snapshots.keys + %w[pane.json processes.txt metadata.json]).map do |name|
          {
            path: File.join("sessions", safe_name, name),
            description: name.sub(/\.(txt|json)\z/, "").tr("._-", " "),
            media_type: name.end_with?(".json") ? "application/json" : "text/plain"
          }
        end
      rescue StandardError => error
        warn "scen: could not capture terminal artifacts: #{error.class}: #{error.message}"
        []
      end

      private

      def safe_capture
        yield
      rescue StandardError => error
        "Capture unavailable: #{error.class}: #{error.message}\n"
      end

      def compact_screen(screen)
        screen.to_s.lines.map(&:rstrip).join("\n").sub(/\n+\z/, "")
      end

      # Capture process names and state, not argv or environment values, which
      # may contain credentials supplied by the test.
      def process_tree(root_pid)
        return "Pane process ID unavailable." unless root_pid.to_s.match?(/\A\d+\z/)

        stdout, _stderr, status = Open3.capture3("ps", "-eo", "pid=,ppid=,stat=,etime=,comm=")
        return "Could not inspect processes (ps exited unsuccessfully)." unless status.success?

        processes = stdout.lines.filter_map do |line|
          fields = line.strip.split(/\s+/, 5)
          next unless fields.length == 5

          pid, ppid, state, elapsed, command = fields
          { pid: pid.to_i, ppid: ppid.to_i, state: state, elapsed: elapsed, command: command }
        end
        by_pid = processes.to_h { |process| [process[:pid], process] }
        children = processes.group_by { |process| process[:ppid] }
        lines = []
        visit = lambda do |pid, depth|
          return if depth > 8 || lines.length >= 100

          process = by_pid[pid]
          return unless process

          lines << format("%sPID %-7d PPID %-7d %-5s %8s %s",
                          "  " * depth, process[:pid], process[:ppid],
                          process[:state], process[:elapsed], process[:command])
          (children[pid] || []).sort_by { |child| child[:pid] }.each do |child|
            visit.call(child[:pid], depth + 1)
          end
        end
        visit.call(root_pid.to_i, 0)
        lines.empty? ? "Pane process #{root_pid} was not present in the process table." : lines.join("\n")
      rescue Errno::ENOENT => error
        "Process inspection unavailable: #{error.message}"
      end
    end
  end
end
