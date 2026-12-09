# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "time"

module Scen
  module Artifacts
    TEXT_EXTENSIONS = %w[
      .txt .log .json .yaml .yml .xml .html .css .rb .sh .conf .ini .toml .md
    ].freeze
    DEFAULT_MAX_ATTACHMENT_BYTES = 5 * 1024 * 1024

    class << self
      # Reserve the path used by tmux pipe-pane to capture bytes emitted by a
      # pane. The file is created before pipe-pane starts so failures still
      # leave an identifiable artifact when the pane emits no output.
      def pty_output_path(session_name)
        directory = session_directory(session_name)
        return unless directory

        FileUtils.mkdir_p(directory)
        path = File.join(directory, "pty-output.bin")
        File.binwrite(path, "") unless File.file?(path)
        path
      end

      # Copy a test-owned file into the current scenario's report artifacts.
      # Files are copied immediately so temporary directories may be removed by
      # teardown without losing the diagnostic evidence.
      def attach_file(path, name: nil, description: nil, media_type: nil,
                      max_bytes: DEFAULT_MAX_ATTACHMENT_BYTES)
        source = File.expand_path(path.to_s)
        raise ConfigurationError, "Scenario attachment is not a file: #{source}" unless File.file?(source)

        size = File.size(source)
        validate_attachment_size!(size, max_bytes)
        content = File.binread(source)
        media_type ||= TEXT_EXTENSIONS.include?(File.extname(name || source).downcase) ? "text/plain" : "application/octet-stream"
        write_attachment(name || File.basename(source), content, description: description, media_type: media_type)
      end

      # Store generated diagnostic text (stderr, configuration, command
      # output, etc.) with the current scenario's report.
      def attach_text(content, name:, description: nil, media_type: "text/plain",
                      max_bytes: DEFAULT_MAX_ATTACHMENT_BYTES)
        value = content.to_s
        validate_attachment_size!(value.bytesize, max_bytes)
        write_attachment(name, value, description: description, media_type: media_type)
      end

      def capture_terminal(session:, screen:, scrollback:, expected:, expectation_type:, timeout:,
                           cwd:, command:, environment_keys:, process_alive:)
        directory = session_directory(session.name)
        return [] unless directory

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

        binary_snapshots = {}
        pty_bytes = if session.output_capture_path && File.file?(session.output_capture_path)
          File.binread(session.output_capture_path)
        end
        if pty_bytes
          binary_snapshots["pty-output.bin"] = pty_bytes
          snapshots["pty-output.txt"] = pty_bytes.dup.force_encoding(Encoding::UTF_8).scrub
        end
        if session.output_capture_error
          snapshots["pty-output.capture-error.txt"] = session.output_capture_error
        end

        snapshots.each { |name, content| File.write(File.join(directory, name), content) }
        binary_snapshots.each { |name, content| File.binwrite(File.join(directory, name), content) }
        File.write(File.join(directory, "pane.json"), JSON.pretty_generate(pane) + "\n")
        File.write(File.join(directory, "processes.txt"), process_tree(pane["pid"]) + "\n")

        all_snapshots = snapshots.merge(binary_snapshots)
        capture_summary = all_snapshots.transform_values do |content|
          { empty: content.to_s.strip.empty?, bytes: content.to_s.bytesize }
        end
        metadata = {
          schema_version: 3,
          captured_at: Time.now.utc.iso8601(6),
          session: session.name,
          terminal: { columns: session.columns, rows: session.rows },
          expectation: { type: expectation_type, expected: expected, actual: screen },
          process_alive: process_alive,
          cwd: cwd,
          executable: command,
          environment_keys: environment_keys.sort,
          pane: pane,
          pty_output_capture: {
            enabled: session.capture_output?,
            error: session.output_capture_error,
            bytes: pty_bytes&.bytesize
          },
          captures: capture_summary
        }
        File.write(File.join(directory, "metadata.json"), JSON.pretty_generate(metadata) + "\n")

        (all_snapshots.keys + %w[pane.json processes.txt metadata.json]).map do |name|
          {
            path: File.join("sessions", File.basename(directory), name),
            description: name.sub(/\.(txt|json|bin)\z/, "").tr("._-", " "),
            media_type: if name.end_with?(".json")
              "application/json"
            elsif name.end_with?(".bin")
              "application/octet-stream"
            else
              "text/plain"
            end
          }
        end
      rescue StandardError => error
        warn "scen: could not capture terminal artifacts: #{error.class}: #{error.message}"
        []
      end

      private

      def session_directory(session_name)
        root = ENV["SCEN_ARTIFACTS_DIR"]
        return if root.to_s.empty?

        File.join(root, "sessions", "#{scenario_scope}-#{safe_component(session_name)}")
      end

      def attachment_directory
        root = ENV["SCEN_ARTIFACTS_DIR"]
        raise ConfigurationError, "Scenario artifacts are unavailable outside a scen run" if root.to_s.empty?

        File.join(root, "attachments", scenario_scope)
      end

      def scenario_scope
        value = ENV["SCEN_CURRENT_SCENARIO_ID"].to_s
        value = "scenario" if value.empty?
        safe_component(value[-60, 60] || value)
      end

      def safe_component(value)
        value.to_s.gsub(/[^A-Za-z0-9_.-]/, "-").gsub(/\A[.-]+|[.-]+\z/, "")
      end

      def validate_attachment_size!(size, max_bytes)
        limit = Integer(max_bytes)
        raise ConfigurationError, "Attachment size limit must be positive" unless limit.positive?
        raise ConfigurationError, "Scenario attachment is #{size} bytes; limit is #{limit} bytes" if size > limit
      rescue ArgumentError, TypeError
        raise ConfigurationError, "Attachment size limit must be a positive integer"
      end

      def write_attachment(name, content, description:, media_type:)
        directory = attachment_directory
        FileUtils.mkdir_p(directory)
        filename = safe_attachment_name(name)
        stem = File.basename(filename, ".*")
        extension = File.extname(filename)
        candidate = filename
        index = 2
        while File.exist?(File.join(directory, candidate))
          candidate = "#{stem}-#{index}#{extension}"
          index += 1
        end

        File.binwrite(File.join(directory, candidate), content)
        relative = File.join("attachments", scenario_scope, candidate)
        Events.emit(
          "artifact_attached",
          scenario_id: ENV["SCEN_CURRENT_SCENARIO_ID"],
          artifact_path: relative,
          artifact_name: candidate,
          description: description || candidate,
          media_type: media_type,
          bytes: content.bytesize
        )
        { path: relative, name: candidate, description: description || candidate,
          media_type: media_type, bytes: content.bytesize }
      end

      def safe_attachment_name(name)
        value = File.basename(name.to_s).gsub(/[^A-Za-z0-9_.-]/, "-")[0, 120]
        raise ConfigurationError, "Attachment name must contain a filename" if value.empty? || value == "." || value == ".."

        value
      end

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
