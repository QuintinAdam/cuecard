# frozen_string_literal: true

require_relative "test_helper"

class SSETest < Minitest::Test
  def test_multiline_string_and_crlf_event_sanitization
    framed = Cuecard::SSE.frame("hello\n\nevent: fake\ndata: spoof", event: "message\r\ninjected")
    assert_equal "event: message injected\ndata: hello\ndata: \ndata: event: fake\ndata: data: spoof\n\n", framed

    meta = Cuecard::SSE.frame({ ok: true }, event: "ping", id: "42\n99", retry_ms: 1500)
    assert_equal "event: ping\nid: 42 99\nretry: 1500\ndata: {\"ok\":true}\n\n", meta
    assert_equal ": keep line\n\n", Cuecard::SSE.comment("keep\nline")
    bad = (+"\xFF\xFE").force_encoding(Encoding::UTF_8)
    assert Cuecard::SSE.frame(bad).valid_encoding?
  end

  def test_split_chunks_handles_nil_zero_and_invalid_utf8
    assert_equal ["hello"], Cuecard::SSE.split_chunks("hello", count: nil)
    assert_equal ["hello"], Cuecard::SSE.split_chunks("hello", count: 0)
    invalid = (+"\xFF\xFE\xFD\xFC").force_encoding(Encoding::UTF_8)
    chunks = Cuecard::SSE.split_chunks(invalid, count: 2)
    assert_equal 2, chunks.size
    assert(chunks.all?(&:valid_encoding?))
  end

  def test_stream_body_close_and_immutability
    frames = [Cuecard::SSE.frame("a"), Cuecard::SSE.frame("b")]
    body = Cuecard::SSE::StreamBody.new(frames, delay: Float::INFINITY)
    frames << Cuecard::SSE.frame("mutated")

    collected = body.each.to_a
    assert_equal 2, collected.size
    assert_equal "data: a\n\ndata: b\n\n", body.to_s
    assert_nil body.close
  end
end
