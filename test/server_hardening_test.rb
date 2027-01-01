# frozen_string_literal: true

require "test_helper"
require "open3"
require "socket"
require "cuecard/server/runner"

class ServerHardeningTest < Minitest::Test
  EXE_PATH = File.expand_path("../exe/cuecard", __dir__)
  LIB_DIR = File.expand_path("../lib", __dir__)

  def test_cli_validation_and_bad_env_with_version
    _out, err, status = Open3.capture3({ "CUECARD_PORT" => "abc" }, RbConfig.ruby, EXE_PATH, "--version")
    assert_equal 0, status.exitstatus
    assert_empty err

    ["--port -1", "--port 99999", "--delay -1", "--max-requests -1", "extra_arg"].each do |bad|
      _out, err, status = Open3.capture3(RbConfig.ruby, EXE_PATH, *bad.split)
      assert_equal 2, status.exitstatus, "expected exit 2 for #{bad}"
      assert_includes err, "[cuecard] error:"
    end
  end

  def test_simple_stop_before_start
    stopped = Cuecard::Server::Simple.new(->(_env) { [200, {}, ["ok"]] }, host: "127.0.0.1", port: 0)
    stopped.stop
    stopped_thread = Thread.new { stopped.start }
    refute_nil stopped_thread.join(2)
  end

  def test_simple_protocol_guards_and_mid_stream_errors
    server, port, thread = start_simple_app(build_edge_app)

    lf_res = send_raw(port, "GET /ok HTTP/1.1\nHost: 127.0.0.1\n\n")
    assert_includes lf_res, "HTTP/1.1 200 OK"
    refute_includes lf_res, "\r\nevil: 1\r\n"

    neg_len = send_raw(port, "POST /ok HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: -5\r\n\r\n")
    assert_includes neg_len, "HTTP/1.1 400 Bad Request"

    bad_chunk = send_raw(port,
                         "POST /ok HTTP/1.1\r\nHost: 127.0.0.1\r\nTransfer-Encoding: chunked\r\n\r\nzzzz\r\n\r\n")
    assert_includes bad_chunk, "HTTP/1.1 400 Bad Request"

    sse_boom = send_raw(port, "GET /boom HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
    assert_includes sse_boom, "data: first\n\n"
    refute_includes sse_boom, "HTTP/1.1 500"
  ensure
    server&.stop
    thread&.join(3)
  end

  def test_standalone_requires_and_benchmark_smoke
    %w[cuecard/harness cuecard/railtie cuecard/server/runner].each do |mod|
      _out, err, status = Open3.capture3(RbConfig.ruby, "-I#{LIB_DIR}", "-r#{mod}", "-e", "puts 'ok'")
      assert_equal 0, status.exitstatus, "require #{mod} failed: #{err}"
    end

    out, err, status = Open3.capture3({ "ITERATIONS" => "10" }, RbConfig.ruby,
                                      File.expand_path("../scripts/benchmark.rb", __dir__))
    assert_equal 0, status.exitstatus, err
    assert_includes out, "10 WebMock .to_rack calls"
  end

  def test_initializer_template_handles_blank_url
    template = File.read(File.expand_path("../lib/generators/cuecard/install/templates/initializer.rb.tt", __dir__))
    rails_stub = "Struct.new(:env).new(Class.new { def test?; false; end; def development?; true; end }.new)"
    code = "Rails = #{rails_stub}; #{template}"
    _out, err, status = Open3.capture3({ "CUECARD_URL" => "" }, RbConfig.ruby, "-I#{LIB_DIR}", "-e", code)
    assert_equal 0, status.exitstatus, err
  end

  private

  def build_edge_app
    lambda do |env|
      if env["PATH_INFO"] == "/boom"
        body = Enumerator.new do |y|
          y << "data: first\n\n"
          raise "mid-stream failure"
        end
        [200, { "content-type" => "text/event-stream" }, body]
      else
        [200, { "content-type" => "application/json", "x-crlf" => "ok\r\nevil: 1" }, ['{"ok":true}']]
      end
    end
  end

  def start_simple_app(app)
    server = Cuecard::Server::Simple.new(app, host: "127.0.0.1", port: 0, errors: StringIO.new)
    port = server.bind
    thread = Thread.new { server.start }
    [server, port, thread]
  end

  def send_raw(port, data)
    socket = TCPSocket.new("127.0.0.1", port)
    socket.write(data)
    socket.flush
    socket.read
  ensure
    socket&.close
  end
end
