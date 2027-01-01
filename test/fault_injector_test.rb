# frozen_string_literal: true

require_relative "test_helper"

class FaultInjectorTest < Minitest::Test
  def setup
    @dir = Dir.mktmpdir("cuecard-faults")
    @injector = Cuecard::FaultInjector.new(state_dir: @dir)
  end

  def teardown
    FileUtils.remove_entry(@dir) if @dir && File.exist?(@dir)
  end

  def test_in_memory_queue_precedence_and_fifo
    @injector.overload_next!(1)
    @injector.rate_limit_next!(1, retry_after: 5)
    @injector.fail_next!(422, "bad payload")

    assert_equal :overload, @injector.next_fault[:kind]
    rate_limit = @injector.next_fault
    assert_equal :rate_limit, rate_limit[:kind]
    assert_equal 5, rate_limit[:retry_after]
    custom = @injector.next_fault
    assert_equal 422, custom[:status]
    assert_equal "bad payload", custom[:message]
    assert_nil @injector.next_fault
  end

  def test_fail_flag_persists_until_deleted
    flag = File.join(@dir, "fail")
    File.write(flag, "manual failure")

    fault1 = @injector.next_fault
    fault2 = @injector.next_fault
    assert_equal :fail, fault1[:kind]
    assert_equal "manual failure", fault1[:message]
    assert_equal :fail, fault2[:kind]

    File.delete(flag)
    assert_nil @injector.next_fault
  end

  def test_busy_flag_counts_down_and_deletes_itself
    flag = File.join(@dir, "busy")
    File.write(flag, "2\n")

    assert_equal :overload, @injector.next_fault[:kind]
    assert_equal "1", File.read(flag).strip
    assert_equal :overload, @injector.next_fault[:kind]
    refute_path_exists flag
    assert_nil @injector.next_fault
  end

  def test_rate_limit_flag_parses_count_and_retry_after
    flag = File.join(@dir, "rate_limit")
    File.write(flag, "2:7\n")

    first = @injector.next_fault
    second = @injector.next_fault
    assert_equal :rate_limit, first[:kind]
    assert_equal 7, first[:retry_after]
    assert_equal 7, second[:retry_after]
    refute_path_exists flag
  end

  def test_delay_flag_overrides_default
    assert_in_delta 1.5, @injector.current_delay(1.5), 0.001
    File.write(File.join(@dir, "delay"), "0.25\n")
    assert_in_delta 0.25, @injector.current_delay(1.5), 0.001
  end

  def test_validation_and_malformed_flags
    assert_raises(ArgumentError) { @injector.fail_next!(0, "bad status") }
    assert_raises(ArgumentError) { @injector.fail_next!(999, "bad status") }
    assert_raises(ArgumentError) { @injector.rate_limit_next!(1, retry_after: -2) }
    assert_raises(ArgumentError) { @injector.overload_next!(1, retry_after: Float::INFINITY) }

    File.write(File.join(@dir, "delay"), "1e999\n")
    assert_in_delta 1.5, @injector.current_delay(1.5), 0.001

    File.write(File.join(@dir, "rate_limit"), "1:-5\n")
    rl = @injector.next_fault
    assert_equal 2, rl[:retry_after]

    File.binwrite(File.join(@dir, "fail"), "\xFF\xFEbad")
    assert_equal :fail, @injector.next_fault[:kind]
    File.delete(File.join(@dir, "fail"))
  end

  def test_multi_process_busy_flag_atomicity
    skip "fork not supported" unless Process.respond_to?(:fork)

    flag = File.join(@dir, "busy")
    File.write(flag, "5\n")
    reader, writer = IO.pipe
    pids = Array.new(8) do
      fork do
        reader.close
        hit = Cuecard::FaultInjector.new(state_dir: @dir).next_fault ? 1 : 0
        writer.write(hit.to_s)
        writer.close
      end
    end
    writer.close
    hits = reader.read.chars.sum(&:to_i)
    pids.each { |pid| Process.wait(pid) }
    reader.close

    assert_equal 5, hits
    refute_path_exists flag
  end
end
