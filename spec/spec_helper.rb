# frozen_string_literal: true

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "scen"
require "scen/rspec"
require "tmpdir"
require "stringio"
require "fileutils"
require "json"
