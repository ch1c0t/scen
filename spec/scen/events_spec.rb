# frozen_string_literal: true

RSpec.describe Scen::Events do
  it "preserves nested exception causes" do
    payload = begin
      begin
        raise Timeout::Error, "condition was not met"
      rescue Timeout::Error
        raise RuntimeError, "terminal expectation failed"
      end
    rescue RuntimeError => error
      described_class.exception_payload(error)
    end

    expect(payload[:class]).to eq("RuntimeError")
    expect(payload.dig(:cause, :class)).to eq("Timeout::Error")
    expect(payload.dig(:cause, :message)).to eq("condition was not met")
  end

  it "classifies terminal expectation failures and retains expected and actual values" do
    error = Scen::TUI::ExpectationError.new(
      "terminal did not become ready",
      expected: ["READY"], actual: "Loading…", expectation_type: :visible,
      session_name: "app", timeout: 2.5, process_alive: true,
      pane: { "pid" => 42 }
    )

    payload = described_class.exception_payload(error)
    expect(payload[:failure_kind]).to eq("expectation_timeout")
    expect(payload.dig(:expectation, :type)).to eq("visible")
    expect(payload.dig(:expectation, :expected)).to eq(["READY"])
    expect(payload.dig(:expectation, :actual)).to eq("Loading…")
    expect(payload[:process_alive]).to be(true)
    expect(payload.dig(:pane, "pid")).to eq(42)
  end
end
