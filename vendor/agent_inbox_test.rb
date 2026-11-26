# frozen_string_literal: true

require "io/console"
require "minitest/autorun"
require "open3"
require "pty"
require "rbconfig"
require "stringio"

require_relative "agent_inbox"

class AgentInboxTest < Minitest::Test
  def test_version
    assert_equal "0.1.0", AgentInbox::VERSION
  end

  def test_text_removes_ansi_and_measures_unicode_cells
    assert_equal "hello world", AgentInbox::Display::Text.clean("\e[31mhello\e[0m\e]0;title\a world")
    assert_equal 4, AgentInbox::Display::Text.width("A日B")
    assert_equal 0, AgentInbox::Display::Text.cell_width("\u0301")
  end

  def test_text_clip_and_wrap_frozen_strings
    source = "A日本語B".freeze
    assert_equal "A日", AgentInbox::Display::Text.clip(source, 3)
    assert_equal ["A日", "本語", "B"], AgentInbox::Display::Text.wrap(source, 4)
    assert_equal "a  b", AgentInbox::Display::Text.clip("a  b", 4, collapse: false)
    assert_equal "A日本語B", source
  end

  def test_status_bar_aligns_right_and_clips_when_narrow
    assert_equal "left       time", AgentInbox::Display::StatusBar.render("left", "time", 15)
    assert_equal "left     ", AgentInbox::Display::StatusBar.render("left", "time", 9)
    colored = AgentInbox::Display::StatusBar.render("cpu", "now", 12, colored_parts: [["cpu", "\e[33m"]])
    assert_equal "\e[33mcpu\e[0m      now", colored
  end

  def test_osc_reporter_emits_only_state_changes
    output = StringIO.new
    reporter = AgentInbox::Hc::OscStatusReporter.new(output: output)
    reporter.report("done")
    reporter.report("done")
    reporter.report("idle")
    assert_equal "\e]7501;state=done\e\\\e]7501;state=idle\e\\", output.string
  end

  def test_osc_reporter_can_be_disabled
    output = StringIO.new
    reporter = AgentInbox::Hc::OscStatusReporter.new(output: output, osc: false)
    reporter.report("done")
    reporter.report("idle")
    assert_empty output.string
  end

  def test_session_restores_terminal_sequences_after_exception
    output = StringIO.new
    session = AgentInbox::Terminal::Session.new(input: StringIO.new, output: output)
    assert_raises(RuntimeError) { session.run { raise "boom" } }
    assert_equal "\e[?1049h\e[?25l\e[?25h\e[?1049l", output.string
  end

  def test_session_restores_raw_mode_after_exception
    PTY.open do |input, _peer|
      before = input.echo?
      session = AgentInbox::Terminal::Session.new(input: input, output: StringIO.new)
      assert_raises(RuntimeError) { session.run { raise "boom" } }
      assert_equal before, input.echo?
    end
  end

  def test_screen_size_and_frame
    output = StringIO.new
    screen = AgentInbox::Terminal::Screen.new(output: output)
    assert_equal [24, 80], screen.size
    screen.frame(%w[first second], rows: 1)
    assert_equal "\e[H\e[2Jfirst", output.string
  end

  def test_keys
    keys = AgentInbox::Terminal::Keys
    assert_equal 1, keys.vertical("j")
    assert_equal(-1, keys.vertical("\e[A"))
    assert keys.enter?("\r")
    assert keys.escape?("\e")
    assert_nil keys.vertical("q")
  end

  def test_input_loop_deadline_timeout_and_job_callback
    reader, writer = IO.pipe
    input_loop = AgentInbox::Terminal::InputLoop.new(input: reader, interval: 1)
    callback = nil
    ready = input_loop.wait(readers: [reader], max_wait: 0.01, job: ->(result, now) { callback = [result, now] })
    assert_nil ready
    assert_nil callback.first
    refute_nil callback.last
    assert_operator input_loop.next_deadline, :>, input_loop.now

    writer.write("j")
    assert_equal "j", input_loop.next_key
  ensure
    reader&.close
    writer&.close
  end

  def test_input_loop_expired_deadline_does_not_wait
    reader, writer = IO.pipe
    input_loop = AgentInbox::Terminal::InputLoop.new(input: reader)
    called = false
    current = input_loop.now
    input_loop.wait(readers: [reader], deadline: current - 1, job: ->(_ready, _now) { called = true })
    assert called
  ensure
    reader&.close
    writer&.close
  end

  def test_command_runner_success_and_nonzero_exit
    runner = AgentInbox::Process::CommandRunner.new([RbConfig.ruby])
    stdout, stderr, status = runner.capture("-e", 'print "ok"')
    assert_equal "ok", stdout
    assert_empty stderr
    assert status.success?

    _stdout, stderr, status = runner.capture("-e", 'warn "failed"; exit 7')
    assert_equal "failed\n", stderr
    assert_equal 7, status.exitstatus
    refute status.success?
  end
end
