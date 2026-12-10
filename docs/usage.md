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
Tmux session. Omit `columns:` and `rows:` to let `--show` use the full size
of the attached Tmux client; Scen tracks the actual pane dimensions and lets
Tmux resize the window with the client. Explicit dimensions remain fixed.
Headless sessions default to 100x32. screen and visible_screen capture the
buffer currently displayed.
screen(alternate: true) asks Tmux for its separate alternate buffer, which can
be the saved, inactive buffer while a full-screen application is running.
screen(history: true) also includes scrollback. Raw pane output can be recorded with `tui(capture_output: true)`
or by setting `SCEN_CAPTURE_PTY=1` for the run. This uses tmux `pipe-pane` and
stores the byte stream as `pty-output.bin` on a failed terminal expectation; the
UTF-8-scrubbed companion is `pty-output.txt`. Capture is opt-in because terminal
output may contain credentials or other sensitive data.

## Synchronization

Prefer expect_visible, expect_not_visible, wait_until, and wait_for_exit to
fixed sleeps. The methods poll at short intervals and include captured screen
content in failed expectations.

## Interactive runs

scen --show attaches a Tmux client to the current scenario's TUI. Use
--step-delay 0.8 to slow down the sequence. The runner updates the Tmux status
line for each step and pass/fail result.

The mode requires a real terminal and tmux installed on the host. It uses a
run-scoped session on the default Tmux server, leaving the user's other
sessions intact. When run from inside Tmux, it switches the current client
into Scen and restores the original pane at the end.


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

Scenario code can preserve temporary diagnostic files before teardown:

    attach_file(File.join(config_dir, "zshrc"), name: "zshrc.txt")
    attach_text(stderr, name: "interms.stderr.txt")

Attachments are copied immediately into the current scenario report and linked
from the Markdown failure activity. File attachments are limited to 5 MiB by
default (`max_bytes:` can change the limit). Attach only data that is safe to
store in the report; redact secrets before attaching.


## Failure diagnostics and activity trace

A failed terminal expectation records the expectation type, expected strings,
actual screen, timeout, session liveness, and available Tmux pane metadata in
the structured error payload. Exception cause chains are preserved in JSON and
shown in Markdown and JUnit failure details.

The artifacts for a TUI expectation failure include:

- `screen.txt`: whitespace-compacted visible screen.
- `screen.raw.txt`: unmodified text returned by tmux for that screen.
- `screen.ansi.txt`: screen capture with terminal attributes preserved.
- `alternate-screen.txt` and `alternate-screen.ansi.txt`: Tmux's separate
  alternate-buffer capture; the ordinary screen files represent the buffer
  currently displayed, including an active full-screen alternate screen.
- `scrollback.txt` and `scrollback.ansi.txt`: terminal history.
- `pane.json`: pane PID, TTY, current command/path, dimensions, dead state,
  exit status, and alternate-screen state when tmux exposes them.
- `processes.txt` and `processes.json`: the pane process and descendants,
  including PID/PPID/state, working directory, executable and stdin/stdout/stderr
  targets where the operating system exposes them. Full argv and environment
  values are not dumped.
- `tty-state.txt`: terminal line settings from `stty -a`, when available.
- `pty-output.bin` and `pty-output.txt`: raw pane output bytes and a UTF-8-scrubbed
  view when raw capture is enabled.

Each scenario's JSON result also contains an `activity` array. It records
TUI starts, key presses, typed character counts, terminal resizes, content-free
PTY output byte counts and alternate-screen transitions, raw output capture,
attached artifacts, and expectation start/pass/fail events. Typed text is never
recorded. Only a small allowlist of terminal and shell startup variables is
included in terminal metadata; arbitrary application environment values are not
recorded. The Markdown failure section shows this timeline for failed
scenarios; the same structured events are available in `events.jsonl`.
