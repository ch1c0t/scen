# frozen_string_literal: true

# Copy this file to ./scen/interms.scen.rb in the Interms repository.
# Build ./bin/interms before running the scenario.

require "scen/rspec"

RSpec.describe "Interms interactive acceptance" do
  scenario "starts, switches between, and closes shell sessions" do
    step "start the actual Interms CLI in a pseudo-terminal" do
      @terminal = tui(name: "interms", columns: 100, rows: 32)
      @terminal.start([ENV.fetch("INTERMS_BIN", "./bin/interms")])
      @terminal.wait_until(timeout: 5) { !@terminal.screen.strip.empty? }
    end

    step "execute a command in the initial shell" do
      @terminal.submit("printf 'INTERMS_FIRST_SESSION\\n'")
      @terminal.expect_visible("INTERMS_FIRST_SESSION")
    end

    step "create a second shell with Ctrl+Space then a" do
      @terminal.press("C-Space", "a")
      @terminal.submit("printf 'INTERMS_SECOND_SESSION\\n'")
      @terminal.expect_visible("INTERMS_SECOND_SESSION")
    end

    step "open and close the session list" do
      @terminal.press("C-Space", "l")
      @terminal.expect_visible("AVAILABLE SESSIONS", "shell", "shell-2")
      @terminal.press("Escape")
      @terminal.expect_visible("INTERMS_SECOND_SESSION")
    end

    step "switch to the previous shell and verify output is retained" do
      @terminal.press("C-Space", "p")
      @terminal.expect_visible("INTERMS_FIRST_SESSION")
      @terminal.expect_not_visible("INTERMS_SECOND_SESSION")
    end

    step "switch to the next shell and verify output is retained" do
      @terminal.press("C-Space", "n")
      @terminal.expect_visible("INTERMS_SECOND_SESSION")
    end

    step "resize the terminal" do
      @terminal.resize(columns: 120, rows: 40)
      expect(@terminal.alive?).to be(true)
    end

    step "quit Interms and wait for its PTY process to exit" do
      @terminal.press("C-Space", "q")
      @terminal.wait_for_exit(timeout: 5)
    end
  end
end
