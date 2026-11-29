# frozen_string_literal: true

require_relative "lib/scen/version"

Gem::Specification.new do |spec|
  spec.name = "scen"
  spec.version = Scen::VERSION
  spec.authors = ["ch1c0t"]
  spec.summary = "RSpec-based end-to-end scenario runner for terminal applications"
  spec.description = "Run isolated Ruby/RSpec acceptance scenarios and drive TUIs through private tmux pseudo-terminals."
  spec.homepage = "https://github.com/ch1c0t/scen"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.1"
  spec.files = Dir["lib/**/*.rb", "bin/*", "README.md", "LICENSE", "docs/**/*.md", "examples/**/*.rb"]
  spec.bindir = "bin"
  spec.executables = ["scen"]
  spec.require_paths = ["lib"]
  spec.add_dependency "rspec", ">= 3.12", "< 4"
end
