# frozen_string_literal: true

require_relative "scen/version"
require_relative "scen/errors"
require_relative "scen/events"
require_relative "scen/artifacts"
require_relative "scen/tui"

module Scen
  class << self
    def show?
      ENV["SCEN_SHOW"] == "1"
    end

    def keep?
      ENV["SCEN_KEEP"] == "1"
    end

    def step_delay
      Float(ENV.fetch("SCEN_STEP_DELAY", show? ? "0.5" : "0"))
    rescue ArgumentError
      0.0
    end
  end
end

require_relative "scen/runner"
