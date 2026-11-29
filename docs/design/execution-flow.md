# Execution flow and method dependencies

## Process model

scen is the parent runner. It discovers *.scen.rb files and starts one Ruby
RSpec process for each file. Scenario steps inside one scenario block run in a
single RSpec example instance, so instance variables, memoized let values,
expectations, and terminal handles remain available between steps. A failed
step raises into RSpec and stops the remaining steps.

    CLI (bin/scen)
      -> Scen::CLI.start
        -> Scen::Runner.run
          -> Runner.discover
          -> Runner.run_one
            -> Runner.execute
              -> isolated Ruby / RSpec process
                -> Scen::RSpec::DSL.scenario
                  -> Scen::RSpec::Executor.run
                    -> ordered step blocks (same RSpec example)
                      -> Scen::RSpec::Helpers.tui
                        -> Scen::TUI::Session
                          -> Scen::TUI::Server
                            -> private Tmux server and PTY
              -> Scen::Result
                -> Scen::Report

## Key method dependencies

| Method | Direct dependencies | Responsibility |
|---|---|---|
| CLI.start | CLI#start | Command-line entrypoint |
| CLI#start | OptionParser, Runner | Parse options and select scenario paths |
| Runner#run | Runner#discover, Runner#run_one, Report | Execute scenarios and summarize results |
| Runner#discover | Dir.glob, File | Find **/*.scen.rb recursively |
| Runner#run_one | Runner#execute, Result | Time and classify one scenario file |
| Runner#execute | Process.spawn, IO.pipe, Report | Launch isolated RSpec process, stream logs, enforce timeout |
| Runner#child_command | RbConfig | Build the child Ruby/RSpec invocation |
| ScenarioDefinition#step | ScenarioDefinition::Step | Collect step blocks in declaration order |
| RSpec::DSL#scenario | ScenarioDefinition, RSpec it | Register one example for the complete scenario |
| Executor#run | Example#instance_exec, Scen.step_delay, TUI.cleanup | Run steps in the same example context |
| Executor#emit | stdout, TUI.display_step | Report progress and update Tmux status |
| Helpers#tui | TUI::Session.new | Memoize terminal handles on the example |
| Session#start | Server#create_session | Launch a foreign-language TUI inside a PTY |
| Session#type / #press | Client#run | Send literal text or named keys |
| Session#screen | Client#run (capture-pane) | Capture screen or scrollback |
| Session#expect_visible | Session#wait_until, Session#screen | Poll screen content and report failure context |
| Session#resize | Client#run (resize-window) | Change terminal dimensions |
| Session#stop | Server#remove_session | Apply scenario cleanup policy |
| Report#add | Report#write | Persist report after each completed scenario |

## Isolation and cleanup

- Every scenario file runs in its own Ruby process and gets its own timeout.
- All steps in one scenario run in one RSpec example; they are not separate
  examples or processes.
- The TUI driver uses a unique Tmux socket, leaving the developer's regular
  Tmux server and configuration untouched.
- Tmux sessions are removed after each scenario by default. --keep leaves
  them available and prints the socket and attach command.
- The parent runner captures stdout/stderr in per-scenario logs and terminates
  the isolated process group after timeout.

## Interactive display

scen --show requires a real terminal. When a scenario creates a TUI session,
the runner attaches a Tmux client to the private server. The application is
visible while the scenario controls it through Tmux. Step changes appear in
the status line. --step-delay makes the sequence easier to follow.
