# Scenario authoring guide

## File layout

Put acceptance scenarios in scen/ using the *.scen.rb suffix. Nested
directories are supported.

## TUI session lifecycle

Use tui or its alias terminal from within a scenario step:

    RSpec.describe "a terminal application" do
      scenario "accepts input" do
        step "launch" do
          @app = tui(name: "my-app")
          @app.start(["./bin/my-app", "--interactive"])
          @app.expect_visible("Ready")
        end

        step "send a command" do
          @app.submit("status")
          @app.expect_visible("All systems operational")
        end
      end
    end

The scenario executor cleans up all TUI sessions even when an assertion fails.
Use --keep to preserve sessions for diagnosis. The runner prints the private
Tmux socket and an attach command.

start accepts argv arrays (recommended) or shell command strings. Use cwd:
and env: to control the child process. Each TUI session runs in a dedicated
Tmux session. screen captures the visible screen, and screen(history: true)
also includes scrollback.

## Synchronization

Prefer expect_visible, expect_not_visible, wait_until, and wait_for_exit to
fixed sleeps. The methods poll at short intervals and include captured screen
content in failed expectations.

## Interactive runs

scen --show attaches a Tmux client to the current scenario's TUI. Use
--step-delay 0.8 to slow down the sequence. The runner updates the Tmux status
line for each step and pass/fail result.

The mode requires a real terminal and tmux installed on the host. It creates
a private socket so existing Tmux sessions and configuration are not altered.


## Reports and diagnostic artifacts

Every run writes report.md, report.json, junit.xml, and events.jsonl under
.scen/runs/<run-id>/. The Markdown report is intended for people; report.json
is the versioned data contract; JUnit XML is intended for CI test-result
consumers; and events.jsonl records timestamped run, scenario, and step
lifecycle events.

The report counts files, scenarios, and steps separately. When a step fails,
remaining declared steps are recorded as skipped. A TUI expectation failure
captures screen.txt, screen.raw.txt, scrollback.txt (when available), and
metadata.json before Tmux cleanup. Artifact metadata records the executable
name and environment variable names, but not command arguments or environment
values.
