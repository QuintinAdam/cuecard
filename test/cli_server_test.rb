# frozen_string_literal: true

require "test_helper"
require "net/http"
require "open3"
require "socket"
require "uri"
require "cuecard/server/runner"

class CliServerTest < Minitest::Test
  EXE_PATH = File.expand_path("../exe/cuecard", __dir__)

  def setup
    WebMock.disable_net_connect!(allow_localhost: true) if defined?(WebMock)
  end

  def teardown
    WebMock.disable_net_connect! if defined?(WebMock)
  end

  def test_simple_server_endpoints_flags_and_streaming
    verify_server("simple")
  end

  def test_webrick_server_endpoints_flags_and_streaming
    verify_server("webrick")
  end

  def test_puma_server_endpoints_flags_and_streaming
    verify_server("puma")
  end

  def test_auto_server_starts_and_logs_banner
    Dir.mktmpdir do |dir|
      log = StringIO.new
      runner = Cuecard::Server::Runner.new(
        host: "127.0.0.1",
        port: 0,
        delay: 0.0,
        state_dir: File.join(dir, "state"),
        server: "auto",
        log: log
      )
      thread = Thread.new { runner.run(trap_signals: false) }
      port = runner.wait_until_ready

      assert_includes %w[puma webrick simple], runner.chosen_server
      assert File.directory?(File.join(dir, "state"))
      assert_match(%r{\[cuecard\] http://127\.0\.0\.1:#{port}\s+delay=0\.0s}, log.string)
      assert_includes log.string, "server=#{runner.chosen_server}"
    ensure
      runner&.stop
      thread&.join(3)
    end
  end

  def test_missing_explicit_config_raises_configuration_error
    Dir.mktmpdir do |dir|
      missing = File.join(dir, "does_not_exist.rb")
      error = assert_raises(Cuecard::ConfigurationError) do
        Cuecard::Server::Runner.new(host: "127.0.0.1", port: 0, config_path: missing, quiet: true)
      end
      assert_includes error.message, missing
    end
  end

  def test_unknown_server_raises_configuration_error
    assert_raises(Cuecard::ConfigurationError) do
      Cuecard::Server::Runner.new(host: "127.0.0.1", port: 0, server: "bogus", quiet: true)
    end
  end

  def test_simple_server_handles_chunked_request_body_and_verbs
    app = build_method_echo_app
    server = Cuecard::Server::Simple.new(app, host: "127.0.0.1", port: 0)
    port = server.bind
    thread = Thread.new { server.start }

    raw_response = send_chunked_post("127.0.0.1", port, "/echo?alpha=1", %w[hello _ world])
    assert_includes raw_response, "HTTP/1.1 200 OK"
    assert_includes raw_response, '"method":"POST"'
    assert_includes raw_response, '"query":"alpha=1"'
    assert_includes raw_response, '"body":"hello_world"'

    head_res = Net::HTTP.start("127.0.0.1", port) { |http| http.head("/echo") }
    assert_equal "200", head_res.code
    assert_nil head_res.body

    %w[PUT DELETE OPTIONS].each do |verb|
      klass = Net::HTTP.const_get(verb.capitalize)
      res = Net::HTTP.start("127.0.0.1", port) { |http| http.request(klass.new("/echo")) }
      assert_equal "200", res.code
      assert_equal verb, JSON.parse(res.body)["method"]
    end
  ensure
    server&.stop
    thread&.join(3)
  end

  def test_cli_version_help_and_invalid_flag
    out, err, status = Open3.capture3(RbConfig.ruby, EXE_PATH, "--version")
    assert_equal 0, status.exitstatus
    assert_empty err
    assert_equal "cuecard #{Cuecard::VERSION}", out.strip

    out, err, status = Open3.capture3(RbConfig.ruby, EXE_PATH, "--help")
    assert_equal 0, status.exitstatus
    assert_empty err
    assert_includes out, "Usage: cuecard"
    assert_includes out, "fail"
    assert_includes out, "busy"
    assert_includes out, "rate_limit"
    assert_includes out, "delay"

    _out, err, status = Open3.capture3(RbConfig.ruby, EXE_PATH, "--no-such-flag")
    assert_equal 2, status.exitstatus
    assert_includes err, "[cuecard] error:"
  end

  private

  def verify_server(server_name)
    Dir.mktmpdir do |dir|
      state_dir = File.join(dir, "state")
      config_path = write_echo_config(dir)
      runner, thread, port = start_runner(server_name, state_dir, config_path)

      assert_equal server_name, runner.chosen_server
      assert_health(port)
      assert_echo_post(port)
      assert_sse_streaming(port)
      assert_live_flags(port, state_dir)
      assert_requests_introspection(port)
    ensure
      runner&.stop
      thread&.join(3)
    end
  end

  def start_runner(server_name, state_dir, config_path)
    runner = Cuecard::Server::Runner.new(
      host: "127.0.0.1",
      port: 0,
      delay: 0.0,
      state_dir: state_dir,
      config_path: config_path,
      server: server_name,
      quiet: true
    )
    thread = Thread.new { runner.run(trap_signals: false) }
    port = runner.wait_until_ready
    [runner, thread, port]
  end

  def write_echo_config(dir)
    path = File.join(dir, "cuecard.rb")
    File.write(path, <<~RUBY)
      seed 7
      register_provider TestEchoProvider::Adapter.new
      on_prompt(/hello/i) { Cuecard.text("hi from echo provider") }
    RUBY
    path
  end

  def assert_health(port)
    res = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/health"))
    assert_equal "200", res.code
    payload = JSON.parse(res.body)
    assert_equal "ok", payload["status"]
    assert_equal Cuecard::VERSION, payload["version"]
    assert_includes payload["providers"], "echo"
  end

  def assert_echo_post(port)
    res = post_json(port, "/v1/echo", { model: "echo-1", messages: [{ role: "user", content: "hello" }] })
    assert_equal "200", res.code
    assert_equal "hi from echo provider", JSON.parse(res.body)["text"]
  end

  def assert_sse_streaming(port)
    chunks = []
    content_type = nil
    transfer_encoding = nil
    code = nil

    Net::HTTP.start("127.0.0.1", port) do |http|
      req = Net::HTTP::Post.new("/v1/echo", "Content-Type" => "application/json")
      req.body = JSON.generate({ model: "echo-1", stream: true, messages: [{ role: "user", content: "hello" }] })
      http.request(req) do |res|
        code = res.code
        content_type = res["content-type"]
        transfer_encoding = res["transfer-encoding"]
        res.read_body { |chunk| chunks << chunk }
      end
    end

    assert_equal "200", code
    assert_includes content_type, "text/event-stream"
    assert_equal "chunked", transfer_encoding
    full_body = chunks.join
    assert_includes full_body, '"delta":"'
    assert_includes full_body, "data: [DONE]\n\n"
  end

  def assert_live_flags(port, state_dir)
    assert_fail_flag(port, state_dir)
    assert_busy_flag(port, state_dir)
    assert_rate_limit_flag(port, state_dir)
    assert_delay_flag(port, state_dir)
  end

  def assert_fail_flag(port, state_dir)
    flag = File.join(state_dir, "fail")
    File.write(flag, "boom flag")
    res = post_json(port, "/v1/echo", { model: "echo-1", messages: [{ role: "user", content: "hello" }] })
    assert_equal "400", res.code
    assert_includes res.body, "boom flag"
  ensure
    File.delete(flag) if flag && File.exist?(flag)
  end

  def assert_busy_flag(port, state_dir)
    flag = File.join(state_dir, "busy")
    File.write(flag, "2\n")
    2.times do
      res = post_json(port, "/v1/echo", { model: "echo-1", messages: [{ role: "user", content: "hello" }] })
      assert_equal "503", res.code
    end
    refute_path_exists flag
    res = post_json(port, "/v1/echo", { model: "echo-1", messages: [{ role: "user", content: "hello" }] })
    assert_equal "200", res.code
  end

  def assert_rate_limit_flag(port, state_dir)
    flag = File.join(state_dir, "rate_limit")
    File.write(flag, "1:5\n")
    res = post_json(port, "/v1/echo", { model: "echo-1", messages: [{ role: "user", content: "hello" }] })
    assert_equal "429", res.code
    assert_equal "5", res["retry-after"]
    refute_path_exists flag
  end

  def assert_delay_flag(port, state_dir)
    flag = File.join(state_dir, "delay")
    File.write(flag, "0.08\n")
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    res = post_json(port, "/v1/echo", { model: "echo-1", messages: [{ role: "user", content: "hello" }] })
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
    assert_equal "200", res.code
    assert_operator elapsed, :>=, 0.06
  ensure
    File.delete(flag) if flag && File.exist?(flag)
  end

  def assert_requests_introspection(port)
    res = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/_cuecard/requests"))
    assert_equal "200", res.code
    assert_operator JSON.parse(res.body)["requests"].size, :>=, 1

    del = Net::HTTP.start("127.0.0.1", port) { |http| http.delete("/_cuecard/requests") }
    assert_equal "204", del.code

    after = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/_cuecard/requests"))
    assert_equal [], JSON.parse(after.body)["requests"]
  end

  def post_json(port, path, body)
    Net::HTTP.start("127.0.0.1", port) do |http|
      req = Net::HTTP::Post.new(path, "Content-Type" => "application/json")
      req.body = JSON.generate(body)
      http.request(req)
    end
  end

  def build_method_echo_app
    lambda do |env|
      payload = {
        method: env["REQUEST_METHOD"],
        path: env["PATH_INFO"],
        query: env["QUERY_STRING"],
        body: env["rack.input"].read
      }
      [200, { "content-type" => "application/json" }, [JSON.generate(payload)]]
    end
  end

  def send_chunked_post(host, port, path, chunks)
    socket = TCPSocket.new(host, port)
    socket.write("POST #{path} HTTP/1.1\r\nHost: #{host}:#{port}\r\nTransfer-Encoding: chunked\r\n\r\n")
    chunks.each do |chunk|
      socket.write("#{chunk.bytesize.to_s(16)}\r\n#{chunk}\r\n")
    end
    socket.write("0\r\n\r\n")
    socket.flush
    socket.read
  ensure
    socket&.close
  end
end
