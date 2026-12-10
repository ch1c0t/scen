# scen

RSpec-based end-to-end scenario runner for terminal applications.

scen lets you write acceptance tests in Ruby for TUIs implemented in any
language. RSpec provides the scenario DSL and matchers; Tmux provides a real
pseudo-terminal, keyboard input, screen capture, resizing, and isolated TUI
sessions.

## Requirements

- Ruby 3.4 or newer.
- Tmux on the acceptance-test host.

The CI matrix covers the minimum supported Ruby (3.4) and the current stable
major release (4.0).

## Installation

Add the gem to the test bundle:

    group :test do
      gem "scen"
    end

Install tmux on the acceptance-test host, then run:

    bundle install

## Write a scenario

Create scen/interms.scen.rb:

    require "scen/rspec"

    RSpec.describe "Interms acceptance" do
      scenario "manages multiple interactive shells" do
        step "start the real Interms executable" do
          @terminal = tui(name: "interms", columns: 100, rows: 32)
          @terminal.start(["./bin/interms"])
          @terminal.wait_until(timeout: 5) { !@terminal.screen.strip.empty? }
        end

        step "run a command in the first shell" do
          @terminal.submit("printf 'FIRST_SESSION_MARKER\\n'")
          @terminal.expect_visible("FIRST_SESSION_MARKER")
        end

        step "create a second shell" do
          @terminal.press("C-Space", "a")
          @terminal.submit("printf 'SECOND_SESSION_MARKER\\n'")
          @terminal.expect_visible("SECOND_SESSION_MARKER")
        end

        step "switch back and verify output is retained" do
          @terminal.press("C-Space", "p")
          @terminal.expect_visible("FIRST_SESSION_MARKER")
          @terminal.expect_not_visible("SECOND_SESSION_MARKER")
        end

        step "switch forward to the second shell" do
          @terminal.press("C-Space", "n")
          @terminal.expect_visible("SECOND_SESSION_MARKER")
        end

        step "quit cleanly" do
          @terminal.press("C-Space", "q")
          @terminal.wait_for_exit(timeout: 5)
        end
      end
    end

A scenario is one RSpec example. Its ordered step blocks run inside the same
example instance, so instance variables and RSpec let values persist between
steps. A failed step fails the scenario and prevents later steps from running.

## Run scenarios

    bundle exec scen

By default, scen recursively discovers ./scen/**/*.scen.rb. Select another
directory with --directory:

    bundle exec scen --directory ./acceptance

Options:

- --show: attach to the scenario TUI and display it while it runs.
- --step-delay SECONDS: pause between steps (0.5s by default with --show).
- --timeout SECONDS: per-scenario timeout (default 300; 0 disables it).
- --keep: keep Tmux sessions after a scenario for debugging.
- --fail-fast: stop after the first failure and report remaining scenarios skipped.
- --list: list discovered scenario files.
- --help: show all options.

For an interactive run:

    bundle exec scen --show --step-delay 0.8

--show creates one run-scoped session on the default Tmux server. Each TUI
created by a scenario gets its own window in that session. When Scen is run
inside Tmux, it switches the current client into the run session and restores
the original pane when the run finishes. Outside Tmux, it attaches a client to
the same default server. It never kills the user's Tmux server or other
sessions. Headless runs continue to use a private server for isolation.

The application owns the terminal screen; scenario progress appears in the
status line. The test process streams output when not in show mode.

Live output keeps scenario headings at the left edge and indents step lines,
step results, and scenario outcomes by two spaces. The Markdown report uses the
same hierarchy, grouping each scenario's result and step summaries beneath its
heading.

When `--show` is used, omitting `columns:` and `rows:` makes a TUI use the
current Tmux pane dimensions (or the attached terminal dimensions when Scen is
run outside Tmux). Such windows track the attached client's size as it changes.
Explicit dimensions are honored. Headless runs retain the deterministic default
of 100 columns by 32 rows.

Each scenario file runs in its own Ruby process, while individual RSpec
examples are reported as scenarios. A run creates .scen/runs/<run-id>/ with:

- report.md: human-readable file, scenario, step, and failure summaries.
- report.json: versioned structured results with per-scenario and per-step data.
- junit.xml: one JUnit testcase per scenario (plus file-level infrastructure errors).
- events.jsonl: timestamped JSON Lines lifecycle events.
- logs/: combined stdout/stderr log for each scenario file.
- artifacts/: terminal snapshots, pane metadata, and a process-name tree
  captured when a TUI expectation fails.

The report distinguishes scenario files from scenarios and steps. A failed step
also records later steps as skipped, so the report explains where execution
stopped. Failed terminal expectations include structured expected/actual data,
timeout classification, process state, exception causes, and artifact links.
The artifacts include compact and unmodified screen captures, ANSI-preserving
captures, the alternate buffer, scrollback, Tmux pane metadata, process details,
TTY settings, and (when enabled) raw pane output. Process snapshots include
command names and process state, but not full argv or arbitrary environment
values.

The JSON scenario records and event stream also include a TUI activity timeline:
session starts, key presses, text lengths, resizes, content-free PTY output byte
counts, alternate-screen transitions, and expectation outcomes. Neither typed
text nor terminal output text is written to the activity timeline.

## TUI API

    terminal = tui(name: "my-app", columns: 100, rows: 32, capture_output: true)
    terminal.start(["./bin/my-app", "--interactive"], cwd: Dir.pwd,
                   env: {"APP_ENV" => "test"})

    terminal.type("some text")              # literal text
    terminal.press("C-C", "Enter")          # Tmux key names
    terminal.submit("help")                 # type text and press Enter
    terminal.screen                         # visible screen
    terminal.screen(history: true)          # include scrollback
    terminal.expect_visible("Ready", "OK")  # poll until all strings appear
    terminal.expect_not_visible("Error")
    terminal.resize(columns: 120, rows: 40)
    terminal.alive?
    terminal.wait_for_exit(timeout: 5)
    terminal.stop

Use `SCEN_CAPTURE_PTY=1 bundle exec scen` to enable raw output capture
for every session. Capture is opt-in because pane output may contain secrets.
Scenario code can preserve temporary diagnostics with `attach_file(path, name:)`
or `attach_text(content, name:)`; files are copied immediately into the report
and linked from the failure activity. Attachments are limited to 5 MiB by default.

Use argv arrays with start (recommended) to avoid shell quoting. Intentional
shell command strings are also accepted. Screen expectations include the
captured screen in failure messages. Prefer polling expectations to fixed
sleeps.

See examples/interms.scen.rb for an acceptance scenario targeting the actual
Interms CLI and its Ctrl+Space hotkeys. See docs/design/execution-flow.md for
the method dependency map and process lifecycle.

## Development

    bundle install
    bundle exec rake
