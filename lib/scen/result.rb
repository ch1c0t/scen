# frozen_string_literal: true

module Scen
  class Result
    attr_reader :path, :status, :exit_code, :duration, :log_path, :error

    def initialize(path:, status:, exit_code:, duration:, log_path:, error: nil)
      @path = path
      @status = status
      @exit_code = exit_code
      @duration = duration
      @log_path = log_path
      @error = error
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
  end
end
