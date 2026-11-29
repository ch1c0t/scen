# frozen_string_literal: true

require "fileutils"

module Scen
  class Report
    attr_reader :directory, :results

    def initialize(root: ".scen/runs")
      timestamp = Time.now.utc.strftime("%Y%m%d-%H%M%S")
      @directory = File.expand_path(File.join(root, "#{timestamp}-#{Process.pid}"))
      FileUtils.mkdir_p(File.join(directory, "logs"))
      @results = []
    end

    def log_path_for(index, scenario_path)
      basename = File.basename(scenario_path).sub(/\.scen\.rb\z/, "")
      safe_name = basename.gsub(/[^A-Za-z0-9_.-]/, "-")
      File.join(directory, "logs", format("%03d-%s.log", index + 1, safe_name))
    end

    def add(result)
      results << result
      write
    end

    def write
      lines = [
        "# Scenario run report",
        "",
        "- Started: #{File.basename(directory).split('-').first(2).join(' ')} UTC",
        "- Scenarios: #{results.length}",
        "- Passed: #{results.count(&:passed?)}",
        "- Failed: #{results.count { |result| !result.passed? && !result.skipped? }}",
        "- Skipped: #{results.count(&:skipped?)}",
        "",
        "| Scenario | Result | Duration | Exit status | Log |",
        "|---|---:|---:|---:|---|"
      ]
      results.each do |result|
        relative_log = result.log_path.delete_prefix("#{directory}/")
        lines << "| `#{result.path}` | **#{result.status.to_s.upcase}** | #{format('%.2f', result.duration)}s | #{result.exit_code.nil? ? '—' : result.exit_code} | [`#{relative_log}`](#{relative_log}) |"
      end
      lines << ""
      File.write(File.join(directory, "report.md"), lines.join("\n"))
    end
  end
end
