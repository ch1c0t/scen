# Execution flow and method dependencies

## Process model

scen is the parent runner. It discovers *.scen.rb files and starts one Ruby
RSpec process per file. Each process emits structured lifecycle events to a
per-file JSONL side channel; stdout and stderr remain a human-readable log.
The parent runner aggregates those events into file, scenario, and step
results.

A scenario is one RSpec example created by the scenario DSL. Its ordered step
blocks run inside the same example instance, so instance variables, memoized
let values, expectations, and terminal handles remain available between steps.
A failed step fails the scenario, records later declared steps as skipped, and
prevents those blocks from running.

    CLI (bin/scen)
      -> Scen::Runner.run
        -> Runner.discover
        -> Runner.run_one
          -> Runner.execute
            -> isolated Ruby / RSpec process
              -> Scen::RSpec::DSL.scenario
                -> Scen::RSpec::Executor.run
                  -> StepStarted / StepPassed / StepFailed events
              -> Scen::Formatters::Live
                -> ScenarioStarted / ScenarioPassed / ScenarioFailed events
          -> EventCollector
            -> FileResult
              -> ScenarioResult
                -> StepResult
        -> Scen::Report
          -> report.md
          -> report.json
          -> junit.xml
          -> events.jsonl

## Structured event contract

The child process writes one JSON object per line to SCEN_EVENT_FILE. Each
record includes schema_version, run_id, event, timestamp, and the source file.
Scenario and step events include stable IDs within the source file, source
locations, status-specific data, and durations in integer milliseconds.

The event stream is separate from stdout/stderr so application output cannot
corrupt machine-readable records. The parent tolerates a missing or partially
written event stream: file-level failures are still represented, and unfinished
scenario/step records are classified as timed out or interrupted.

## Report outputs

- report.md is a navigable summary with separate file, scenario, and step counts
  and detailed failure messages.
- report.json is the versioned structured result contract, including source
  locations, duration_ms values, exception details, per-scenario TUI activity,
  logs, and artifact paths.
- junit.xml contains one testcase per scenario, plus a synthetic testcase when
  a file fails before it can report any scenarios.
- events.jsonl is the chronological lifecycle stream.
- artifacts/ stores visible and alternate screen captures (including ANSI),
  scrollback, Tmux pane metadata, and a process-name tree captured before
  cleanup on expectation failures. Process snapshots omit full argv and
  environment values.
- TUI activity events record session starts, key presses, typed character
  counts, resizes, and expectation outcomes. Typed content is not recorded.

The parent runner owns aggregation and output generation. Formatters emit
events but do not calculate run-level statistics or generate report files.

## Key method dependencies

| Method | Direct dependencies | Responsibility |
|---|---|---|
| Runner#run | Runner#discover, Runner#run_one, Report | Execute files and summarize results |
| Runner#run_one | Runner#execute, EventCollector, Result | Turn one child process and its events into a file result |
| Runner#execute | Process.spawn, IO.pipe, Report | Launch child, capture logs, pass event/artifact paths, enforce timeout |
| RSpec::DSL#scenario | ScenarioDefinition, RSpec it | Register one scenario example and source identity |
| Executor#run | Example#instance_exec, Events, Scen.step_delay, TUI.cleanup | Execute ordered steps and emit step events |
| Formatters::Live | RSpec notifications, Events | Emit scenario lifecycle and exception events |
| EventCollector | JSONL event stream | Reconstruct individual scenario and step results |
| TUI::Session#expect_visible | Session#wait_until, Artifacts | Capture terminal evidence before raising an expectation error |
| Report#add | EventCollector, Report#write | Aggregate a completed file and persist partial reports |
| Report#write | Markdown, JSON, JUnit, JSONL renderers | Render all views from the same structured result data |

## Isolation and cleanup

- Every scenario file runs in its own Ruby process and gets its own timeout.
- All steps in one scenario run in one RSpec example; they are not separate
  examples or processes.
- The TUI driver uses a unique Tmux socket, leaving the developer's regular
  Tmux server and configuration untouched during headless runs.
- Tmux sessions are removed after each scenario by default. --keep leaves
  them available for debugging.
- The parent captures child stdout/stderr and terminates the isolated process
  group after timeout. Completed child events remain available in the report.

## Interactive display

scen --show requires a real terminal. When a scenario creates a TUI session,
the runner attaches a Tmux client to the visible run session. The application
owns the terminal screen; scenario progress appears in the status line.
--step-delay makes the sequence easier to follow.
