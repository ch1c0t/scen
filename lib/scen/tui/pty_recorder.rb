# frozen_string_literal: true

# Tmux pipe-pane receiver. It writes byte-exact output and emits content-free
# activity events; terminal text is never included in the event stream.
require "json"
require "time"

output_path, event_path, run_id, file_path, scenario_id, session_name = ARGV
abort "usage: pty_recorder.rb OUTPUT EVENTS RUN FILE SCENARIO SESSION" unless session_name

def emit_activity(event_path, run_id, file_path, scenario_id, session_name,
                  bytes:, total_bytes:, alternate_screen_enters:,
                  alternate_screen_leaves:, final:)
  return if event_path.to_s.empty?

  event = {
    schema_version: 1, run_id: run_id, event: "pty_output_activity",
    timestamp: Time.now.utc.iso8601(6), file: file_path,
    scenario_id: scenario_id, session: session_name,
    bytes: bytes, total_bytes: total_bytes,
    alternate_screen_enters: alternate_screen_enters,
    alternate_screen_leaves: alternate_screen_leaves, final: final
  }
  File.open(event_path, "a") do |io|
    io.flock(File::LOCK_EX)
    io.puts(JSON.generate(event))
    io.flush
    io.flock(File::LOCK_UN)
  end
rescue StandardError => error
  warn "scen: could not record PTY output activity: #{error.class}: #{error.message}"
end

STDIN.binmode
total_bytes = reported_bytes = 0
alternate_screen_enters = alternate_screen_leaves = 0
reported_enters = reported_leaves = 0
last_report_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
tail = +"".b
enter_pattern = /\e\[\?(?:47|1047|1049)h/
leave_pattern = /\e\[\?(?:47|1047|1049)l/

File.open(output_path, "ab", 0o600) do |output|
  loop do
    chunk = STDIN.readpartial(16_384)
    output.write(chunk)
    output.flush
    total_bytes += chunk.bytesize

    combined = tail + chunk
    [[enter_pattern, :enter], [leave_pattern, :leave]].each do |pattern, transition|
      offset = 0
      while (match = pattern.match(combined, offset))
        if match.end(0) > tail.bytesize
          transition == :enter ? alternate_screen_enters += 1 : alternate_screen_leaves += 1
        end
        offset = match.end(0)
      end
    end
    tail = combined.byteslice(-16, 16) || combined

    now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    changed = alternate_screen_enters != reported_enters || alternate_screen_leaves != reported_leaves
    next unless changed || now - last_report_at >= 0.25

    emit_activity(
      event_path, run_id, file_path, scenario_id, session_name,
      bytes: total_bytes - reported_bytes, total_bytes: total_bytes,
      alternate_screen_enters: alternate_screen_enters,
      alternate_screen_leaves: alternate_screen_leaves, final: false
    )
    reported_bytes, reported_enters, reported_leaves = total_bytes, alternate_screen_enters, alternate_screen_leaves
    last_report_at = now
  end
rescue EOFError
  nil
end

emit_activity(
  event_path, run_id, file_path, scenario_id, session_name,
  bytes: total_bytes - reported_bytes, total_bytes: total_bytes,
  alternate_screen_enters: alternate_screen_enters,
  alternate_screen_leaves: alternate_screen_leaves, final: true
)
