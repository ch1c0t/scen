# frozen_string_literal: true

require "json"

module Scen
  class StepResult
    attr_reader :id, :description, :status, :duration, :source_location, :error,
                :started_at, :finished_at

    def initialize(id:, description:, status:, duration: 0.0, source_location: nil,
                   error: nil, started_at: nil, finished_at: nil)
      @id = id
      @description = description
      @status = status.to_sym
      @duration = duration.to_f
      @source_location = source_location
      @error = error
      @started_at = started_at
      @finished_at = finished_at
    end

    def duration_ms
      (duration * 1000).round
    end

    def to_h
      {
        id: id, description: description, status: status.to_s,
        duration_ms: duration_ms, source_location: source_location,
        started_at: started_at, finished_at: finished_at, error: error
      }
    end
  end

  class ScenarioResult
    attr_reader :id, :description, :status, :duration, :source_location,
                :started_at, :finished_at, :steps, :error, :activity

    def initialize(id:, description:, status:, duration: 0.0, source_location: nil,
                   started_at: nil, finished_at: nil, steps: [], error: nil, activity: [])
      @id = id
      @description = description
      @status = status.to_sym
      @duration = duration.to_f
      @source_location = source_location
      @started_at = started_at
      @finished_at = finished_at
      @steps = steps
      @error = error
      @activity = activity
    end

    def duration_ms
      (duration * 1000).round
    end

    def failed?
      %i[failed timed_out interrupted error].include?(status)
    end

    def to_h
      {
        id: id, description: description, status: status.to_s,
        duration_ms: duration_ms, source_location: source_location,
        started_at: started_at, finished_at: finished_at,
        steps: steps.map(&:to_h), error: error, activity: activity
      }
    end
  end

  # Result for one scenario file (one isolated Ruby/RSpec child process).
  class Result
    attr_reader :path, :status, :exit_code, :duration, :log_path, :error,
                :scenarios, :events_path, :artifacts_dir, :started_at, :finished_at

    def initialize(path:, status:, exit_code:, duration:, log_path:, error: nil,
                   scenarios: [], events_path: nil, artifacts_dir: nil,
                   started_at: nil, finished_at: nil)
      @path = path
      @status = status.to_sym
      @exit_code = exit_code
      @duration = duration.to_f
      @log_path = log_path
      @error = error
      @scenarios = scenarios
      @events_path = events_path
      @artifacts_dir = artifacts_dir
      @started_at = started_at
      @finished_at = finished_at
    end

    def passed?
      status == :passed
    end

    def timed_out?
      status == :timed_out
    end

    def skipped?
      status == :skipped
    end

    def duration_ms
      (duration * 1000).round
    end

    def to_h(directory:)
      {
        path: path,
        status: status.to_s,
        exit_code: exit_code,
        duration_ms: duration_ms,
        started_at: started_at,
        finished_at: finished_at,
        error: error,
        log: relative_path(log_path, directory),
        events: events_path && relative_path(events_path, directory),
        artifacts_directory: artifacts_dir && relative_path(artifacts_dir, directory),
        scenarios: scenarios.map(&:to_h)
      }
    end

    private

    def relative_path(path, directory)
      path.delete_prefix("#{directory}/")
    end
  end

  module EventCollector
    module_function

    def read(path)
      return [[], []] unless path && File.file?(path)

      events = []
      errors = []
      File.foreach(path).with_index(1) do |line, number|
        next if line.strip.empty?

        begin
          events << JSON.parse(line)
        rescue JSON::ParserError => error
          errors << "Invalid event at line #{number}: #{error.message}"
        end
      end
      [events, errors]
    end

    def scenarios(events, file_status:)
      records = {}

      events.each do |event|
        id = event["scenario_id"]
        next unless id

        scenario = (records[id] ||= {
          id: id, description: event["description"] || id,
          status: :running, duration: 0.0, source_location: event["source_location"],
          started_at: nil, finished_at: nil, steps: {}, error: nil, activity: []
        })

        if %w[tui_started text_typed key_pressed terminal_resized pty_capture_started pty_capture_stopped pty_capture_failed pty_output_activity artifact_attached
               expectation_started expectation_passed expectation_failed].include?(event["event"])
          scenario[:activity] << event
        end

        case event["event"]
        when "scenario_started"
          scenario[:description] = event["description"] || scenario[:description]
          scenario[:source_location] = event["source_location"] || scenario[:source_location]
          scenario[:started_at] = event["timestamp"]
        when "scenario_passed", "scenario_failed", "scenario_pending"
          scenario[:status] = event["event"].delete_prefix("scenario_").to_sym
          scenario[:duration] = event.fetch("duration_ms", 0).to_f / 1000
          scenario[:finished_at] = event["timestamp"]
          scenario[:error] = event["error"]
        when "step_started", "step_passed", "step_failed", "step_skipped"
          step_id = event["step_id"]
          next unless step_id

          step = (scenario[:steps][step_id] ||= {
            id: step_id, description: event["description"] || step_id,
            status: :running, duration: 0.0, source_location: event["source_location"],
            started_at: nil, finished_at: nil, error: nil
          })
          step[:description] = event["description"] || step[:description]
          step[:source_location] = event["source_location"] || step[:source_location]

          case event["event"]
          when "step_started"
            step[:started_at] = event["timestamp"]
          else
            step[:status] = event["event"].delete_prefix("step_").to_sym
            step[:duration] = event.fetch("duration_ms", 0).to_f / 1000
            step[:finished_at] = event["timestamp"]
            step[:error] = event["error"]
          end
        end
      end

      records.values.map do |scenario|
        if scenario[:status] == :running
          scenario[:status] = file_status == :timed_out ? :timed_out : :interrupted
        end
        scenario[:steps].each_value do |step|
          next unless step[:status] == :running

          step[:status] = file_status == :timed_out ? :timed_out : :interrupted
          step[:error] ||= { "message" => "Scenario process ended before the step completed." }
        end
        ScenarioResult.new(
          id: scenario[:id], description: scenario[:description], status: scenario[:status],
          duration: scenario[:duration], source_location: scenario[:source_location],
          started_at: scenario[:started_at], finished_at: scenario[:finished_at],
          steps: scenario[:steps].values.map { |step| StepResult.new(**step) },
          error: scenario[:error], activity: scenario[:activity]
        )
      end
    end
  end
end
