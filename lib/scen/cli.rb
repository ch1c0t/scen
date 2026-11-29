# frozen_string_literal: true

require "optparse"
require_relative "../scen"
require_relative "runner"

module Scen
  class CLI
    DEFAULTS = {
      directory: "./scen",
      show: false,
      timeout: Runner::DEFAULT_TIMEOUT,
      keep: false,
      fail_fast: false,
      step_delay: nil,
      list: false
    }.freeze

    def self.start(arguments)
      new.start(arguments)
    end

    def start(arguments)
      options = DEFAULTS.dup
      parser = OptionParser.new do |opts|
        opts.banner = "Usage: scen [options] [scenario.scen.rb ...]"
        opts.on("-d", "--directory DIR", "Scenario directory (default: ./scen)") { |value| options[:directory] = value }
        opts.on("--show", "Attach to the scenario TUI while it runs") { options[:show] = true }
        opts.on("--step-delay SECONDS", Float, "Pause after each step") { |value| options[:step_delay] = value }
        opts.on("--timeout SECONDS", Float, "Per-scenario timeout; 0 disables it") { |value| options[:timeout] = value }
        opts.on("--keep", "Keep Tmux sessions for debugging") { options[:keep] = true }
        opts.on("--fail-fast", "Stop after the first failure and mark remaining scenarios skipped") { options[:fail_fast] = true }
        opts.on("--list", "List discovered scenario files") { options[:list] = true }
        opts.on("-h", "--help", "Show this help") do
          puts opts
          return 0
        end
        opts.on("--version", "Show version") do
          puts "scen #{VERSION}"
          return 0
        end
      end

      paths = parser.parse!(arguments)
      if options[:list]
        runner = Runner.new(**options.reject { |key, _| key == :list })
        discovered = paths.empty? ? runner.discover : paths
        puts discovered
        return discovered.empty? ? 1 : 0
      end

      Runner.new(**options.reject { |key, _| key == :list }).run(paths)
    rescue OptionParser::ParseError, ConfigurationError, ArgumentError => error
      warn "scen: #{error.message}"
      warn "Try 'scen --help' for usage."
      2
    end
  end
end
