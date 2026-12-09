# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "time"
require "timeout"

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
        File.open(path, "wb", 0o600) {}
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
        process_data = process_tree_data(pane["pid"], pane["tty"])
        snapshots["processes.json"] = JSON.pretty_generate(process_data) + "\n"
        snapshots["processes.txt"] = process_tree_text(process_data) + "\n"
        snapshots["tty-state.txt"] = tty_state(pane["tty"])
        File.write(File.join(directory, "pane.json"), JSON.pretty_generate(pane) + "\n")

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
          diagnostic_environment: session.diagnostic_environment,
          pane: pane,
          process_tree: {
            process_count: process_data[:processes].length,
            pane_tty: process_data[:pane_tty],
            processes_attached_to_pane_tty: process_data[:processes].count { |process| process[:stdio_connected_to_pane_tty] }
          },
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
      # Collect descendants without recording command arguments or complete
      # environment values. Linux /proc links expose cwd, executable and
      # standard-stream targets, including whether each child retains the pane PTY.
      def process_tree_data(root_pid, pane_tty)
        unless root_pid.to_s.match?(/\A\d+\z/)
          return { root_pid: nil, pane_tty: pane_tty, processes: [], error: "Pane process ID unavailable." }
        end

        stdout, _stderr, status = Open3.capture3("ps", "-eo", "pid=,ppid=,stat=,etime=,comm=")
        unless status.success?
          return { root_pid: root_pid.to_i, pane_tty: pane_tty, processes: [], error: "Could not inspect processes (ps exited unsuccessfully)." }
        end

        table = stdout.lines.filter_map do |line|
          fields = line.strip.split(/\s+/, 5)
          next unless fields.length == 5

          pid, ppid, state, elapsed, command = fields
          { pid: pid.to_i, ppid: ppid.to_i, state: state, elapsed: elapsed, command: command }
        end
        by_pid = table.to_h { |process| [process[:pid], process] }
        children = table.group_by { |process| process[:ppid] }
        selected = []
        visit = lambda do |pid, depth|
          return if depth > 8 || selected.length >= 100 || selected.any? { |process| process[:pid] == pid }

          process = by_pid[pid]
          return unless process

          selected << process.merge(depth: depth)
          (children[pid] || []).sort_by { |child| child[:pid] }.each do |child|
            visit.call(child[:pid], depth + 1)
          end
        end
        visit.call(root_pid.to_i, 0)

        details = selected.map do |process|
          stdio = %w[0 1 2].to_h { |fd| [fd, proc_link(process[:pid], "fd/#{fd}")] }
          process.merge(
            cwd: proc_link(process[:pid], "cwd"),
            executable_path: proc_link(process[:pid], "exe"),
            stdio: stdio,
            stdio_connected_to_pane_tty: !pane_tty.to_s.empty? && stdio.values.include?(pane_tty)
          )
        end
        {
          root_pid: root_pid.to_i, pane_tty: pane_tty, processes: details,
          error: details.empty? ? "Pane process #{root_pid} was not present in the process table." : nil
        }
      rescue Errno::ENOENT => error
        { root_pid: root_pid.to_i, pane_tty: pane_tty, processes: [], error: "Process inspection unavailable: #{error.message}" }
      end

      def process_tree_text(data)
        lines = ["Pane PID: #{data[:root_pid] || "unavailable"}; TTY: #{data[:pane_tty] || "unavailable"}"]
        lines << data[:error] if data[:error]
        data[:processes].each do |process|
          indent = "  " * process[:depth].to_i
          lines << format("%sPID %-7d PPID %-7d %-5s %8s %s",
                          indent, process[:pid], process[:ppid], process[:state],
                          process[:elapsed], process[:command])
          lines << "#{indent}  cwd: #{process[:cwd]}" if process[:cwd]
          lines << "#{indent}  executable: #{process[:executable_path]}" if process[:executable_path]
          stdio = process[:stdio].map { |fd, target| "#{fd}=#{target || "unavailable"}" }.join(" ")
          lines << "#{indent}  stdio: #{stdio}; attached_to_pane_tty=#{process[:stdio_connected_to_pane_tty]}"
        end
        lines.join("\n")
      end

      def proc_link(pid, target)
        File.readlink("/proc/#{pid}/#{target}")
      rescue Errno::ENOENT, Errno::EACCES, Errno::EINVAL, Errno::ENOTDIR
        nil
      end

      def tty_state(tty)
        return "Pane TTY unavailable.\n" if tty.to_s.empty? || !tty.start_with?("/dev/") || !File.exist?(tty)

        errors = []
        [["stty", "-a", "-F", tty], ["stty", "-a", "-f", tty]].each do |command|
          stdout, stderr, status = Timeout.timeout(2) { Open3.capture3(*command) }
          return stdout if status.success?

          errors << (stderr.empty? ? stdout : stderr)
        rescue Errno::ENOENT
          return "stty is not installed.\n"
        rescue Timeout::Error
          return "stty timed out while inspecting #{tty}.\n"
        end
        "Could not read terminal settings for #{tty}: #{errors.compact.join(" ").strip}\n"
      rescue StandardError => error
        "TTY inspection unavailable: #{error.class}: #{error.message}\n"
      end

      end
    end
  end
end
