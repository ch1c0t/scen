# frozen_string_literal: true

require "rbconfig"
require "fileutils"
require "optparse"
require "open3"
require "timeout"
require "securerandom"
require "time"
require_relative "events"
require_relative "result"
require_relative "report"

module Scen
  class Runner
    DEFAULT_TIMEOUT = 300.0
    DISCOVERY_PATTERN = "**/*.scen.rb"

    attr_reader :directory, :show, :timeout, :keep, :fail_fast, :step_delay, :report

    def initialize(directory: "./scen", show: false, timeout: DEFAULT_TIMEOUT, keep: false,
                   fail_fast: false, step_delay: nil, report_root: ".scen/runs", output: $stdout)
      @directory = File.expand_path(directory)
      @show = show
      @timeout = Float(timeout)
      @keep = keep
      @fail_fast = fail_fast
      @step_delay = step_delay.nil? ? (show ? 0.5 : 0.0) : Float(step_delay)
      @report = Report.new(root: report_root)
      @output = output
      validate_options!
    end

    def discover
      return [] unless File.directory?(directory)

      Dir.glob(File.join(directory, DISCOVERY_PATTERN)).select { |path| File.file?(path) }.sort
    end

    def run(paths = nil)
      files = paths.nil? || paths.empty? ? discover : resolve_paths(paths)
      if files.empty?
        @output.puts("No scenarios found in #{directory} (pattern: #{DISCOVERY_PATTERN})")
        report.record_event("run_error", message: "No scenario files found.")
        report.finish(status: :failed)
        print_report_paths
        return 1
      end

      if show && !interactive_terminal?
        raise ConfigurationError, "--show requires an interactive terminal; run scen from a TTY"
      end

      @output.puts("Discovered #{files.length} scenario file#{files.length == 1 ? "" : "s"} in #{directory}")
      files.each_with_index do |scenario_file, index|
        report.record_event("file_started", file: display_path(scenario_file), file_index: index + 1)
        result = run_one(scenario_file, index)
        report.add(result)
        report.record_event("file_finished", file: display_path(scenario_file),
                            file_index: index + 1, status: result.status.to_s,
                            exit_code: result.exit_code)
        @output.puts(format_result(result))
        if fail_fast && !result.passed?
          files[(index + 1)..].to_a.each do |skipped_path|
            skipped_index = files.index(skipped_path)
            skipped_log = report.log_path_for(skipped_index, skipped_path)
            File.write(skipped_log, "Skipped because --fail-fast stopped after a previous failure.\n")
            report.add(Result.new(path: skipped_path, status: :skipped, exit_code: nil,
                                  duration: 0.0, log_path: skipped_log))
          end
          break
        end
      end

      report.finish
      print_summary
      print_report_paths
      report.successful? && report.results.length == files.length ? 0 : 1
    rescue Interrupt
      report.finish(status: :interrupted)
      @output.puts("\nInterrupted. Partial report: #{File.join(report.directory, "report.md")}")
      130
    end

    private

    def interactive_terminal?
      return false unless @output.respond_to?(:tty?) && @output.tty?

      File.open("/dev/tty", "r") { |tty| tty.tty? }
    rescue SystemCallError
      false
    end

    def validate_options!
      raise ConfigurationError, "Timeout must be non-negative" if timeout.negative?
      raise ConfigurationError, "Step delay must be non-negative" if step_delay.negative?
    end

    def resolve_paths(paths)
      paths.flat_map do |path|
        expanded = File.expand_path(path)
        if File.directory?(expanded)
          Dir.glob(File.join(expanded, DISCOVERY_PATTERN)).select { |candidate| File.file?(candidate) }
        elsif File.file?(expanded)
          [expanded]
        else
          []
        end
      end.uniq.sort
    end

    def run_one(path, index)
      log_path = report.log_path_for(index, path)
      events_path = report.event_path_for(index, path)
      artifacts_dir = report.artifacts_path_for(index, path)
      FileUtils.mkdir_p(artifacts_dir)
      started_at = Time.now.utc
      monotonic_started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      @output.puts("\n[#{index + 1}] #{display_path(path)}") unless show
      status, exit_code = execute(path, log_path, events_path, artifacts_dir)
      duration = Process.clock_gettime(Process::CLOCK_MONOTONIC) - monotonic_started
      finished_at = Time.now.utc
      events, = EventCollector.read(events_path)
      scenarios = EventCollector.scenarios(events, file_status: status)
      error = status == :timed_out ? "Timed out after #{timeout}s" : nil
      error ||= "Scenario file process exited with status #{exit_code}" if status == :failed && scenarios.empty?
      Result.new(
        path: path, status: status, exit_code: exit_code, duration: duration,
        log_path: log_path, error: error, scenarios: scenarios,
        events_path: events_path, artifacts_dir: artifacts_dir,
        started_at: started_at.iso8601(6), finished_at: finished_at.iso8601(6)
      )
    end

    def execute(path, log_path, events_path = nil, artifacts_dir = nil)
      events_path ||= "#{log_path}.events.jsonl"
      artifacts_dir ||= "#{log_path}.artifacts"
      FileUtils.mkdir_p(File.dirname(log_path))
      FileUtils.mkdir_p(File.dirname(events_path))
      FileUtils.mkdir_p(artifacts_dir)

      tmux_socket = show ? nil : "scen-#{Process.pid}-#{SecureRandom.hex(4)}"
      tmux_session = show ? "scen-#{Process.pid}-#{SecureRandom.hex(4)}" : nil
      original_pane = show && !ENV["TMUX"].to_s.empty? ? ENV["TMUX_PANE"] : nil
      if show && !ENV["TMUX"].to_s.empty? && original_pane.to_s.empty?
        raise ConfigurationError, "--show inside Tmux requires TMUX_PANE to identify the current pane"
      end

      environment = {
        "SCEN_SHOW" => show ? "1" : "0",
        "SCEN_KEEP" => keep ? "1" : "0",
        "SCEN_STEP_DELAY" => step_delay.to_s,
        "SCEN_TMUX_SHARED" => show ? "1" : nil,
        "SCEN_TMUX_SOCKET" => tmux_socket,
        "SCEN_TMUX_SESSION" => tmux_session,
        "SCEN_TMUX_ORIGINAL_PANE" => original_pane,
        "SCEN_RUN_ID" => report.run_id,
        "SCEN_FILE" => display_path(path),
        "SCEN_EVENT_FILE" => events_path,
        "SCEN_ARTIFACTS_DIR" => artifacts_dir
      }
      started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      status = nil
      exit_code = nil
      pid = nil

      File.open(log_path, "wb") do |log|
        reader, writer = IO.pipe
        spawn_options = { in: File::NULL, out: writer, err: writer, pgroup: !show }
        pid = Process.spawn(environment, *child_command(path), **spawn_options)
        writer.close
        reader_eof = false
        begin
          loop do
            if !reader_eof && IO.select([reader], nil, nil, 0.05)
              begin
                chunk = reader.read_nonblock(16_384)
                log.write(chunk)
                log.flush
                @output.write(chunk) unless show
                @output.flush unless show
              rescue IO::WaitReadable
                nil
              rescue EOFError
                reader_eof = true
              end
            end

            waited = Process.waitpid2(pid, Process::WNOHANG)
            if waited
              exit_code = waited.last.exitstatus || (128 + waited.last.termsig.to_i)
              status = exit_code.zero? ? :passed : :failed
              terminate_remaining_children(pid)
              loop do
                chunk = reader.read_nonblock(16_384)
                log.write(chunk)
                log.flush
                @output.write(chunk) unless show
              rescue IO::WaitReadable, EOFError
                break
              end
              break
            end

            if timeout.positive? && Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at > timeout
              terminate_process_group(pid)
              _pid, process_status = Process.waitpid2(pid)
              exit_code = process_status.exitstatus || (128 + process_status.termsig.to_i)
              status = :timed_out
              break
            end
          end
        ensure
          reader.close unless reader.closed?
          writer.close unless writer.closed?
        end
        status ||= :failed
        [status, exit_code]
      end
    rescue Interrupt
      terminate_process_group(pid) if pid
      Process.wait(pid) rescue nil if pid
      raise
    rescue Errno::ENOENT => error
      File.write(log_path, "Could not start scenario runner: #{error.message}\n")
      [:failed, 127]
    ensure
      if show
        cleanup_tmux_session(tmux_session, original_pane) unless keep
      else
        cleanup_tmux_server(tmux_socket) unless keep
      end
    end

    def child_command(path)
      runner_code = 'require "scen/rspec"; exit RSpec::Core::Runner.run(ARGV)'
      [RbConfig.ruby, "-I#{File.expand_path("..", __dir__)}", "-e", runner_code, "--",
       "--options", "/dev/null", "--format", "Scen::Formatters::Live", "--require", "scen/rspec", path]
    end

    def terminate_process_group(pid)
      target = show ? pid : -pid
      Process.kill("TERM", target)
      sleep 0.5
      Process.kill("KILL", target)
    rescue Errno::ESRCH
      nil
    end

    def terminate_remaining_children(pid)
      Process.kill("TERM", -pid) unless show
    rescue Errno::ESRCH
      nil
    end

    def cleanup_tmux_server(socket)
      executable = ENV.fetch("SCEN_TMUX", "tmux")
      Open3.capture3(executable, "-L", socket, "-f", "/dev/null", "kill-server")
    rescue Errno::ENOENT
      nil
    end

    def cleanup_tmux_session(session_name, original_pane)
      return unless session_name

      command = [ENV.fetch("SCEN_TMUX", "tmux"), "-f", "/dev/null"]
      Open3.capture3(*command, "switch-client", "-t", original_pane) if original_pane

      _stdout, _stderr, status = Open3.capture3(*command, "has-session", "-t", "=#{session_name}")
      return unless status.success?

      clients, _stderr, = Open3.capture3(*command, "list-clients", "-F", '#{client_name} #{client_session}')
      clients.each_line do |line|
        client_name, client_session = line.strip.split(" ", 2)
        next unless client_session == session_name

        Open3.capture3(*command, "detach-client", "-t", client_name)
      end
      Open3.capture3(*command, "kill-session", "-t", "=#{session_name}")
    rescue Errno::ENOENT
      nil
    end

    def display_path(path)
      expanded = File.expand_path(path)
      expanded.delete_prefix("#{Dir.pwd}/")
    end

    def format_result(result)
      mark = result.passed? ? "PASS" : (result.timed_out? ? "TIMEOUT" : "FAIL")
      mark = "SKIPPED" if result.skipped?
      format("%-7s %s (%.2fs, exit %s)", mark, display_path(result.path),
             result.duration, result.exit_code.nil? ? "—" : result.exit_code)
    end

    def print_summary
      summary = report.summary
      format_counts = lambda do |name, values|
        "#{name}: #{values[:passed]} passed, #{values[:failed]} failed, " \
          "#{values[:pending]} pending, #{values[:skipped]} skipped, " \
          "#{values[:timed_out]} timed out"
      end
      @output.puts("\n#{format_counts.call("Files", summary[:files])}")
      @output.puts(format_counts.call("Scenarios", summary[:scenarios]))
      @output.puts("  #{format_counts.call("Steps", summary[:steps])}")
    end

    def print_report_paths
      @output.puts("Report: #{File.join(report.directory, "report.md")}")
      @output.puts("JSON:   #{File.join(report.directory, "report.json")}")
      @output.puts("JUnit:  #{File.join(report.directory, "junit.xml")}")
    end
  end
end
