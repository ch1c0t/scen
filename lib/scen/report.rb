# frozen_string_literal: true

require "cgi"
require "fileutils"
require "json"
require "time"
require_relative "events"
require_relative "result"

module Scen
  class Report
    attr_reader :directory, :results, :run_id, :started_at, :finished_at

    def initialize(root: ".scen/runs")
      timestamp = Time.now.utc.strftime("%Y%m%d-%H%M%S")
      @directory = File.expand_path(File.join(root, "#{timestamp}-#{Process.pid}"))
      @run_id = File.basename(directory)
      @started_at = Time.now.utc
      @finished_at = nil
      @run_status = nil
      @results = []
      @events = []
      %w[logs events artifacts].each { |name| FileUtils.mkdir_p(File.join(directory, name)) }
      record_event("run_started")
    end

    def log_path_for(index, scenario_path)
      File.join(directory, "logs", file_basename(index, scenario_path) + ".log")
    end

    def event_path_for(index, scenario_path)
      File.join(directory, "events", file_basename(index, scenario_path) + ".jsonl")
    end

    def artifacts_path_for(index, scenario_path)
      File.join(directory, "artifacts", file_basename(index, scenario_path))
    end

    def record_event(event, **attributes)
      @events << {
        schema_version: Events::SCHEMA_VERSION,
        run_id: run_id,
        event: event.to_s,
        timestamp: Time.now.utc.iso8601(6)
      }.merge(attributes)
    end

    def add(result)
      results << result
      child_events, parse_errors = EventCollector.read(result.events_path)
      @events.concat(child_events)
      parse_errors.each { |message| record_event("event_parse_error", file: result.path, message: message) }
      write
    end

    def finish(status: nil)
      return if finished_at

      @finished_at = Time.now.utc
      @run_status = status&.to_sym || (successful? ? :passed : :failed)
      record_event("run_finished", status: @run_status.to_s)
      write
    end

    def successful?
      results.all?(&:passed?) &&
        results.none? { |result| result.scenarios.any?(&:failed?) }
    end

    def summary
      {
        files: counts(results.map(&:status)),
        scenarios: counts(results.flat_map(&:scenarios).map(&:status)),
        steps: counts(results.flat_map(&:scenarios).flat_map(&:steps).map(&:status))
      }
    end

    def status
      @run_status || (successful? ? :passed : :failed)
    end

    def write
      write_markdown
      write_json
      write_junit
      write_events
    end

    private

    def file_basename(index, scenario_path)
      basename = File.basename(scenario_path).sub(/\.scen\.rb\z/, "")
      safe_name = basename.gsub(/[^A-Za-z0-9_.-]/, "-")
      format("%03d-%s", index + 1, safe_name)
    end

    def counts(statuses)
      normalized = statuses.map(&:to_sym)
      {
        total: normalized.length,
        passed: normalized.count(:passed),
        failed: normalized.count(:failed),
        pending: normalized.count(:pending),
        skipped: normalized.count(:skipped),
        timed_out: normalized.count(:timed_out),
        interrupted: normalized.count(:interrupted),
        error: normalized.count(:error)
      }
    end

    def relative_path(path)
      return nil unless path

      path.delete_prefix("#{directory}/")
    end

    def display_path(path)
      expanded = File.expand_path(path)
      expanded.delete_prefix("#{Dir.pwd}/")
    rescue StandardError
      path
    end

    def json_document
      {
        schema_version: 1,
        run: {
          id: run_id,
          status: status.to_s,
          started_at: started_at.iso8601(6),
          finished_at: finished_at&.iso8601(6),
          duration_ms: (((finished_at || Time.now.utc) - started_at) * 1000).round,
          scen_version: (defined?(Scen::VERSION) ? Scen::VERSION : nil),
          ruby_version: RUBY_VERSION,
          platform: RUBY_PLATFORM
        },
        summary: summary,
        files: results.map do |result|
          result.to_h(directory: directory).merge(path: display_path(result.path))
        end,
        artifacts: artifact_files
      }
    end

    def artifact_files
      Dir.glob(File.join(directory, "artifacts", "**", "*")).select { |path| File.file?(path) }
         .map { |path| relative_path(path) }
         .sort
    end

    def write_json
      File.write(File.join(directory, "report.json"), JSON.pretty_generate(json_document) + "\n")
    end

    def write_events
      events = @events.sort_by { |event| event[:timestamp] || event["timestamp"] || "" }
      File.write(File.join(directory, "events.jsonl"), events.map { |event| JSON.generate(event) }.join("\n") + "\n")
    end

    def write_markdown
      summary_data = summary
      lines = [
        "# Scen execution report",
        "",
        "**Status:** #{status.to_s.upcase}",
        "",
        "- Run ID: #{run_id}",
        "- Started: #{started_at.iso8601} UTC",
        "- Finished: #{finished_at&.iso8601 || "in progress"}",
        "- Duration: #{format("%.2f", ((finished_at || Time.now.utc) - started_at))}s",
        "",
        "## Summary",
        "",
        "| Unit | Total | Passed | Failed | Errors | Pending | Skipped | Timed out | Interrupted |",
        "|---|---:|---:|---:|---:|---:|---:|---:|---:|"
      ]
      %i[files scenarios steps].each do |unit|
        values = summary_data.fetch(unit)
        lines << "| #{unit.to_s.capitalize} | #{values[:total]} | #{values[:passed]} | #{values[:failed]} | #{values[:error]} | #{values[:pending]} | #{values[:skipped]} | #{values[:timed_out]} | #{values[:interrupted]} |"
      end

      lines.concat(["", "## Scenario files", "",
                    "| File | Result | Duration | Scenarios | Exit status | Log |",
                    "|---|---|---:|---:|---:|---|"])
      results.each do |result|
        log = relative_path(result.log_path)
        lines << "| #{display_path(result.path)} | **#{result.status.to_s.upcase}** | #{format("%.2f", result.duration)}s | #{result.scenarios.length} | #{result.exit_code.nil? ? "—" : result.exit_code} | [log](#{log}) |"
      end

      file_errors = results.select { |result| result.error && result.scenarios.empty? }
      unless file_errors.empty?
        lines.concat(["", "## Scenario file errors", ""])
        file_errors.each do |result|
          lines << "### #{display_path(result.path)}"
          lines << ""
          lines << "> #{markdown_cell(result.error)}"
          lines << ""
          lines << "- Log: [#{relative_path(result.log_path)}](#{relative_path(result.log_path)})"
          lines << ""
        end
      end

      lines.concat(["", "## Scenarios", "",
                    "| Scenario | Result | Duration | Steps | File |",
                    "|---|---|---:|---:|---|"])
      results.each do |result|
        result.scenarios.each do |scenario|
          lines << "| #{markdown_cell(scenario.description)} | **#{scenario.status.to_s.upcase}** | #{format("%.2f", scenario.duration)}s | #{scenario.steps.length} | #{display_path(result.path)} |"
        end
      end

      lines.concat(["", "## Step details", ""])
      results.each do |result|
        result.scenarios.each do |scenario|
          lines << "### #{markdown_cell(scenario.description)}"
          lines << ""
          lines << "| Step | Result | Duration | Source |"
          lines << "|---|---|---:|---|"
          scenario.steps.each do |step|
            source = step.source_location ? format_location(step.source_location) : "—"
            lines << "| #{markdown_cell(step.description)} | **#{step.status.to_s.upcase}** | #{format("%.2f", step.duration)}s | #{markdown_cell(source)} |"
          end
          lines << "" unless scenario.steps.empty?
        end
      end

      failures = results.flat_map { |result| result.scenarios.map { |scenario| [result, scenario] if scenario.failed? }.compact }
      unless failures.empty?
        lines.concat(["", "## Failures", ""])
        failures.each do |result, scenario|
          failed_step = scenario.steps.find { |step| %i[failed timed_out interrupted error].include?(step.status) }
          lines << "### #{markdown_cell(scenario.description)}"
          lines << ""
          lines << "- Status: **#{scenario.status.to_s.upcase}**"
          lines << "- Duration: #{format("%.2f", scenario.duration)}s"
          lines << "- Source: #{format_location(scenario.source_location)}" if scenario.source_location
          lines << "- Failed step: #{markdown_cell(failed_step.description)}" if failed_step
          error = failed_step&.error || scenario.error
          if error
            error_class = error["class"] || error[:class] || "Error"
            error_message = error["message"] || error[:message] || "No error message"
            lines << "- Exception: #{error_class}"
            lines << ""
            error_message.to_s.each_line { |line| lines << "> #{markdown_cell(line.chomp)}" }
          end
          if failed_step&.source_location
            lines << "- Step source: #{format_location(failed_step.source_location)}"
          end
          if result.artifacts_dir
            artifact_root = relative_path(result.artifacts_dir)
            Array(error && (error["artifacts"] || error[:artifacts])).each do |artifact|
              artifact_path = File.join(artifact_root, artifact["path"] || artifact[:path])
              description = artifact["description"] || artifact[:description] || artifact_path
              lines << "- Artifact: [#{description}](#{artifact_path})"
            end
          end
          lines << "- Full log: [#{relative_path(result.log_path)}](#{relative_path(result.log_path)})"
          lines << ""
        end
      end

      lines.concat(["", "## Machine-readable results", "",
                    "- JSON: [report.json](report.json)",
                    "- JUnit: [junit.xml](junit.xml)",
                    "- Event stream: [events.jsonl](events.jsonl)", ""])
      File.write(File.join(directory, "report.md"), lines.join("\n"))
    end

    def markdown_cell(value)
      value.to_s.gsub("|", "\\|").gsub("\n", " ")
    end

    def format_location(location)
      return location.to_s unless location.is_a?(Hash)

      path = location["path"] || location[:path]
      line = location["line"] || location[:line]
      line ? "#{path}:#{line}" : path.to_s
    end

    def write_junit
      scenarios = results.flat_map { |result| result.scenarios.map { |scenario| [result, scenario] } }
      fallback_files = results.select { |result| result.scenarios.empty? && !result.passed? && !result.skipped? }
      skipped_files = results.select { |result| result.scenarios.empty? && result.skipped? }
      tests = scenarios.length + fallback_files.length + skipped_files.length
      failures = scenarios.count { |_file, scenario| scenario.status == :failed }
      errors = scenarios.count { |_file, scenario| %i[timed_out interrupted error].include?(scenario.status) } + fallback_files.count
      skipped = scenarios.count { |_file, scenario| %i[pending skipped].include?(scenario.status) } +
                skipped_files.length
      duration = results.sum(&:duration)

      lines = [
        %(<?xml version="1.0" encoding="UTF-8"?>),
        %(<testsuite name="scen" tests="#{tests}" failures="#{failures}" errors="#{errors}" skipped="#{skipped}" time="#{format("%.3f", duration)}">)
      ]

      scenarios.each do |file, scenario|
        lines << %(  <testcase classname="#{xml(display_path(file.path))}" name="#{xml(scenario.description)}" time="#{format("%.3f", scenario.duration)}">)
        case scenario.status
        when :failed
          error = scenario.steps.find { |step| step.status == :failed }&.error || scenario.error || {}
          lines << %(    <failure type="#{xml(error["class"] || "Failure")}" message="#{xml(error["message"] || "Scenario failed")}">#{xml(error["message"] || "Scenario failed")}</failure>)
        when :pending, :skipped
          lines << %(    <skipped message="#{xml(scenario.status.to_s)}"/>)
        when :timed_out, :interrupted, :error
          message = scenario.error && (scenario.error["message"] || scenario.error[:message])
          lines << %(    <error type="#{xml(scenario.status.to_s)}" message="#{xml(message || scenario.status.to_s)}">#{xml(message || scenario.status.to_s)}</error>)
        end
        lines << "  </testcase>"
      end

      fallback_files.each do |file|
        lines << %(  <testcase classname="#{xml(display_path(file.path))}" name="scenario file execution" time="#{format("%.3f", file.duration)}">)
        lines << %(    <error type="#{xml(file.status.to_s)}" message="#{xml(file.error || "Scenario file did not complete successfully")}">#{xml(file.error || "See #{relative_path(file.log_path)}")}</error>)
        lines << "  </testcase>"
      end

      skipped_files.each do |file|
        lines << %(  <testcase classname="#{xml(display_path(file.path))}" name="scenario file skipped" time="0.000">)
        lines << %(    <skipped message="Skipped by fail-fast"/>)
        lines << "  </testcase>"
      end

      lines << "</testsuite>"
      File.write(File.join(directory, "junit.xml"), lines.join("\n") + "\n")
    end

    def xml(value)
      CGI.escapeHTML(value.to_s)
    end
  end
end
