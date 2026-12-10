# frozen_string_literal: true

RSpec.describe Scen::Runner do
  it "discovers scenario files recursively and ignores ordinary Ruby files" do
    Dir.mktmpdir("scen-discovery") do |directory|
      FileUtils.mkdir_p(File.join(directory, "nested"))
      File.write(File.join(directory, "first.scen.rb"), "# first")
      File.write(File.join(directory, "nested", "second.scen.rb"), "# second")
      File.write(File.join(directory, "nested", "ordinary_spec.rb"), "# not a scenario")

      runner = described_class.new(directory: directory, report_root: File.join(directory, "runs"), output: StringIO.new)
      expect(runner.discover.map { |path| File.basename(path) }).to eq(["first.scen.rb", "second.scen.rb"])
    end
  end

  it "runs each scenario file in a separate RSpec process and lists each in the report" do
    Dir.mktmpdir("scen-runner") do |directory|
      scenario_dir = File.join(directory, "scen")
      FileUtils.mkdir_p(scenario_dir)
      marker = File.join(directory, "pids.txt")
      previous_marker = ENV["SCEN_TEST_PIDS"]
      ENV["SCEN_TEST_PIDS"] = marker

      %w[first second].each do |name|
        File.write(File.join(scenario_dir, "#{name}.scen.rb"), <<~RUBY)
          require "scen/rspec"
          RSpec.describe "#{name}" do
            scenario "works" do
              step "record process" do
                File.open(ENV.fetch("SCEN_TEST_PIDS"), "a") { |file| file.puts(Process.pid) }
              end
            end
          end
        RUBY
      end

      runner = described_class.new(directory: scenario_dir, report_root: File.join(directory, "runs"), output: StringIO.new)
      expect(runner.run).to eq(0)
      pids = File.readlines(marker).map(&:to_i)
      expect(pids.length).to eq(2)
      expect(pids.uniq.length).to eq(2)

      report = File.read(File.join(runner.report.directory, "report.md"))
      expect(report).to include("first.scen.rb", "second.scen.rb", "PASSED")
    ensure
      ENV["SCEN_TEST_PIDS"] = previous_marker
    end
  end

  it "enforces scenario timeouts" do
    Dir.mktmpdir("scen-timeout") do |directory|
      scenario_dir = File.join(directory, "scen")
      FileUtils.mkdir_p(scenario_dir)
      File.write(File.join(scenario_dir, "slow.scen.rb"), <<~RUBY)
        require "scen/rspec"
        RSpec.describe "slow" do
          scenario "never completes" do
            step "sleep" do
              sleep 10
            end
          end
        end
      RUBY

      runner = described_class.new(directory: scenario_dir, timeout: 1.0,
                                   report_root: File.join(directory, "runs"), output: StringIO.new)
      expect(runner.run).to eq(1)
      result = runner.report.results.first
      diagnostic = File.read(result.log_path)
      expect(result.status).to eq(:timed_out), "Expected timeout; exit=#{result.exit_code.inspect}\n#{diagnostic}"
      expect(File.read(File.join(runner.report.directory, "report.md"))).to include("TIMED_OUT")
    end
  end

  it "lists scenarios skipped after fail-fast stops the run" do
    Dir.mktmpdir("scen-fail-fast") do |directory|
      scenario_dir = File.join(directory, "scen")
      FileUtils.mkdir_p(scenario_dir)
      File.write(File.join(scenario_dir, "a.scen.rb"), 'raise "scenario load failure"')
      File.write(File.join(scenario_dir, "b.scen.rb"), "# should be skipped")

      runner = described_class.new(directory: scenario_dir, fail_fast: true,
                                   report_root: File.join(directory, "runs"), output: StringIO.new)
      expect(runner.run).to eq(1)
      report = File.read(File.join(runner.report.directory, "report.md"))
      expect(report).to include("a.scen.rb", "b.scen.rb", "SKIPPED")
    end
  end

  it "reports an empty scenario directory as failure" do
    Dir.mktmpdir("scen-empty") do |directory|
      runner = described_class.new(directory: directory, report_root: File.join(directory, "runs"), output: StringIO.new)
      expect(runner.run).to eq(1)
    end
  end

  it "aggregates individual scenario and step results from each scenario file" do
    Dir.mktmpdir("scen-structured-report") do |directory|
      scenario_dir = File.join(directory, "scen")
      FileUtils.mkdir_p(scenario_dir)
      File.write(File.join(scenario_dir, "acceptance.scen.rb"), <<~'RUBY')
        require "scen/rspec"

        RSpec.describe "structured acceptance" do
          scenario "works" do
            step "first successful action" do
              File.write(ENV.fetch("SCEN_TEST_MARKER"), "passed")
            end
          end

          scenario "fails with useful step information" do
            step "the failing action" do
              Scen::Events.emit(
                "key_pressed", scenario_id: ENV.fetch("SCEN_CURRENT_SCENARIO_ID"),
                session: "test-terminal", keys: ["C-Space"]
              )
              raise Scen::TUI::ExpectationError.new(
                "sentinel failure", expected: ["READY"], actual: "Loading screen",
                session_name: "test-terminal", timeout: 2.0, process_alive: true,
                pane: { "pid" => 42 }
              )
            end

            step "the action that must not run" do
              raise "this step should be reported as skipped"
            end
          end
        end
      RUBY

      marker = File.join(directory, "marker")
      previous_marker = ENV["SCEN_TEST_MARKER"]
      ENV["SCEN_TEST_MARKER"] = marker
      output = StringIO.new
      runner = described_class.new(
        directory: scenario_dir,
        report_root: File.join(directory, "runs"),
        output: output
      )

      expect(runner.run).to eq(1)
      summary = runner.report.summary
      expect(summary[:files].values_at(:total, :failed)).to eq([1, 1])
      expect(summary[:scenarios].values_at(:total, :passed, :failed)).to eq([2, 1, 1])
      expect(summary[:steps].values_at(:total, :passed, :failed, :skipped)).to eq([3, 1, 1, 1])
      expect(output.string).to match(/^  Steps: /)

      scenario_log = File.read(runner.report.results.first.log_path)
      expect(scenario_log).to include(
        "SCENARIO  structured acceptance works\n",
        "  STEP  first successful action\n"
      )
      expect(scenario_log).to match(/^  PASS  first successful action /)
      expect(scenario_log).to include("  SCENARIO PASS  structured acceptance works\n")
      expect(scenario_log).to include("  STEP  the failing action\n")
      expect(scenario_log).to match(/^  FAIL  the failing action /)
      expect(scenario_log).to include("  SKIP  the action that must not run (not run after a preceding step failed)\n")
      expect(scenario_log).to include("  SCENARIO FAIL  structured acceptance fails with useful step information:")

      report_json = JSON.parse(File.read(File.join(runner.report.directory, "report.json")))
      expect(report_json.fetch("schema_version")).to eq(1)
      expect(report_json.dig("summary", "scenarios", "failed")).to eq(1)
      expect(report_json.dig("files", 0, "scenarios", 1, "steps", 1, "status")).to eq("skipped")
      expect(report_json.dig("files", 0, "scenarios", 1, "activity", 0, "keys")).to eq(["C-Space"])
      expect(report_json.dig("files", 0, "scenarios", 1, "steps", 0, "error", "failure_kind"))
        .to eq("expectation_timeout")
      expect(report_json.dig("files", 0, "scenarios", 1, "steps", 0, "error", "expectation", "actual"))
        .to eq("Loading screen")

      markdown = File.read(File.join(runner.report.directory, "report.md"))
      expect(markdown).to include("works", "fails with useful step information",
                                  "the action that must not run", "sentinel failure",
                                  "TUI activity", "pressed C-Space in test-terminal",
                                  "Terminal expectation", "READY", "Loading screen")
      step_details = markdown.split("## Scenario steps\n", 2).fetch(1).split("\n## Failures", 2).fetch(0)
      expect(step_details).to include(
        "### structured acceptance works\n\n  - **SCENARIO PASSED**",
        "  - **STEP PASSED** first successful action",
        "### structured acceptance fails with useful step information\n\n  - **SCENARIO FAILED**",
        "  - **STEP FAILED** the failing action",
        "  - **STEP SKIPPED** the action that must not run"
      )

      junit = File.read(File.join(runner.report.directory, "junit.xml"))
      expect(junit).to include('tests="2"', 'failures="1"', "sentinel failure", "READY", "Loading screen")

      events = File.readlines(File.join(runner.report.directory, "events.jsonl"))
                    .map { |line| JSON.parse(line) }
      expect(events.map { |event| event.fetch("event") }).to include(
        "scenario_started", "step_started", "step_failed", "step_skipped", "scenario_failed", "run_finished"
      )
    ensure
      ENV["SCEN_TEST_MARKER"] = previous_marker
    end
  end

end
