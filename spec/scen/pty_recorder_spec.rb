# frozen_string_literal: true

RSpec.describe "Scen PTY output recorder" do
  it "preserves raw bytes and emits content-free activity with screen transitions" do
    Dir.mktmpdir("scen-pty-recorder") do |directory|
      output_path = File.join(directory, "pty-output.bin")
      event_path = File.join(directory, "events.jsonl")
      recorder = File.expand_path("../../lib/scen/tui/pty_recorder.rb", __dir__)
      reader, writer = IO.pipe
      payload = "before\e[?1049hready\e[?1049l".b

      pid = Process.spawn(
        RbConfig.ruby, recorder, output_path, event_path,
        "run-1", "spec/interms.scen.rb", "scenario-1", "terminal-1",
        in: reader, out: File::NULL, err: File::NULL
      )
      reader.close
      writer.write(payload)
      writer.close
      Process.wait(pid)

      expect($?.exitstatus).to eq(0)
      expect(File.binread(output_path)).to eq(payload)
      events = File.readlines(event_path).map { |line| JSON.parse(line) }
      expect(events.last).to include(
        "event" => "pty_output_activity", "scenario_id" => "scenario-1",
        "session" => "terminal-1", "total_bytes" => payload.bytesize,
        "alternate_screen_enters" => 1, "alternate_screen_leaves" => 1, "final" => true
      )
      expect(events.join).not_to include("before", "ready")
    ensure
      reader&.close unless reader&.closed?
      writer&.close unless writer&.closed?
    end
  end
end
